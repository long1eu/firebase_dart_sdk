// The one-shot HTTP server on the loopback interface that every presenter of this package runs a
// flow on. Needs dart:io; not exported.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:secure_flow/src/deadline.dart';
import 'package:secure_flow/src/errors.dart';
import 'package:secure_flow/src/flow.dart';
import 'package:secure_flow/src/origins.dart';
import 'package:secure_flow/src/pages.dart';
import 'package:secure_flow/src/presenter.dart';
import 'package:secure_flow/src/secrets.dart';

/// The largest form body taken: a reCAPTCHA token is a few kilobytes.
const int maxFormBytes = 64 * 1024;

/// Runs [flow] on a new loopback server: [presenter] shows the URL, and the server is closed when
/// this returns or throws, whatever the reason. See [SecureFlow.run].
Future<T> runOnLoopback<T>(
  SecureFlow<T> flow,
  LoopbackPresenter presenter, {
  required Duration timeout,
  Duration? reportedTimeout,
  Future<void>? cancel,
}) async {
  final LoopbackServer server = await LoopbackServer.bind(
    port: flow.port,
    alsoIPv6: flow.host == SecureFlowHost.localhost,
  );
  try {
    final SecureFlowSession session = SecureFlowSession(
      host: flow.host,
      port: server.port,
      path: flow.answer.path ?? '/${randomUnreservedString()}',
      state: flow.state ?? randomUnreservedString(),
    );
    final _Round<T> round = _Round<T>(flow, session);
    server.listen(round.handle);
    return await round.run(
      show: presenter.show,
      timeout: timeout,
      reportedTimeout: reportedTimeout ?? timeout,
      cancel: cancel,
      hint: presenter.timeoutHint(session),
    );
  } finally {
    await server.close();
  }
}

/// One run of a flow: which requests answer it and when it ends.
///
/// The timeout and the cancel end the run whenever they come before its outcome is decided, also
/// while an answer is being parsed (the work of `map`): the browser that sent that answer gets the
/// flow's failed page, and the late result of the parser is dropped (the work is not stopped), as
/// a direct presenter drops it (see `withDeadline`).
final class _Round<T> {
  _Round(this.flow, this.session);

  final SecureFlow<T> flow;
  final SecureFlowSession session;
  final Completer<T> _result = Completer<T>();

  /// An answer is being parsed; other answers wait for its outcome by getting a 404.
  bool _busy = false;

  /// The outcome of the run is decided: an answer was taken, or the parser, the presenter, the
  /// timeout or the cancel ended the run. Nothing else changes it, and nothing else is answered.
  bool _decided = false;

  /// The request whose answer is being parsed, until it is given its page.
  HttpRequest? _parsing;

  Future<T> run({
    required ShowUrl show,
    required Duration timeout,
    required Duration reportedTimeout,
    required Future<void>? cancel,
    required String? hint,
  }) async {
    final SecureFlowTimeout timedOut = timeoutError(reportedTimeout, hint);
    final Timer timer = Timer(
      timeout,
      () => unawaited(_end(timedOut, StackTrace.current)),
    );
    if (cancel != null) {
      void cancelled([Object? _]) =>
          unawaited(_end(const SecureFlowCancelled(), StackTrace.current));
      unawaited(cancel.then<void>(cancelled, onError: cancelled));
    }
    // Not awaited before the wait: a presenter may return only once the browser is done.
    unawaited(
      Future<void>.sync(() => show(flow.start(session))).then<void>(
        (_) {},
        onError: (Object error, StackTrace stackTrace) =>
            unawaited(_end(error, stackTrace)),
      ),
    );
    try {
      return await _result.future;
    } finally {
      timer.cancel();
    }
  }

  /// Ends the run with [error] unless its outcome is already decided. The browser whose answer is
  /// being parsed gets the failed page first; whatever the parser returns later is dropped.
  Future<void> _end(Object error, StackTrace stackTrace) async {
    if (_decided) {
      return;
    }
    _decided = true;
    final HttpRequest? parsing = _parsing;
    _parsing = null;
    if (parsing != null) {
      // A browser that does not read its page does not hold the run past the deadline.
      await _respond(
        parsing,
        HttpStatus.badRequest,
        flow.failedPage,
      ).timeout(_pageGrace, onTimeout: () {});
    }
    _fail(error, stackTrace);
  }

  void _fail(Object error, StackTrace stackTrace) {
    if (!_result.isCompleted) {
      _result.completeError(error, stackTrace);
    }
  }

  void handle(HttpRequest request) => unawaited(_dispatch(request));

