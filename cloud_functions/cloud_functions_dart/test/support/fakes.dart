/// Shared test doubles for `cloud_functions_dart`: a fake server ([FakeServer]) that records each
/// request and answers it from a script ([ScriptedAnswer]), SSE frame builders, fake Auth and App
/// Check providers, an unsigned-JWT helper, an app factory, a [Probe] for futures driven by fake
/// time, microtask-hop helpers ([afterHops], [hopsUntil]) and a stream harness on fake time
/// ([FakeTimeStream]).
///
/// A unary call:
///
/// ```dart
/// final FirebaseApp app = testApp();
/// final FakeServer server = FakeServer()..enqueue(ScriptedAnswer.result(<String, Object?>{'a': 1}));
/// final FirebaseFunctions functions = FirebaseFunctions.test(app, httpClient: server);
/// final HttpsCallableResult result = await functions.httpsCallable('f').call(<String, Object?>{});
/// expect(server.requests.single.json, <String, Object?>{'data': <String, Object?>{}});
/// ```
///
/// A stream fed by the test on fake time:
///
/// ```dart
/// fakeAsync((FakeAsync async) {
///   final FakeServer server = FakeServer()..enqueue(ScriptedAnswer.live(headers: sseHeaders));
///   // … listen to callable.stream() …
///   async.flushMicrotasks();
///   server.exchanges.single.body.addText(ssePing);
///   async.elapse(const Duration(seconds: 2));
///   server.exchanges.single.body..addText(sseResult(1))..close();
/// });
/// ```
///
/// Endless and generated bodies ([ScriptedAnswer.endless], [ScriptedAnswer.generated]) produce
/// data on every event-loop turn: use them in real-async tests only, never inside `fakeAsync`
/// (its `flushMicrotasks` would never return).
library;

import 'dart:async';
import 'dart:convert';

import 'package:cloud_functions_dart/cloud_functions_dart.dart';
import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

// ---------------------------------------------------------------------------------------------
// Constants
// ---------------------------------------------------------------------------------------------

/// The project id of [newTestApp] and [testApp].
const String demoProjectId = 'demo-functions';

/// The API key of [newTestApp]. Not a real key.
const String fakeApiKey = 'FAKE-API-KEY';

/// The Auth token a [FakeAuthProvider] gives by default. Not a real token.
const String fakeAuthToken = 'FAKE-AUTH-TOKEN';

/// The session token a [FakeAppCheckProvider] gives by default. Not a real token.
const String fakeAppCheckToken = 'FAKE-APPCHECK-SESSION-TOKEN';

/// The limited-use token a [FakeLimitedUseProvider] gives by default. Not a real token.
const String fakeLimitedUseToken = 'FAKE-APPCHECK-LIMITED-TOKEN';

/// The production URL of the function `f` in `us-central1` of [demoProjectId].
final Uri productionUrlOfF = Uri.parse(
  'https://us-central1-$demoProjectId.cloudfunctions.net/f',
);

/// `Content-Type: application/json`, for JSON answers.
const Map<String, String> jsonHeaders = <String, String>{
  'content-type': 'application/json; charset=utf-8',
};

/// `Content-Type: text/event-stream`, for SSE answers.
const Map<String, String> sseHeaders = <String, String>{
  'content-type': 'text/event-stream',
};

/// `Content-Type: text/html`, for the HTML pages of a proxy or of Google's front end.
const Map<String, String> htmlHeaders = <String, String>{
  'content-type': 'text/html; charset=utf-8',
};

// ---------------------------------------------------------------------------------------------
// Apps
// ---------------------------------------------------------------------------------------------

int _appCount = 0;

/// A new app with a unique name, demo options ([demoProjectId], [fakeApiKey]) and no token
/// provider. The caller deletes it; prefer [testApp] outside `fakeAsync`.
///
/// [projectId] replaces [demoProjectId]; pass null for an app without a project id.
FirebaseApp newTestApp({String? projectId = demoProjectId}) =>
    FirebaseApp.withOptions(
      FirebaseOptions(
        apiKey: fakeApiKey,
        appId: '1:1234567890:web:functionstest',
        projectId: projectId,
      ),
      name: 'functions-test-${_appCount++}',
    );

/// [newTestApp], deleted when the test ends (`addTearDown`).
///
/// Inside `fakeAsync` use [newTestApp] and do not await `delete()` in the fake zone.
FirebaseApp testApp({String? projectId = demoProjectId}) {
  final FirebaseApp app = newTestApp(projectId: projectId);
  addTearDown(app.delete);
  return app;
}

/// Installs [auth] on [app] and forgets the warm-up call the app's setter makes
/// (`getAccessToken(forceRefresh: true)`), so [FakeAuthProvider.calls] and
/// [FakeAuthProvider.waiting] hold only the calls of the code under test.
void installAuth(FirebaseApp app, FakeAuthProvider auth) {
  // Test fake: the tests set answer to positional closures, as in the other packages.
  // ignore: avoid_positional_boolean_parameters
  final Future<GetTokenResult> Function(bool) answer = auth.answer;
  auth.answer = (bool _) async => GetTokenResult('');
  app.authProvider = auth;
  auth
    ..answer = answer
    ..calls.clear()
    ..waiting.clear();
}

