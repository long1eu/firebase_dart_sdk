// The one-shot HTTP server on the loopback interface that every presenter of this package runs a
// flow on. Needs dart:io; not exported.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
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

/// Runs [flow] on a new loopback server: [presenter] shows the URL, and the server stops taking
/// answers when this returns or throws, whatever the reason. See [SecureFlow.run].
///
/// A run that ends after an answer was taken closes its port, and so does one that never handed
/// its URL to the presenter. A run that showed its URL and ends without an answer (the timeout,
/// the cancel, a presenter that throws) keeps its port bound for [hold]
/// ([SecureFlow.abandonedPortHold] when null) and answers every request there with the flow's
/// failed page, so that no other program can bind the port and receive an answer that comes late.
Future<T> runOnLoopback<T>(
  SecureFlow<T> flow,
  LoopbackPresenter presenter, {
  required Duration timeout,
  Duration? reportedTimeout,
  Future<void>? cancel,
  Duration? hold,
}) async {
  final LoopbackServer server = await LoopbackServer.bind(
    port: flow.port,
    alsoIPv6: flow.host == SecureFlowHost.localhost,
  );
  _Round<T>? round;
  try {
    final SecureFlowSession session = SecureFlowSession(
      host: flow.host,
      port: server.port,
      path: flow.answer.path ?? '/${randomUnreservedString()}',
      state: flow.state ?? randomUnreservedString(),
    );
    final _Round<T> started = round = _Round<T>(flow, session);
    server.listen(started.handle);
    return await started.run(
      show: presenter.show,
      timeout: timeout,
      reportedTimeout: reportedTimeout ?? timeout,
      cancel: cancel,
      hint: presenter.timeoutHint(session),
    );
  } finally {
    if (round != null && round.abandoned) {
      await _holdPort(
        server,
        flow.failedPage,
        hold ?? SecureFlow.abandonedPortHold,
      );
    }
    await server.close();
  }
}

/// What the isolate that holds an abandoned port is started with. Only values that can be sent to
/// another isolate: the page is rendered before.
typedef _HoldRequest = ({
  int port,
  bool alsoIPv6,
  Duration hold,
  String html,
  String contentSecurityPolicy,
  String referrerPolicy,
  SendPort ready,
});

/// The abandoned ports this isolate keeps bound, each with the port that releases it and the time
/// its hold has run for.
final Map<int, ({SendPort release, Stopwatch held, Duration hold})> _heldPorts =
    <int, ({SendPort release, Stopwatch held, Duration hold})>{};

/// Keeps the port of [server] bound for [hold] after its run ended without a taken answer, and
/// answers every request there with [page] and status 400, reading nothing of it.
///
/// The port is held by an isolate of its own, bound before [server] closes, so that it is never
/// free in between. An isolate, because a listening socket keeps its isolate alive: held here, it
/// would keep a command line tool from exiting for the whole of [hold]. The process still exits
/// when its main isolate is done, and the port is released then.
Future<void> _holdPort(
  LoopbackServer server,
  SecurePage page,
  Duration hold,
) async {
  if (hold <= Duration.zero) {
    return;
  }
  final ({String html, String contentSecurityPolicy}) rendered = renderPage(
    page,
  );
  final ReceivePort ready = ReceivePort();
  try {
    await Isolate.spawn<_HoldRequest>(_holdAbandonedPort, (
      port: server.port,
      alsoIPv6: server.addressCount > 1,
      hold: hold,
      html: rendered.html,
      contentSecurityPolicy: rendered.contentSecurityPolicy,
      referrerPolicy: page.referrerPolicy,
      ready: ready.sendPort,
    ), onExit: ready.sendPort);
  } on IsolateSpawnException {
    // No isolate can be started here: the port is released with the server, as before 0.4.1.
    // The run already ends with an error of its own, which the caller must get.
    ready.close();
    return;
  }
  // The port that releases the hold, or null when the isolate ended without one.
  final Object? release = await ready.first;
  if (release is SendPort) {
    _heldPorts[server.port] = (
      release: release,
      held: Stopwatch()..start(),
      hold: hold,
    );
  }
}

/// Releases the hold on [port], if this isolate has one: a new run on the same fixed port has
/// bound it and takes its requests from now on.
Future<void> _releaseHeldPort(int port) async {
  final ({SendPort release, Stopwatch held, Duration hold})? held = _heldPorts
      .remove(port);
  if (held == null || held.held.elapsed >= held.hold) {
    return;
  }
  final ReceivePort released = ReceivePort();
  held.release.send(released.sendPort);
  // An isolate whose hold ended in this very moment never answers.
  await released.first.timeout(_pageGrace, onTimeout: () => null);
  released.close();
}

/// The isolate that holds an abandoned port: binds it next to the server that is about to close
/// (`shared`, which only this process can do), sends the port that releases it to the `ready`
/// port of [request], and ends after its `hold` or when released.
Future<void> _holdAbandonedPort(_HoldRequest request) async {
  final List<HttpServer> servers = <HttpServer>[];
  try {
    servers.add(
      await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        request.port,
        shared: true,
      ),
    );
    if (request.alsoIPv6) {
      servers.add(
        await HttpServer.bind(
          InternetAddress.loopbackIPv6,
          request.port,
          v6Only: true,
          shared: true,
        ),
      );
    }
  } on SocketException {
    for (final HttpServer server in servers) {
      await server.close(force: true);
    }
    return;
  }
  final ReceivePort control = ReceivePort();
  Timer? timer;
  Future<void> release() async {
    timer?.cancel();
    control.close();
    for (final HttpServer server in servers) {
      await server.close(force: true);
    }
  }

  timer = Timer(request.hold, () => unawaited(release()));
  control.listen((Object? released) async {
    await release();
    if (released is SendPort) {
      released.send(null);
    }
  });
  for (final HttpServer server in servers) {
    server.listen(
      (HttpRequest received) => unawaited(_answerAbandoned(received, request)),
      onError: (Object _) {},
    );
  }
  request.ready.send(control.sendPort);
}