  Future<void> _dispatch(HttpRequest request) async {
    if (request.uri.path != session.path || _decided || _busy) {
      return _respond(request, HttpStatus.notFound, flow.notFoundPage);
    }
    if (request.headers.value(HttpHeaders.hostHeader)?.toLowerCase() !=
        session.hostHeader) {
      return _reject(request, _Refusal.host);
    }
    final SecureAnswer answer = flow.answer;
    if (request.method == 'GET') {
      final Map<String, String>? query = _queryOf(request.uri);
      if (answer.encoding == SecureAnswerEncoding.query) {
        return _take(request, query);
      }
      final SecurePage? page = flow.page(session);
      if (page == null) {
        return _respond(request, HttpStatus.notFound, flow.notFoundPage);
      }
      if (!_carriesState(query)) {
        return _reject(request, _Refusal.state);
      }
      return _respond(request, HttpStatus.ok, page);
    }
    if (request.method == 'POST' &&
        answer.encoding == SecureAnswerEncoding.form) {
      return _takeForm(request);
    }
    return _respond(request, HttpStatus.notFound, flow.notFoundPage);
  }

  Future<void> _takeForm(HttpRequest request) async {
    if (!_fromAllowedOrigin(request.headers.value('origin'))) {
      return _reject(request, _Refusal.origin);
    }
    if (request.headers.contentType?.mimeType !=
        'application/x-www-form-urlencoded') {
      return _reject(request, _Refusal.contentType);
    }
    final Uint8List? body = await _readBody(request);
    if (body == null) {
      return _respond(
        request,
        HttpStatus.requestEntityTooLarge,
        const SecurePage.message(
          title: 'Too large',
          text: 'The answer is too large. Return to the app and try again.',
        ),
      );
    }
    Map<String, String>? form;
    try {
      form = Uri.splitQueryString(utf8.decode(body));
    } on FormatException {
      form = null;
    } on ArgumentError {
      form = null;
    }
    return _take(request, form);
  }

  /// Parses an answer that carries the state; the first one that is not rejected ends the run,
  /// unless the timeout, the cancel or the presenter ends it while the answer is parsed.
  Future<void> _take(
    HttpRequest request,
    Map<String, String>? parameters,
  ) async {
    if (!_carriesState(parameters)) {
      return _reject(request, _Refusal.state);
    }
    if (_busy || _decided) {
      return _respond(request, HttpStatus.notFound, flow.notFoundPage);
    }
    _busy = true;
    _parsing = request;
    final Map<String, String> answer = Map<String, String>.of(parameters!)
      ..remove('state');
    final T value;
    try {
      value = await flow.parse(answer, session);
    } on SecureAnswerRejected catch (rejection) {
      if (_decided) {
        // The run ended while the answer was parsed; the browser has its page.
        return;
      }
      _busy = false;
      _parsing = null;
      return _respond(request, HttpStatus.badRequest, rejection.page);
    } on Object catch (error, stackTrace) {
      if (_decided) {
        return;
      }
      _decided = true;
      _parsing = null;
      await _respond(request, HttpStatus.badRequest, flow.failedPage);
      _fail(error, stackTrace);
      return;
    }
    if (_decided) {
      return;
    }
    _decided = true;
    _parsing = null;
    await _respond(request, HttpStatus.ok, flow.donePage);
    if (!_result.isCompleted) {
      _result.complete(value);
    }
  }

  /// Whether a form with the `Origin` header [origin] may answer: no header (the state binds it), the
  /// server's own origin, or, for a [SecureAnswer.crossOriginForm], exactly its allowed origin. An
  /// opaque origin (`null`) never.
  bool _fromAllowedOrigin(String? origin) {
    if (origin == null) {
      return true;
    }
    if (origin.toLowerCase() == session.origin) {
      return true;
    }
    final String? allowed = flow.answer.allowedOrigin;
    return allowed != null && httpsOriginOf(origin) == allowed;
  }

  bool _carriesState(Map<String, String>? parameters) =>
      parameters != null &&
      constantTimeEquals(parameters['state'] ?? '', session.state);

  /// The rejected page with [reason]: in the `x-secure-flow-refusal` header and, on a message
  /// page, at the end of the text. The reason names the check (`host`, `origin`, `content-type`,
  /// `state`), never a value of the request or of the run.
  Future<void> _reject(HttpRequest request, _Refusal reason) {
    final SecurePage page = flow.rejectedPage;
    final String? title = page.title;
    final String? text = page.text;
    return _respond(
      request,
      HttpStatus.badRequest,
      title == null || text == null
          ? page
          : SecurePage.message(title: title, text: '$text ${reason.text}'),
      refusal: reason.header,
    );
  }

  Future<void> _respond(
    HttpRequest request,
    int status,
    SecurePage page, {
    String? refusal,
  }) async {
    final ({String html, String contentSecurityPolicy}) rendered = renderPage(
      page,
    );
    try {
      final HttpResponse response = request.response
        ..statusCode = status
        ..headers.contentType = ContentType.html
        ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
        ..headers.set('referrer-policy', page.referrerPolicy)
        ..headers.set('x-content-type-options', 'nosniff')
        ..headers.set('x-frame-options', 'DENY')
        ..headers.set(
          'content-security-policy',
          rendered.contentSecurityPolicy,
        );
      if (refusal != null) {
        response.headers.set('x-secure-flow-refusal', refusal);
      }
      response.write(rendered.html);
      await response.close();
    } on Object {
      // The browser went away, or the server was closed; nothing to tell it.
    }
  }
}