// ---------------------------------------------------------------------------------------------
// JWT
// ---------------------------------------------------------------------------------------------

/// An unsigned JWT (`alg: none`, empty signature) for user [uid] of [projectId], valid for an
/// hour from [issuedAt] (default: now). The Functions emulator accepts it as an ID token.
///
/// [claims] are added to (and override) the payload.
String unsignedJwt({
  String uid = 'user123',
  String projectId = demoProjectId,
  DateTime? issuedAt,
  Map<String, Object?> claims = const <String, Object?>{},
}) {
  final int iat = (issuedAt ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000;
  String part(Map<String, Object?> json) =>
      base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
  final Map<String, Object?> payload = <String, Object?>{
    'iss': 'https://securetoken.google.com/$projectId',
    'aud': projectId,
    'auth_time': iat,
    'user_id': uid,
    'sub': uid,
    'iat': iat,
    'exp': iat + 3600,
    'firebase': <String, Object?>{
      'identities': <String, Object?>{},
      'sign_in_provider': 'custom',
    },
    ...claims,
  };
  return '${part(<String, Object?>{'alg': 'none', 'typ': 'JWT'})}.${part(payload)}.';
}

// ---------------------------------------------------------------------------------------------
// SSE frames and byte splitting
// ---------------------------------------------------------------------------------------------

/// A heartbeat line of the Functions backend, followed by its blank line.
const String ssePing = ': ping\n\n';

/// One SSE event `data: <json of [value]>` and its blank line.
String sseFrame(Object? value) => 'data: ${jsonEncode(value)}\n\n';

/// A message event: `data: {"message": [value]}`.
String sseMessage(Object? value) =>
    sseFrame(<String, Object?>{'message': value});

/// A result event: `data: {"result": [value]}`.
String sseResult(Object? value) => sseFrame(<String, Object?>{'result': value});

/// An error event: `data: {"error": {"status": [status], "message": [message], "details": …}}`.
/// Fields passed as null are left out.
String sseError({String? status, String? message, Object? details}) => sseFrame(
  <String, Object?>{'error': errorEnvelopeBody(status, message, details)},
);

/// The `error` object of an envelope; null fields are left out.
Map<String, Object?> errorEnvelopeBody(
  String? status,
  String? message, [
  Object? details,
]) => <String, Object?>{
  'status': ?status,
  'message': ?message,
  'details': ?details,
};

/// [bytes] cut at each offset of [cuts] (ascending, inside the list). Use it to split a frame
/// across chunks, also inside a UTF-8 sequence.
List<List<int>> splitAt(List<int> bytes, List<int> cuts) {
  final List<List<int>> chunks = <List<int>>[];
  int start = 0;
  for (final int cut in cuts) {
    chunks.add(bytes.sublist(start, cut));
    start = cut;
  }
  chunks.add(bytes.sublist(start));
  return chunks;
}

/// [bytes] in chunks of [size] bytes (the last may be shorter). A size of 1 splits every UTF-8
/// sequence.
List<List<int>> chunksOf(List<int> bytes, int size) => <List<int>>[
  for (int start = 0; start < bytes.length; start += size)
    bytes.sublist(
      start,
      start + size > bytes.length ? bytes.length : start + size,
    ),
];

/// [chunk] [count] times, built lazily one chunk at a time; [count] null repeats it forever.
/// Pass it to [ScriptedAnswer.generated].
Iterable<List<int>> repeatChunk(List<int> chunk, {int? count}) sync* {
  for (int i = 0; count == null || i < count; i++) {
    yield chunk;
  }
}

// ---------------------------------------------------------------------------------------------
// Fake server
// ---------------------------------------------------------------------------------------------

/// How the [FakeServer] answers one request.
///
/// A body is a list of chunks ([ScriptedAnswer.chunks]), a lazily pulled iterable
/// ([ScriptedAnswer.generated], [ScriptedAnswer.endless]), or
/// nothing yet ([ScriptedAnswer.live]: the test feeds [FakeExchange.body]). [bodyError] is raised on the body
/// after the scripted chunks; [failure] makes `send` fail instead of answering.
final class ScriptedAnswer {
  /// An answer with [status], [headers] and the body [chunks], sent as they are.
  ScriptedAnswer.chunks(
    List<List<int>> chunks, {
    this.status = 200,
    this.headers = const <String, String>{},
    this.responseUrl,
    this.holdHeaders = false,
    this.headersDelay,
    this.bodyError,
  }) : _source = (() => chunks),
       failure = null,
       live = false;

  /// An answer whose body chunks are pulled one at a time from [source()] while the listener
  /// is not paused. For size tests (a 1 GiB stream in 1 MiB chunks); real async only.
  ScriptedAnswer.generated(
    Iterable<List<int>> Function() source, {
    this.status = 200,
    this.headers = const <String, String>{},
    this.responseUrl,
    this.bodyError,
  }) : _source = source,
       holdHeaders = false,
       headersDelay = null,
       failure = null,
       live = false;

  /// A body without end: [chunk] repeated until the listener cancels or the request is aborted.
  /// Real async only.
  ScriptedAnswer.endless(
    List<int> chunk, {
    int status = 200,
    Map<String, String> headers = const <String, String>{},
  }) : this.generated(
         () => repeatChunk(chunk),
         status: status,
         headers: headers,
       );

  /// An answer whose body the test feeds through [FakeExchange.body] (`add`, `addText`,
  /// `addError`, `close`). The headers come at once, after [headersDelay], or when the test
  /// calls [FakeExchange.releaseHeaders] if [holdHeaders] is true.
  ScriptedAnswer.live({
    this.status = 200,
    this.headers = const <String, String>{},
    this.responseUrl,
    this.holdHeaders = false,
    this.headersDelay,
  }) : _source = null,
       bodyError = null,
       failure = null,
       live = true;

  /// `send` fails with [error], typically an `http.ClientException`.
  ScriptedAnswer.failure(Object error)
    : _source = null,
      status = 0,
      headers = const <String, String>{},
      responseUrl = null,
      holdHeaders = false,
      headersDelay = null,
      bodyError = null,
      live = false,
      failure = error;

  /// [text] as UTF-8 in one chunk, or in chunks of [chunkSize] bytes.
  factory ScriptedAnswer.text(
    String text, {
    int status = 200,
    Map<String, String> headers = const <String, String>{},
    int? chunkSize,
    Object? bodyError,
  }) {
    final List<int> bytes = utf8.encode(text);
    return ScriptedAnswer.chunks(
      chunkSize == null ? <List<int>>[bytes] : chunksOf(bytes, chunkSize),
      status: status,
      headers: headers,
      bodyError: bodyError,
    );
  }

  /// `jsonEncode(body)` with [jsonHeaders] (plus [headers]).
  factory ScriptedAnswer.json(
    Object? body, {
    int status = 200,
    Map<String, String> headers = const <String, String>{},
  }) => ScriptedAnswer.text(
    jsonEncode(body),
    status: status,
    headers: <String, String>{...jsonHeaders, ...headers},
  );

  /// A 200 answer `{"result": value}`.
  factory ScriptedAnswer.result(Object? value) =>
      ScriptedAnswer.json(<String, Object?>{'result': value});

  /// An error envelope `{"error": {"status": …, "message": …, "details": …}}` with HTTP [status];
  /// null fields are left out.
  factory ScriptedAnswer.envelope(
    int status, {
    String? errorStatus,
    String? message,
    Object? details,
  }) => ScriptedAnswer.json(<String, Object?>{
    'error': errorEnvelopeBody(errorStatus, message, details),
  }, status: status);

  /// An SSE answer of [text] (frames built with [sseFrame], [ssePing] …) with [sseHeaders].
  ///
  /// [chunkSize] splits the UTF-8 bytes evenly; [cuts] splits them at the given offsets (see
  /// [splitAt]). [bodyError] is raised after the last chunk instead of a clean end.
  factory ScriptedAnswer.sse(
    String text, {
    int status = 200,
    int? chunkSize,
    List<int>? cuts,
    Object? bodyError,
  }) {
    final List<int> bytes = utf8.encode(text);
    final List<List<int>> chunks = cuts != null
        ? splitAt(bytes, cuts)
        : chunkSize != null
        ? chunksOf(bytes, chunkSize)
        : <List<int>>[bytes];
    return ScriptedAnswer.chunks(
      chunks,
      status: status,
      headers: sseHeaders,
      bodyError: bodyError,
    );
  }

  /// The HTTP status.
  final int status;

  /// The response headers.
  final Map<String, String> headers;

  /// The URL the response says it came from (`BaseResponseWithUrl.url`); the request's when null.
  final Uri? responseUrl;

  /// When true, the headers wait for [FakeExchange.releaseHeaders].
  final bool holdHeaders;

  /// When set, the headers arrive after this much (fake or real) time.
  final Duration? headersDelay;

  /// Raised on the body after the scripted chunks (then the body closes).
  final Object? bodyError;

  /// When set, `send` fails with it.
  final Object? failure;

  /// True for [ScriptedAnswer.live].
  final bool live;

  final Iterable<List<int>> Function()? _source;
}

/// A request the [FakeServer] received, copied at the moment `send` was called.
final class RecordedRequest {
  RecordedRequest._(this.request, this.bodyBytes)
    : method = request.method,
      url = request.url,
      headers = Map<String, String>.unmodifiable(request.headers);

  /// The request object itself.
  final http.BaseRequest request;

  /// The HTTP method.
  final String method;

  /// The URL.
  final Uri url;

  /// The headers, as the code under test set them (keys as given; `package:http` keeps them
  /// case-insensitive in the request but this copy is a plain map, so prefer [header]).
  final Map<String, String> headers;

  /// The body bytes.
  final List<int> bodyBytes;

  /// True once the request's `abortTrigger` completed (also when the server ignores aborts).
  bool aborted = false;

  /// The body decoded as UTF-8.
  String get body => utf8.decode(bodyBytes);

  /// The body decoded as JSON.
  Object? get json => jsonDecode(body);

  /// The value of header [name], looked up case-insensitively.
  String? header(String name) {
    final String lower = name.toLowerCase();
    for (final MapEntry<String, String> entry in headers.entries) {
      if (entry.key.toLowerCase() == lower) {
        return entry.value;
      }
    }
    return null;
  }

  /// True when the request carries an `http.Abortable` abort trigger.
  bool get isAbortable => switch (request) {
    http.Abortable(:final Future<void>? abortTrigger) => abortTrigger != null,
    _ => false,
  };
}

/// The response body of one exchange. Scripted chunks flow into it on their own; for a
/// [ScriptedAnswer.live] answer the test calls [add], [addText], [addError] and [close].
final class FakeBody {
  FakeBody._(this._url, this._source, this._error);

  final Uri _url;
  final Iterable<List<int>> Function()? _source;
  final Object? _error;
  StreamSubscription<List<int>>? _feed;

  late final StreamController<List<int>> _controller =
      StreamController<List<int>>(
        onListen: _onListen,
        onPause: () {
          paused = true;
          _feed?.pause();
        },
        onResume: () {
          paused = false;
          _feed?.resume();
        },
        onCancel: () {
          cancelled = true;
          unawaited(_feed?.cancel());
          _feed = null;
        },
      );

  /// The body stream handed to the code under test; [bytesRead] counts what it delivered.
  late final Stream<List<int>> stream = _controller.stream.map((
    List<int> chunk,
  ) {
    bytesRead += chunk.length;
    return chunk;
  });

  /// True once the body was listened to.
  bool listened = false;

  /// True once the listener cancelled its subscription.
  bool cancelled = false;

  /// True while the listener holds the subscription paused.
  bool paused = false;

  /// The bytes delivered to the listener.
  int bytesRead = 0;

  /// True once the body was closed (cleanly, by an error or by an abort).
  bool get isClosed => _controller.isClosed;

  void _onListen() {
    listened = true;
    final Iterable<List<int>> Function()? source = _source;
    if (source == null) {
      return;
    }
    _feed = Stream<List<int>>.fromIterable(source()).listen(
      add,
      onDone: () {
        final Object? error = _error;
        if (error != null) {
          addError(error);
        }
        close();
      },
    );
  }

  /// Adds [chunk] unless the body was closed.
  void add(List<int> chunk) {
    if (!_controller.isClosed) {
      _controller.add(chunk);
    }
  }

  /// Adds [text] as UTF-8 unless the body was closed.
  void addText(String text) => add(utf8.encode(text));

  /// Raises [error] on the body unless it was closed.
  void addError(Object error, [StackTrace? stackTrace]) {
    if (!_controller.isClosed) {
      _controller.addError(error, stackTrace);
    }
  }

  /// Ends the body.
  void close() {
    unawaited(_feed?.cancel());
    _feed = null;
    if (!_controller.isClosed) {
      unawaited(_controller.close());
    }
  }

  /// What the clients of `package:http` do on abort: raise `RequestAbortedException`, then close.
  void abort() {
    addError(http.RequestAbortedException(_url));
    close();
  }
}

/// A streamed response that carries the URL it came from, as the clients of `package:http` give.
final class FakeResponse extends http.StreamedResponse
    implements http.BaseResponseWithUrl {
  /// A response from [url].
  FakeResponse(
    super.stream,
    super.statusCode, {
    required this.url,
    super.headers,
    super.request,
  });

  @override
  final Uri url;
}

/// One request and its answer in progress.
final class FakeExchange {
  FakeExchange._(this.request, this.answer)
    : body = FakeBody._(request.url, answer._source, answer.bodyError);

  /// What the code under test sent.
  final RecordedRequest request;

  /// The script of the answer.
  final ScriptedAnswer answer;

  /// The response body.
  final FakeBody body;

  final Completer<http.StreamedResponse> _response =
      Completer<http.StreamedResponse>();
  Timer? _headersTimer;

  /// True once the headers were delivered (or failed by an abort).
  bool get headersSent => _response.isCompleted;

  /// Delivers the response headers now, unless they were delivered or the request was aborted.
  void releaseHeaders() {
    _headersTimer?.cancel();
    if (_response.isCompleted) {
      return;
    }
    _response.complete(
      FakeResponse(
        body.stream,
        answer.status,
        url: answer.responseUrl ?? request.url,
        headers: answer.headers,
        request: request.request,
      ),
    );
  }

  void _abort() {
    _headersTimer?.cancel();
    if (!_response.isCompleted) {
      // A scripted send failure never awaits this future; mark its error handled so a late abort
      // is not an unhandled error. A listener that does await it still receives the error.
      _response.future.ignore();
      _response.completeError(http.RequestAbortedException(request.url));
    }
    body.abort();
  }
}

/// An `http.Client` that records every request and answers it from a script.
///
/// The answer for a request is, in order: the next [enqueue]d answer, else [handler]'s, else
/// [answer]. With none of them `send` fails with a `StateError` naming the URL, and the request
/// is still recorded.
///
/// It honours the abort trigger of an `http.Abortable` request as the clients of `package:http`
/// do: before the headers `send` fails with `RequestAbortedException`; after them the body raises
/// it and closes. With `honourAbort: false` the abort is only recorded ([RecordedRequest.aborted],
/// [aborts]) and the answer goes on, so a test can prove the library stopped reading by itself
/// (check [FakeBody.cancelled]).
///
/// Responses implement `http.BaseResponseWithUrl`; set [ScriptedAnswer.responseUrl] to fake a
/// followed redirect.
final class FakeServer extends http.BaseClient {
  /// A server that answers with [answer] when nothing was enqueued and [handler] is null.
  FakeServer({this.answer, this.handler, this.honourAbort = true});

  /// A server that answers the requests with [answers], in order.
  FakeServer.answering(
    Iterable<ScriptedAnswer> answers, {
    this.honourAbort = true,
  }) : answer = null,
       handler = null {
    _queue.addAll(answers);
  }

  /// The answer when the queue is empty and [handler] is null.
  ScriptedAnswer? answer;

  /// Picks the answer for a request when the queue is empty.
  ScriptedAnswer Function(RecordedRequest request)? handler;

  /// When false, aborts are only recorded.
  final bool honourAbort;

  final List<ScriptedAnswer> _queue = <ScriptedAnswer>[];

  /// Every exchange, in the order the requests arrived.
  final List<FakeExchange> exchanges = <FakeExchange>[];

  /// Every request received, in order.
  List<RecordedRequest> get requests => <RecordedRequest>[
    for (final FakeExchange exchange in exchanges) exchange.request,
  ];

  /// How many abort triggers completed.
  int aborts = 0;

  /// How many times [close] was called.
  int closeCalls = 0;

  /// True once [close] was called.
  bool get closed => closeCalls > 0;

  /// Adds [answer] to the queue of answers.
  void enqueue(ScriptedAnswer answer) => _queue.add(answer);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final RecordedRequest recorded = RecordedRequest._(
      request,
      request is http.Request
          ? request.bodyBytes
          : await request.finalize().toBytes(),
    );
    final ScriptedAnswer? next = _queue.isNotEmpty
        ? _queue.removeAt(0)
        : handler?.call(recorded) ?? answer;
    if (next == null) {
      exchanges.add(
        FakeExchange._(recorded, ScriptedAnswer.failure(_unscripted(request))),
      );
      throw _unscripted(request);
    }
    final FakeExchange exchange = FakeExchange._(recorded, next);
    exchanges.add(exchange);
    if (request case http.Abortable(
      abortTrigger: final Future<void> trigger?,
    )) {
      unawaited(
        trigger.then(
          (void _) => _onAbort(exchange),
          onError: (Object _) => _onAbort(exchange),
        ),
      );
    }
    final Object? failure = next.failure;
    if (failure != null) {
      return Future<http.StreamedResponse>.error(failure);
    }
    final Duration? delay = next.headersDelay;
    if (delay != null) {
      exchange._headersTimer = Timer(delay, exchange.releaseHeaders);
    } else if (!next.holdHeaders) {
      exchange.releaseHeaders();
    }
    return exchange._response.future;
  }

  StateError _unscripted(http.BaseRequest request) =>
      StateError('FakeServer: no answer scripted for ${request.url}');

  void _onAbort(FakeExchange exchange) {
    aborts++;
    exchange.request.aborted = true;
    if (honourAbort) {
      exchange._abort();
    }
  }

  @override
  void close() => closeCalls++;
}