/// Answers a request to an abandoned port: status 400 and the failed page of its run, whatever
/// the request is. Its body is dropped unread (see [_dropBody]).
Future<void> _answerAbandoned(
  HttpRequest received,
  _HoldRequest request,
) async {
  await _dropBody(received);
  await _writePage(
    received,
    HttpStatus.badRequest,
    html: request.html,
    contentSecurityPolicy: request.contentSecurityPolicy,
    referrerPolicy: request.referrerPolicy,
  );
}

/// Reads the body of [request] and drops it, up to [_maxDrainedBytes] and for at most
/// [_pageGrace]: an answer sent while unread data waits closes the connection with a reset, and
/// the browser then shows an error of its own instead of the page.
Future<void> _dropBody(HttpRequest request) async {
  int seen = 0;
  try {
    await for (final Uint8List chunk in request.timeout(_pageGrace)) {
      seen += chunk.length;
      if (seen > _maxDrainedBytes) {
        return;
      }
    }
  } on Object {
    // A body that stalls or breaks off: the page is sent anyway.
  }
}

/// Writes a page of the loopback server to [request] with its fixed headers.
Future<void> _writePage(
  HttpRequest request,
  int status, {
  required String html,
  required String contentSecurityPolicy,
  required String referrerPolicy,
  String? refusal,
}) async {
  try {
    final HttpResponse response = request.response
      ..statusCode = status
      ..headers.contentType = ContentType.html
      ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
      ..headers.set('referrer-policy', referrerPolicy)
      ..headers.set('x-content-type-options', 'nosniff')
      ..headers.set('x-frame-options', 'DENY')
      ..headers.set('content-security-policy', contentSecurityPolicy);
    if (refusal != null) {
      response.headers.set('x-secure-flow-refusal', refusal);
    }
    response.write(html);
    await response.close();
  } on Object {
    // The browser went away, or the server was closed; nothing to tell it.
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

  /// The URL of the run was handed to the presenter.
  bool _shown = false;

  /// An answer ended the run: its parser returned a result, or failed for good.
  bool _answerTaken = false;

  /// Whether the URL was shown and no answer ended the run (the timeout, the cancel or the
  /// presenter did, or the run still goes on): an answer may still come to its port.
  bool get abandoned => _shown && !_answerTaken;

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
      Future<void>.sync(() {
        final Uri url = flow.start(session);
        _shown = true;
        return show(url);
      }).then<void>(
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

  void handle(HttpRequest request) => unawaited(_guarded(request));

  /// [_dispatch], with a request that `dart:io` cannot read (a header it refuses to parse)
  /// answered as a rejected one. Without this its error has no handler, and an unhandled error
  /// ends a command line tool.
  Future<void> _guarded(HttpRequest request) async {
    try {
      await _dispatch(request);
    } on HttpException {
      await _reject(request, _Refusal.malformed);
    } on FormatException {
      await _reject(request, _Refusal.malformed);
    }
  }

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
    final List<String> origins = request.headers['origin'] ?? const <String>[];
    if (origins.length > 1 ||
        !_fromAllowedOrigin(origins.isEmpty ? null : origins.single)) {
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
      _answerTaken = true;
      _parsing = null;
      await _respond(request, HttpStatus.badRequest, flow.failedPage);
      _fail(error, stackTrace);
      return;
    }
    if (_decided) {
      return;
    }
    _decided = true;
    _answerTaken = true;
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
  /// `malformed`, `state`), never a value of the request or of the run.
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
  }) {
    final ({String html, String contentSecurityPolicy}) rendered = renderPage(
      page,
    );
    return _writePage(
      request,
      status,
      html: rendered.html,
      contentSecurityPolicy: rendered.contentSecurityPolicy,
      referrerPolicy: page.referrerPolicy,
      refusal: refusal,
    );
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
  /// The sockets are `shared`: other isolates of this process may bind the same port (the one that
  /// holds the port of a run that ended without an answer does), other processes may not. A hold
  /// of this isolate on [port] ends once the new server is bound.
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
        shared: true,
      );
      if (!alsoIPv6) {
        await _releaseHeldPort(ipv4.port);
        return LoopbackServer._(<HttpServer>[ipv4]);
      }
      try {
        final HttpServer ipv6 = await HttpServer.bind(
          InternetAddress.loopbackIPv6,
          ipv4.port,
          v6Only: true,
          shared: true,
        );
        await _releaseHeldPort(ipv4.port);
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
  malformed('malformed', '(Refused: the request cannot be read.)'),
  state('state', '(Refused: it does not carry the state of this run.)');

  const _Refusal(this.header, this.text);

  /// The value of the `x-secure-flow-refusal` header.
  final String header;

  /// The sentence added to the rejected page.
  final String text;
}