/// The query parameters of [uri], or null when they do not decode (an invalid UTF-8 escape).
Map<String, String>? _queryOf(Uri uri) {
  try {
    return uri.queryParameters;
  } on FormatException {
    return null;
  } on ArgumentError {
    return null;
  }
}

/// The body of [request], or null when it is larger than [maxFormBytes].
///
/// The rest of a body that is too large is read and dropped, up to [_maxDrainedBytes]: an answer
/// sent while the client is still writing closes the connection with unread data, and on Windows
/// the client then sees a reset instead of the answer.
Future<Uint8List?> _readBody(HttpRequest request) async {
  final BytesBuilder bytes = BytesBuilder(copy: false);
  int seen = 0;
  try {
    await for (final Uint8List chunk in request) {
      seen += chunk.length;
      if (seen > _maxDrainedBytes) {
        return null;
      }
      if (seen <= maxFormBytes) {
        bytes.add(chunk);
      }
    }
  } on HttpException {
    return null;
  }
  return seen > maxFormBytes ? null : bytes.takeBytes();
}

/// How long the run waits, once the timeout or the cancel has ended it, for the failed page to reach
/// the browser whose answer was being parsed.
const Duration _pageGrace = Duration(seconds: 1);

/// How much of a body [_readBody] reads before it gives up on the connection.
const int _maxDrainedBytes = 1024 * 1024;

/// A one-shot HTTP server on the loopback interface: bound by [bind], closed by [close].
final class LoopbackServer {
  LoopbackServer._(this._servers);

  final List<HttpServer> _servers;

  /// The port of the server (the same on every address it is bound to).
  int get port => _servers.first.port;

  /// The number of addresses bound: 1 (127.0.0.1) or 2 (127.0.0.1 and ::1).
  int get addressCount => _servers.length;

  /// Binds 127.0.0.1 on [port] (0: any free port), never another interface.
  ///
  /// With [alsoIPv6], ::1 is bound on the same port too, so that a browser that resolves
  /// `localhost` to ::1 first reaches this server and not another process that holds ::1 on that
  /// port. When the machine has no IPv6 loopback at all, only 127.0.0.1 is bound (nothing can
  /// listen on ::1 then). When ::1 is taken on the port that 127.0.0.1 got, another port is tried,
  /// up to five times; with a fixed [port] the [SocketException] is rethrown.
  static Future<LoopbackServer> bind({
    int port = 0,
    bool alsoIPv6 = false,
  }) async {
    for (int attempt = 1; ; attempt++) {
      final HttpServer ipv4 = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        port,
      );
      if (!alsoIPv6) {
        return LoopbackServer._(<HttpServer>[ipv4]);
      }
      try {
        final HttpServer ipv6 = await HttpServer.bind(
          InternetAddress.loopbackIPv6,
          ipv4.port,
          v6Only: true,
        );
        return LoopbackServer._(<HttpServer>[ipv4, ipv6]);
      } on SocketException {
        if (!await hasIPv6Loopback()) {
          return LoopbackServer._(<HttpServer>[ipv4]);
        }
        await ipv4.close(force: true);
        if (port != 0 || attempt == 5) {
          rethrow;
        }
      }
    }
  }

  /// Sends every request of every address to [onRequest]. Errors of the connections are dropped.
  void listen(void Function(HttpRequest request) onRequest) {
    for (final HttpServer server in _servers) {
      server.listen(onRequest, onError: (Object _) {});
    }
  }

  /// Closes every address at once, dropping open connections.
  Future<void> close() => Future.wait(<Future<void>>[
    for (final HttpServer server in _servers) server.close(force: true),
  ]);
}

/// Whether ::1 can be bound at all on this machine.
Future<bool> hasIPv6Loopback() async {
  try {
    final ServerSocket probe = await ServerSocket.bind(
      InternetAddress.loopbackIPv6,
      0,
      v6Only: true,
    );
    await probe.close();
    return true;
  } on SocketException {
    return false;
  }
}

/// Why the loopback server refused a request of the flow's path.
enum _Refusal {
  host('host', '(Refused: the Host header is not this server\'s.)'),
  origin(
    'origin',
    '(Refused: the page that sent it is not of an allowed origin.)',
  ),
  contentType('content-type', '(Refused: not a form.)'),
  state('state', '(Refused: it does not carry the state of this run.)');

  const _Refusal(this.header, this.text);

  /// The value of the `x-secure-flow-refusal` header.
  final String header;

  /// The sentence added to the rejected page.
  final String text;
}