/// An `http.Client` whose `send` fails with an `http.ClientException` whose message and `uri`
/// hold [url] (for the leakage tests: put a `?key=<marker>` in it).
///
/// With [afterHeaders] true it answers 200 with [sseHeaders] and raises the exception from the
/// body stream instead.
final class ThrowingClient extends http.BaseClient {
  /// A client that fails every request.
  ThrowingClient(this.url, {this.afterHeaders = false});

  /// The URL named by the exception.
  final Uri url;

  /// When true the failure comes from the body, after the headers.
  final bool afterHeaders;

  /// How many requests were sent.
  int sends = 0;

  /// The exception thrown.
  http.ClientException get exception =>
      http.ClientException('Connection failed: $url', url);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    sends++;
    if (!afterHeaders) {
      throw exception;
    }
    return FakeResponse(
      Stream<List<int>>.error(exception),
      200,
      url: request.url,
      headers: sseHeaders,
      request: request,
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Token providers
// ---------------------------------------------------------------------------------------------

/// An Auth provider whose answer a test sets. [calls] holds the `forceRefresh` of every call.
///
/// Install it with [installAuth], not `app.authProvider = …`, so the setter's warm-up call is not
/// counted.
final class FakeAuthProvider extends AuthTokenProvider {
  /// A provider that gives [token] at once.
  FakeAuthProvider([String token = fakeAuthToken])
    : answer = ((bool _) async => GetTokenResult(token));

  /// A provider that answers every call with [answer].
  FakeAuthProvider.answering(this.answer);

  /// A provider whose every call fails with [error] (asynchronously).
  FakeAuthProvider.throwing(Object error)
    : answer = ((bool _) => Future<GetTokenResult>.error(error));

  /// What a call returns; it may throw synchronously.
  // Test fake: the tests set answer to positional closures, as in the other packages.
  // ignore: avoid_positional_boolean_parameters
  Future<GetTokenResult> Function(bool forceRefresh) answer;

  /// The `uid` the provider reports.
  String? fakeUid;

  /// The `forceRefresh` argument of every call, in order.
  final List<bool> calls = <bool>[];

  /// The completers of the calls made after [holdCalls], in order.
  final List<Completer<GetTokenResult>> waiting = <Completer<GetTokenResult>>[];

  /// How many calls were made.
  int get callCount => calls.length;

  /// How many calls passed `forceRefresh: true`.
  int get forcedCalls => calls.where((bool forced) => forced).length;

  /// Makes every later call wait until the test completes its entry of [waiting] (or never: a
  /// provider that hangs).
  void holdCalls() {
    answer = (bool _) {
      final Completer<GetTokenResult> completer = Completer<GetTokenResult>();
      waiting.add(completer);
      return completer.future;
    };
  }

  @override
  Future<GetTokenResult> getAccessToken({required bool forceRefresh}) {
    calls.add(forceRefresh);
    return answer(forceRefresh);
  }

  @override
  String? get uid => fakeUid;

  @override
  Stream<AuthTokenChange> get onTokenChanged =>
      const Stream<AuthTokenChange>.empty();
}

/// An App Check provider that cannot mint limited-use tokens. [calls] holds the `forceRefresh` of
/// every `getToken` call.
base class FakeAppCheckProvider extends AppCheckTokenProvider {
  /// A provider that gives [token] at once.
  FakeAppCheckProvider([String token = fakeAppCheckToken])
    : answer = ((bool _) async => AppCheckTokenResult(token));

  /// A provider that answers every `getToken` call with [answer].
  FakeAppCheckProvider.answering(this.answer);

  /// A provider whose every `getToken` call fails with [error] (asynchronously).
  FakeAppCheckProvider.throwing(Object error)
    : answer = ((bool _) => Future<AppCheckTokenResult>.error(error));

  /// A provider that reports a failed request: the placeholder token
  /// (`AppCheckTokenResult.placeholderToken`) with [error].
  FakeAppCheckProvider.placeholder([Object error = 'FAKE-APPCHECK-ERROR'])
    : answer = ((bool _) async => AppCheckTokenResult.failure(error));

  /// What `getToken` returns; it may throw synchronously.
  // Test fake: the tests set answer to positional closures, as in the other packages.
  // ignore: avoid_positional_boolean_parameters
  Future<AppCheckTokenResult> Function(bool forceRefresh) answer;

  /// The `forceRefresh` argument of every `getToken` call, in order.
  final List<bool> calls = <bool>[];

  /// The completers of the `getToken` calls made after [holdCalls], in order.
  final List<Completer<AppCheckTokenResult>> waiting =
      <Completer<AppCheckTokenResult>>[];

  /// How many `getToken` calls were made.
  int get callCount => calls.length;

  /// Makes every later `getToken` call wait until the test completes its entry of [waiting].
  void holdCalls() {
    answer = (bool _) {
      final Completer<AppCheckTokenResult> completer =
          Completer<AppCheckTokenResult>();
      waiting.add(completer);
      return completer.future;
    };
  }

  @override
  Future<AppCheckTokenResult> getToken({required bool forceRefresh}) {
    calls.add(forceRefresh);
    return answer(forceRefresh);
  }

  @override
  Stream<AppCheckTokenResult> get onTokenChanged =>
      const Stream<AppCheckTokenResult>.empty();
}

/// An App Check provider that can mint limited-use tokens. `getToken` behaves as
/// [FakeAppCheckProvider]; `getLimitedUseToken` follows [limitedAnswer].
final class FakeLimitedUseProvider extends FakeAppCheckProvider
    implements LimitedUseAppCheckTokenProvider {
  /// A provider that gives [token] as its session token and [limitedToken] for each mint.
  FakeLimitedUseProvider({
    String token = fakeAppCheckToken,
    String limitedToken = fakeLimitedUseToken,
  }) : limitedAnswer = (() async => AppCheckTokenResult(limitedToken)),
       super(token);

  /// What `getLimitedUseToken` returns; it may throw synchronously.
  Future<AppCheckTokenResult> Function() limitedAnswer;

  /// How many times `getLimitedUseToken` was called.
  int limitedCalls = 0;

  /// The completers of the `getLimitedUseToken` calls made after [holdLimitedCalls], in order.
  final List<Completer<AppCheckTokenResult>> limitedWaiting =
      <Completer<AppCheckTokenResult>>[];

  /// Makes every later `getLimitedUseToken` call wait for its entry of [limitedWaiting].
  void holdLimitedCalls() {
    limitedAnswer = () {
      final Completer<AppCheckTokenResult> completer =
          Completer<AppCheckTokenResult>();
      limitedWaiting.add(completer);
      return completer.future;
    };
  }

  @override
  Future<AppCheckTokenResult> getLimitedUseToken() {
    limitedCalls++;
    return limitedAnswer();
  }
}

// ---------------------------------------------------------------------------------------------
// Futures on fake time
// ---------------------------------------------------------------------------------------------

/// What became of a future that fake time drives: read it after `flushMicrotasks` or `elapse`.
/// It listens at once, so the future's error is never unhandled.
final class Probe<T> {
  /// Listens to [future] at once.
  Probe(Future<T> future) {
    future.then<void>(
      (T value) {
        _value = value;
        _hasValue = true;
      },
      onError: (Object error, StackTrace stackTrace) {
        _error = error;
        _stackTrace = stackTrace;
      },
    );
  }

  T? _value;
  bool _hasValue = false;
  Object? _error;
  StackTrace? _stackTrace;

  /// Whether the future has completed, with a value or an error.
  bool get isDone => _hasValue || _error != null;

  /// The value; fails the test when the future failed or has not completed.
  T get value {
    expect(_error, isNull, reason: 'the future failed: $_error');
    expect(_hasValue, isTrue, reason: 'the future has not completed');
    return _value as T;
  }

  /// The error; fails the test when the future gave a value or has not completed.
  Object get error {
    expect(_hasValue, isFalse, reason: 'the future completed with a value');
    expect(_error, isNotNull, reason: 'the future has not completed');
    return _error!;
  }

  /// The stack trace that came with [error].
  StackTrace get stackTrace {
    error;
    return _stackTrace!;
  }
}

/// Listens to a stream at once and records its events, errors and end (for `fakeAsync` tests).
final class StreamRecorder<T> {
  /// Listens to [stream].
  StreamRecorder(Stream<T> stream) {
    subscription = stream.listen(
      events.add,
      onError: (Object error, StackTrace stackTrace) => errors.add(error),
      onDone: () => done = true,
    );
  }

  /// The subscription; pause, resume or cancel it to drive the code under test. Do not await
  /// its `cancel()` inside `fakeAsync`.
  late final StreamSubscription<T> subscription;

  /// The events received, in order.
  final List<T> events = <T>[];

  /// The errors received, in order.
  final List<Object> errors = <Object>[];

  /// True once the stream ended.
  bool done = false;
}

// ---------------------------------------------------------------------------------------------
// Microtask hops
// ---------------------------------------------------------------------------------------------

/// Runs [action] after [hops] microtasks, each scheduled behind the ones already queued; with 0
/// hops at once.
void afterHops(int hops, void Function() action) {
  if (hops == 0) {
    action();
    return;
  }
  scheduleMicrotask(() => afterHops(hops - 1, action));
}

/// The fewest hops, counted as [afterHops] counts them from now, after which [condition] holds,
/// or null when it does not hold within [maxHops]. Flushes the microtasks of [async].
///
/// Use it to calibrate a later run with the same setup: an action [afterHops] one hop fewer
/// lands on the last hop before [condition] became true.
int? hopsUntil(
  FakeAsync async,
  bool Function() condition, {
  int maxHops = 200,
}) {
  int? found;
  void step(int hop) {
    if (condition()) {
      found = hop;
      return;
    }
    if (hop < maxHops) {
      scheduleMicrotask(() => step(hop + 1));
    }
  }

  step(0);
  async.flushMicrotasks();
  return found;
}

// ---------------------------------------------------------------------------------------------
// A stream on fake time
// ---------------------------------------------------------------------------------------------

/// One stream of the function `f` on fake time: a new app, a [FirebaseFunctions] on [server]
/// whose timeout runs on the fake clock, and helpers to feed the body.
///
/// Create it inside `fakeAsync` and end with [dispose].
final class FakeTimeStream {
  /// A stream harness on [async] over [server], with the given call timeout and an optional Auth
  /// provider (installed with [installAuth]).
  FakeTimeStream(
    this.async,
    this.server, {
    Duration timeout = const Duration(seconds: 5),
    FakeAuthProvider? auth,
  }) : app = newTestApp() {
    if (auth != null) {
      installAuth(app, auth);
    }
    functions = FirebaseFunctions.test(
      app,
      httpClient: server,
      timeout: timeout,
      elapsed: () => async.elapsed,
    );
  }

  /// The fake time.
  final FakeAsync async;

  /// The client of [functions].
  final FakeServer server;

  /// The app of [functions].
  final FirebaseApp app;

  /// The instance under test.
  late final FirebaseFunctions functions;

  /// Listens to a stream of `f` and lets the request reach the server.
  StreamRecorder<CallableStreamEvent> listen() {
    final StreamRecorder<CallableStreamEvent> recorder =
        StreamRecorder<CallableStreamEvent>(
          functions.httpsCallable('f').stream(),
        );
    async.flushMicrotasks();
    return recorder;
  }

  /// The body of the one exchange.
  FakeBody get body => server.exchanges.single.body;

  /// Feeds [text] to the body, then lets [time] pass.
  void feed(String text, [Duration time = Duration.zero]) {
    body.addText(text);
    async.elapse(time);
  }

  /// Closes the instance and deletes the app without awaiting in the fake zone.
  void dispose() {
    unawaited(functions.close());
    unawaited(app.delete());
    async.flushMicrotasks();
  }
}

// ---------------------------------------------------------------------------------------------
// An abort as the tokens arrive
// ---------------------------------------------------------------------------------------------

/// One call, or one stream, of the function `f` on fake time whose Auth token waits for the
/// test ([answerToken]): for landing an abort a chosen number of microtask hops after the token
/// arrives (§5.9 "No send after a cancel").
///
/// [abort] completes the call's trigger, a synchronous completer, or cancels the stream's
/// subscription, so the call or the stream is aborted in the same step. [sendHop] measures, on a run without an abort, the hop at which the request reaches the
/// server; an abort [afterHops] `sendHop - 1` lands on the last hop before the send, after the
/// token has arrived.
final class TokenArrival {
  /// A call (or, with [stream], a stream) on [async] whose token fetch has started.
  TokenArrival(this.async, {required this.stream})
    : app = newTestApp(),
      auth = FakeAuthProvider()..holdCalls(),
      server = FakeServer(
        answer: stream
            ? ScriptedAnswer.live(headers: sseHeaders, holdHeaders: true)
            : ScriptedAnswer.live(holdHeaders: true),
      ) {
    installAuth(app, auth);
    functions = FirebaseFunctions.test(
      app,
      httpClient: server,
      elapsed: () => async.elapsed,
    );
    final HttpsCallable callable = functions.httpsCallable('f');
    if (stream) {
      recorder = StreamRecorder<CallableStreamEvent>(callable.stream());
    } else {
      call = Probe<HttpsCallableResult>(
        callable.callAbortable(null, abortTrigger: trigger.future),
      );
    }
    async.flushMicrotasks();
    expect(auth.waiting, hasLength(1));
  }

  /// The hop, counted from [answerToken], at which the request of a run without an abort
  /// reaches the server.
  static int sendHop({required bool stream}) {
    int? hop;
    fakeAsync((FakeAsync async) {
      final TokenArrival arrival = TokenArrival(async, stream: stream);
      arrival.answerToken();
      hop = hopsUntil(async, () => arrival.server.requests.isNotEmpty);
      arrival.dispose();
    });
    return hop ?? fail('the request never reached the server');
  }

  /// The fake time.
  final FakeAsync async;

  /// Whether this is a stream rather than a call.
  final bool stream;

  /// The app; its Auth provider is [auth].
  final FirebaseApp app;

  /// The Auth provider, holding its calls.
  final FakeAuthProvider auth;

  /// The client; it holds the response headers.
  final FakeServer server;

  /// The instance under test.
  late final FirebaseFunctions functions;

  /// The abort trigger of the call; synchronous. A stream has none: see [abort].
  final Completer<void> trigger = Completer<void>.sync();

  /// Aborts the call or the stream in this step: completes [trigger], or cancels the
  /// subscription of [recorder]. After a cancel the stream emits nothing more.
  void abort() {
    if (stream) {
      unawaited(recorder!.subscription.cancel());
    } else {
      trigger.complete();
    }
  }

  /// The call, when not [stream].
  Probe<HttpsCallableResult>? call;

  /// The stream, when [stream].
  StreamRecorder<CallableStreamEvent>? recorder;

  /// Hands the Auth token to the waiting fetch.
  void answerToken() =>
      auth.waiting.single.complete(GetTokenResult(fakeAuthToken));

  /// The one error the call or the stream ended with.
  Object get error => stream ? recorder!.errors.single : call!.error;

  /// Closes the instance and deletes the app without awaiting in the fake zone.
  void dispose() {
    unawaited(functions.close());
    unawaited(app.delete());
    async.flushMicrotasks();
  }
}
