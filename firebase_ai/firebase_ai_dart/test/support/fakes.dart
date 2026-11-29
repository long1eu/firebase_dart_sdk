/// Shared test doubles for `firebase_ai_dart`: a fake server ([FakeServer]) that records each
/// request and answers it from a script ([ScriptedAnswer]), response and error-envelope builders,
/// SSE builders, fake Auth and App Check providers, an app factory, a test environment
/// ([AiTestEnv]) and probes ([Probe], [StreamRecorder]) for futures and streams driven by fake
/// time.
///
/// A unary call:
///
/// ```dart
/// final AiTestEnv env = AiTestEnv();
/// env.server.enqueue(ScriptedAnswer.json(generateResponseJson(text: 'hi')));
/// final GenerativeModel model = env.googleAI().generativeModel(model: 'ok');
/// final GenerateContentResponse response =
///     await model.generateContent(<Content>[Content.text('Say hi')]);
/// expect(env.server.requests.single.url, modelUrl('ok', 'generateContent'));
/// ```
///
/// A stream fed by the test on fake time:
///
/// ```dart
/// fakeAsync((FakeAsync async) {
///   final AiTestEnv env = AiTestEnv(autoTearDown: false);
///   env.server.enqueue(ScriptedAnswer.live(headers: sseHeaders));
///   final StreamRecorder<GenerateContentResponse> events = StreamRecorder(
///     env.googleAI().generativeModel(model: 'ok').generateContentStream(prompt),
///   );
///   async.flushMicrotasks();
///   env.server.exchanges.single.body.addText(sseComment());
///   async.elapse(const Duration(seconds: 2));
///   env.server.exchanges.single.body
///     ..addText(sseEvent(generateResponseJson(text: 'a', finishReason: 'STOP')))
///     ..close();
///   async.flushMicrotasks();
///   env.dispose();
/// });
/// ```
///
/// Endless and generated bodies ([ScriptedAnswer.endless], [ScriptedAnswer.generated]) produce
/// data on every event-loop turn: use them in real-async tests only, never inside `fakeAsync`
/// (its `flushMicrotasks` would never return). Bodies with a `gap` use timers and work in both.
library;

import 'dart:async';
import 'dart:convert';

import 'package:firebase_ai_dart/firebase_ai_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

// ---------------------------------------------------------------------------------------------
// Constants
// ---------------------------------------------------------------------------------------------

/// The project id of [newTestApp]; the same as `tool/ai_fake_server.dart`'s paths.
const String demoProjectId = 'demo';

/// The API key of [newTestApp]. Not a real key.
const String fakeApiKey = 'FAKE-API-KEY';

/// The app id of [newTestApp]. Not a real app.
const String fakeAppId = '1:1234567890:web:aitest';

/// The Auth token a [FakeAuthProvider] gives by default. Not a real token.
const String fakeAuthToken = 'FAKE-AUTH-TOKEN';

/// The session token a [FakeAppCheckProvider] gives by default. Not a real token.
const String fakeAppCheckToken = 'FAKE-APPCHECK-SESSION-TOKEN';

/// The limited-use token a [FakeLimitedUseProvider] gives by default. Not a real token.
const String fakeLimitedUseToken = 'FAKE-APPCHECK-LIMITED-TOKEN';

/// The `serverOrigin` every [AiTestEnv] instance uses. Nothing listens there: requests go to the
/// [FakeServer], which never opens a socket.
final Uri testOrigin = Uri.parse('http://127.0.0.1:1');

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
// URLs
// ---------------------------------------------------------------------------------------------

/// The URL of [task] (`generateContent`, `streamGenerateContent` or `countTokens`) on [model]
/// under [origin] (default [testOrigin]), for the Gemini Developer API, or for Agent Platform in
/// [location] when it is set. A `streamGenerateContent` URL carries `?alt=sse`.
Uri modelUrl(
  String model,
  String task, {
  String? location,
  String projectId = demoProjectId,
  Uri? origin,
}) {
  final Uri base = origin ?? testOrigin;
  return Uri(
    scheme: base.scheme,
    host: base.host,
    port: base.hasPort ? base.port : null,
    pathSegments: <String>[
      'v1beta',
      'projects',
      projectId,
      if (location != null) ...<String>[
        'locations',
        location,
        'publishers',
        'google',
      ],
      'models',
      '$model:$task',
    ],
    queryParameters: task == 'streamGenerateContent'
        ? const <String, String>{'alt': 'sse'}
        : null,
  );
}

/// The route key of [url]: its last path segment, `<model>:<task>` (for example
/// `ok:generateContent`), the same on both backends. See [routes].
String routeKey(Uri url) =>
    url.pathSegments.isEmpty ? '' : url.pathSegments.last;

/// A [FakeServer.handler] that answers a `POST` whose [routeKey] is a key of [table] with a fresh
/// answer from that entry, on either backend's path. Any other request gets a 404 with
/// [htmlHeaders], like `tool/ai_fake_server.dart`'s "anything else".
///
/// ```dart
/// final FakeServer server = FakeServer(handler: routes(<String, ScriptedAnswer Function()>{
///   'ok:generateContent': () => ScriptedAnswer.json(generateResponseJson(text: 'hello')),
///   'quota:generateContent': () => ScriptedAnswer.envelope(429, errorStatus: 'RESOURCE_EXHAUSTED'),
/// }));
/// ```
ScriptedAnswer Function(RecordedRequest) routes(
  Map<String, ScriptedAnswer Function()> table,
) => (RecordedRequest request) {
  final ScriptedAnswer Function()? entry = request.method == 'POST'
      ? table[routeKey(request.url)]
      : null;
  return entry?.call() ??
      ScriptedAnswer.text(
        '<html>not found</html>',
        status: 404,
        headers: htmlHeaders,
      );
};

// ---------------------------------------------------------------------------------------------
// Apps
// ---------------------------------------------------------------------------------------------

int _appCount = 0;

/// A new app with a unique name and demo options ([fakeApiKey], [fakeAppId], [demoProjectId]),
/// no token provider, and automatic data collection on unless [dataCollection] is false. The
/// caller deletes it; prefer [testApp] outside `fakeAsync`.
///
/// Pass other values to test option checks: [apiKey] `''` or a value with a CR/LF, [projectId]
/// null, `''` or `'bad/id'`. [appId] must not be empty (`FirebaseApp.withOptions` refuses it).
FirebaseApp newTestApp({
  String apiKey = fakeApiKey,
  String appId = fakeAppId,
  String? projectId = demoProjectId,
  bool dataCollection = true,
}) {
  final FirebaseApp app = FirebaseApp.withOptions(
    FirebaseOptions(apiKey: apiKey, appId: appId, projectId: projectId),
    name: 'ai-test-${_appCount++}',
  );
  if (!dataCollection) {
    // In-memory storage: the value changes at once; the future only reports the write.
    unawaited(app.setAutomaticDataCollectionEnabled(false));
  }
  return app;
}

/// [newTestApp], deleted when the test ends (`addTearDown`).
///
/// Inside `fakeAsync` use [newTestApp] and do not await `delete()` in the fake zone.
FirebaseApp testApp({
  String apiKey = fakeApiKey,
  String appId = fakeAppId,
  String? projectId = demoProjectId,
  bool dataCollection = true,
}) {
  final FirebaseApp app = newTestApp(
    apiKey: apiKey,
    appId: appId,
    projectId: projectId,
    dataCollection: dataCollection,
  );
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
// Test environment
// ---------------------------------------------------------------------------------------------

/// An app, a [FakeServer], a [LogRecorder] and the `FirebaseAI` instances built on them.
///
/// Every instance from [googleAI] and [agentPlatform] uses [server] as its `httpClient`,
/// [testOrigin] as its `serverOrigin` and [log] as its logger, unless told otherwise.
///
/// With `autoTearDown` (the default) [dispose] runs at the end of the test. Inside `fakeAsync`
/// pass `autoTearDown: false` and call [dispose] in the fake zone before it ends.
final class AiTestEnv {
  /// An environment on [app] (default: [newTestApp] with [dataCollection]) and [server]
  /// (default: an empty [FakeServer]).
  AiTestEnv({
    FirebaseApp? app,
    FakeServer? server,
    bool dataCollection = true,
    bool autoTearDown = true,
  }) : app = app ?? newTestApp(dataCollection: dataCollection),
       server = server ?? FakeServer() {
    if (autoTearDown) {
      addTearDown(dispose);
    }
  }

  /// The app the instances use.
  final FirebaseApp app;

  /// The HTTP client of the instances.
  final FakeServer server;

  /// The log lines of the instances (when built with the default logger).
  final LogRecorder log = LogRecorder();

  /// Every instance built, in order.
  final List<FirebaseAI> instances = <FirebaseAI>[];

  /// A Gemini Developer API instance. [httpClient] replaces [server]; [logger] replaces [log].
  FirebaseAI googleAI({
    bool useLimitedUseAppCheckTokens = false,
    http.Client? httpClient,
    AILogger? logger,
    Uri? serverOrigin,
  }) => _keep(
    FirebaseAI.googleAI(
      app: app,
      useLimitedUseAppCheckTokens: useLimitedUseAppCheckTokens,
      httpClient: httpClient ?? server,
      logger: logger ?? log.call,
      serverOrigin: serverOrigin ?? testOrigin,
    ),
  );

  /// An Agent Platform instance in [location]. The other arguments are those of [googleAI].
  FirebaseAI agentPlatform({
    String location = 'global',
    bool useLimitedUseAppCheckTokens = false,
    http.Client? httpClient,
    AILogger? logger,
    Uri? serverOrigin,
  }) => _keep(
    FirebaseAI.agentPlatform(
      app: app,
      location: location,
      useLimitedUseAppCheckTokens: useLimitedUseAppCheckTokens,
      httpClient: httpClient ?? server,
      logger: logger ?? log.call,
      serverOrigin: serverOrigin ?? testOrigin,
    ),
  );

  /// Installs [auth] on [app] without its warm-up call (see [installAuth]).
  void installAuth(FakeAuthProvider auth) => _installAuth(app, auth);

  /// Sets [provider] as the app's App Check provider (null removes it).
  set appCheck(AppCheckTokenProvider? provider) =>
      app.appCheckProvider = provider;

  /// Closes every instance and deletes the app, without waiting (safe inside `fakeAsync`;
  /// flush microtasks afterwards there). Idempotent.
  void dispose() {
    for (final FirebaseAI ai in instances) {
      unawaited(ai.close());
    }
    if (!_disposed) {
      _disposed = true;
      unawaited(app.delete());
    }
  }

  bool _disposed = false;

  FirebaseAI _keep(FirebaseAI ai) {
    instances.add(ai);
    return ai;
  }
}

const void Function(FirebaseApp, FakeAuthProvider) _installAuth = installAuth;

/// Records the lines given to an `AILogger`. Pass [call] as the logger.
final class LogRecorder {
  /// The lines received, in order.
  final List<LogLine> lines = <LogLine>[];

  /// The logger: records [level] and [message].
  void call(AILogLevel level, String message) =>
      lines.add(LogLine(level, message));

  /// The messages of [level], in order.
  List<String> at(AILogLevel level) => <String>[
    for (final LogLine line in lines)
      if (line.level == level) line.message,
  ];

  /// Every message joined by newlines (for "the marker appears nowhere" checks).
  String get text => lines.map((LogLine line) => line.message).join('\n');
}

/// One line given to an `AILogger`.
final class LogLine {
  /// A line of [level] with [message].
  const LogLine(this.level, this.message);

  /// The level.
  final AILogLevel level;

  /// The message.
  final String message;

  @override
  String toString() => '${level.name}: $message';
}

// ---------------------------------------------------------------------------------------------
// Response and error JSON
// ---------------------------------------------------------------------------------------------

/// A `GenerateContentResponse` body with one candidate whose content is a `model` part of [text]
/// (no candidate when [text] is null), [finishReason] when set, and `usageMetadata` when
/// [promptTokens] is set (the total is [promptTokens] + [candidateTokens]). [extra] is merged
/// into the top level last (for `promptFeedback` and the like).
Map<String, Object?> generateResponseJson({
  String? text = 'hello',
  String? finishReason,
  int? promptTokens,
  int candidateTokens = 1,
  Map<String, Object?> extra = const <String, Object?>{},
}) => <String, Object?>{
  if (text != null)
    'candidates': <Object?>[
      <String, Object?>{
        'content': <String, Object?>{
          'role': 'model',
          'parts': <Object?>[
            <String, Object?>{'text': text},
          ],
        },
        'finishReason': ?finishReason,
      },
    ],
  if (promptTokens != null)
    'usageMetadata': <String, Object?>{
      'promptTokenCount': promptTokens,
      'candidatesTokenCount': candidateTokens,
      'totalTokenCount': promptTokens + candidateTokens,
    },
  ...extra,
};

/// A Google API error envelope: `{"error": {"code": …, "message": …, "status": …, "details": …}}`;
/// null fields are left out.
Map<String, Object?> errorEnvelopeJson(
  int code, {
  String? status,
  String? message,
  List<Object?>? details,
}) => <String, Object?>{
  'error': <String, Object?>{
    'code': code,
    'message': ?message,
    'status': ?status,
    'details': ?details,
  },
};

/// A `google.rpc.RetryInfo` detail with [retryDelay] as given (for example `'7s'`, `'1.5s'`, or a
/// malformed value).
Map<String, Object?> retryInfoDetail(Object? retryDelay) => <String, Object?>{
  '@type': 'type.googleapis.com/google.rpc.RetryInfo',
  'retryDelay': retryDelay,
};

/// A `google.rpc.ErrorInfo` detail with [reason], [domain] and [metadata].
Map<String, Object?> errorInfoDetail(
  String reason, {
  String domain = 'googleapis.com',
  Map<String, String> metadata = const <String, String>{},
}) => <String, Object?>{
  '@type': 'type.googleapis.com/google.rpc.ErrorInfo',
  'reason': reason,
  'domain': domain,
  'metadata': metadata,
};

/// The `SERVICE_DISABLED` ErrorInfo for [service] (default: the AI Logic service).
Map<String, Object?> serviceDisabledDetail([
  String service = 'firebasevertexai.googleapis.com',
]) => errorInfoDetail(
  'SERVICE_DISABLED',
  metadata: <String, String>{'service': service},
);

// ---------------------------------------------------------------------------------------------
// SSE text and byte splitting
// ---------------------------------------------------------------------------------------------

/// One SSE event: `data: <jsonEncode(value)>` and [ending] (default `\n\n`; also `\r\r` or
/// `\r\n\r\n`). A [String] [value] is used as it is, not encoded again.
String sseEvent(Object? value, {String ending = '\n\n'}) =>
    'data: ${value is String ? value : jsonEncode(value)}$ending';

/// A comment line (`: <text>`) and its blank line: a keep-alive that is not an event.
String sseComment([String text = 'ping']) => ': $text\n\n';

/// An SSE answer of [events] (each a JSON document as text, or a JSON value to encode; see
/// [sseEvent]) with [sseHeaders].
///
/// [comments] come first, one comment line each. With a [gap], each event (and each comment) is
/// one chunk delivered [gap] after the previous one, on timers (fake or real time); otherwise
/// the whole text is one chunk. [status] and [bodyError] are those of [ScriptedAnswer.chunks].
ScriptedAnswer sseBody(
  List<Object?> events, {
  Duration gap = Duration.zero,
  List<String> comments = const <String>[],
  int status = 200,
  Object? bodyError,
}) {
  final List<String> pieces = <String>[
    for (final String comment in comments) sseComment(comment),
    for (final Object? event in events) sseEvent(event),
  ];
  return ScriptedAnswer.chunks(
    gap == Duration.zero
        ? <List<int>>[utf8.encode(pieces.join())]
        : <List<int>>[for (final String piece in pieces) utf8.encode(piece)],
    status: status,
    headers: sseHeaders,
    gap: gap == Duration.zero ? null : gap,
    bodyError: bodyError,
  );
}

/// [bytes] cut at each offset of [cuts] (ascending, inside the list). Use it to split a frame
/// across chunks, also inside a UTF-8 sequence or between the CR and LF of `\r\n`.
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
/// ([ScriptedAnswer.generated], [ScriptedAnswer.endless]), or nothing yet
/// ([ScriptedAnswer.live]: the test feeds [FakeExchange.body]). [bodyError] is raised on the body
/// after the scripted chunks; [failure] makes `send` fail instead of answering.
final class ScriptedAnswer {
  /// An answer with [status], [headers] and the body [chunks].
  ///
  /// Without [gap] the chunks flow as fast as the listener takes them. With [gap] the first
  /// chunk comes when the body is listened to and each next one [gap] later, on a timer (fake or
  /// real time; pausing the listener buffers rather than delays them). [holdHeaders] and
  /// [headersDelay] are those of [ScriptedAnswer.live].
  ScriptedAnswer.chunks(
    List<List<int>> chunks, {
    this.status = 200,
    this.headers = const <String, String>{},
    this.responseUrl,
    this.holdHeaders = false,
    this.headersDelay,
    this.gap,
    this.bodyError,
  }) : _source = (() => chunks),
       failure = null,
       live = false;

  /// An answer whose body chunks are pulled one at a time from [source()] while the listener
  /// is not paused. For size tests (a large stream in 1 MiB chunks); real async only.
  ScriptedAnswer.generated(
    Iterable<List<int>> Function() source, {
    this.status = 200,
    this.headers = const <String, String>{},
    this.responseUrl,
    this.bodyError,
  }) : _source = source,
       holdHeaders = false,
       headersDelay = null,
       gap = null,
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
  /// calls [FakeExchange.releaseHeaders] if [holdHeaders] is true (headers held forever when the
  /// test never releases them: a server that stalls before its headers).
  ScriptedAnswer.live({
    this.status = 200,
    this.headers = const <String, String>{},
    this.responseUrl,
    this.holdHeaders = false,
    this.headersDelay,
  }) : _source = null,
       gap = null,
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
      gap = null,
      bodyError = null,
      live = false,
      failure = error;

  /// [text] as UTF-8 in one chunk, in chunks of [chunkSize] bytes, or cut at [cuts] (see
  /// [splitAt]).
  factory ScriptedAnswer.text(
    String text, {
    int status = 200,
    Map<String, String> headers = const <String, String>{},
    int? chunkSize,
    List<int>? cuts,
    Duration? gap,
    Object? bodyError,
    Uri? responseUrl,
  }) {
    final List<int> bytes = utf8.encode(text);
    return ScriptedAnswer.chunks(
      cuts != null
          ? splitAt(bytes, cuts)
          : chunkSize != null
          ? chunksOf(bytes, chunkSize)
          : <List<int>>[bytes],
      status: status,
      headers: headers,
      gap: gap,
      bodyError: bodyError,
      responseUrl: responseUrl,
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

  /// An error envelope ([errorEnvelopeJson]) with HTTP [status]; `error.code` is [status] unless
  /// [code] is given. [headers] are added (for example `{'retry-after': '9'}`).
  factory ScriptedAnswer.envelope(
    int status, {
    int? code,
    String? errorStatus,
    String? message,
    List<Object?>? details,
    Map<String, String> headers = const <String, String>{},
  }) => ScriptedAnswer.json(
    errorEnvelopeJson(
      code ?? status,
      status: errorStatus,
      message: message,
      details: details,
    ),
    status: status,
    headers: headers,
  );

  /// An SSE answer of [text] (built with [sseEvent], [sseComment] …) with [sseHeaders].
  ///
  /// [chunkSize] splits the UTF-8 bytes evenly; [cuts] splits them at the given offsets (see
  /// [splitAt]), also inside a UTF-8 sequence. [gap] spaces the chunks in time. [bodyError] is
  /// raised after the last chunk instead of a clean end.
  factory ScriptedAnswer.sse(
    String text, {
    int status = 200,
    int? chunkSize,
    List<int>? cuts,
    Duration? gap,
    Object? bodyError,
  }) => ScriptedAnswer.text(
    text,
    status: status,
    headers: sseHeaders,
    chunkSize: chunkSize,
    cuts: cuts,
    gap: gap,
    bodyError: bodyError,
  );

  /// The HTTP status.
  final int status;

  /// The response headers.
  final Map<String, String> headers;

  /// The URL the response says it came from (`BaseResponseWithUrl.url`); the request's when null.
  /// Set it to fake a redirect the client followed.
  final Uri? responseUrl;

  /// When true, the headers wait for [FakeExchange.releaseHeaders].
  final bool holdHeaders;

  /// When set, the headers arrive after this much (fake or real) time.
  final Duration? headersDelay;

  /// When set, the time between two scripted chunks.
  final Duration? gap;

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

  /// The headers as the code under test set them. This copy is a plain map: prefer [header] for
  /// a case-insensitive lookup.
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

  /// The header names, lower case.
  Set<String> get headerNames => <String>{
    for (final String name in headers.keys) name.toLowerCase(),
  };

  /// True when the request carries an `http.Abortable` abort trigger.
  bool get isAbortable => switch (request) {
    http.Abortable(:final Future<void>? abortTrigger) => abortTrigger != null,
    _ => false,
  };
}

/// The response body of one exchange. Scripted chunks flow into it on their own; for a
/// [ScriptedAnswer.live] answer the test calls [add], [addText], [addError] and [close].
final class FakeBody {
  FakeBody._(this._url, this._source, this._gap, this._error);

  final Uri _url;
  final Iterable<List<int>> Function()? _source;
  final Duration? _gap;
  final Object? _error;
  StreamSubscription<List<int>>? _feed;
  Timer? _gapTimer;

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
          _stopFeed();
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
    final Duration? gap = _gap;
    if (gap != null) {
      _feedWithGap(source().iterator, gap, first: true);
      return;
    }
    _feed = Stream<List<int>>.fromIterable(
      source(),
    ).listen(add, onDone: _finish);
  }

  void _feedWithGap(
    Iterator<List<int>> chunks,
    Duration gap, {
    required bool first,
  }) {
    void next() {
      if (_controller.isClosed) {
        return;
      }
      if (!chunks.moveNext()) {
        _finish();
        return;
      }
      add(chunks.current);
      _feedWithGap(chunks, gap, first: false);
    }

    if (first) {
      next();
    } else {
      _gapTimer = Timer(gap, next);
    }
  }

  void _finish() {
    final Object? error = _error;
    if (error != null) {
      addError(error);
    }
    close();
  }

  void _stopFeed() {
    _gapTimer?.cancel();
    _gapTimer = null;
    unawaited(_feed?.cancel());
    _feed = null;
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
    _stopFeed();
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
    : body = FakeBody._(
        request.url,
        answer._source,
        answer.gap,
        answer.bodyError,
      );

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
/// The answer for a request is, in order: the next [enqueue]d answer, else [handler]'s (see
/// [routes]), else [answer]. With none of them `send` fails with a `StateError` naming the URL,
/// and the request is still recorded.
///
/// It honours the abort trigger of an `http.Abortable` request as the clients of `package:http`
/// do: before the headers `send` fails with `RequestAbortedException`; after them the body raises
/// it and closes. With `honourAbort: false` the abort is only recorded ([RecordedRequest.aborted],
/// [aborts]) and the answer goes on, so a test can prove the library stopped reading by itself
/// (check [FakeBody.cancelled]) or failed on time with a client that cannot abort.
///
/// Responses implement `http.BaseResponseWithUrl`; set [ScriptedAnswer.responseUrl] to fake a
/// followed redirect. [close] only counts calls ([closeCalls]), so a test sees whether the
/// library closed a client it did not own.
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
/// hold [url].
///
/// With [afterHeaders] true it answers 200 with [sseHeaders] and raises the exception from the
/// body stream instead. See [markerClient].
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

/// A [ThrowingClient] whose exception carries [marker] in its message and in its `uri`
/// (`http://127.0.0.1:1/<marker>?key=<marker>`), from `send` or, with [afterHeaders], from the
/// body stream. For the leakage tests: the marker must not reach any message, `toString` or log
/// line.
ThrowingClient markerClient(String marker, {bool afterHeaders = false}) =>
    ThrowingClient(
      Uri(
        scheme: 'http',
        host: '127.0.0.1',
        port: 1,
        pathSegments: <String>[marker],
        queryParameters: <String, String>{'key': marker},
      ),
      afterHeaders: afterHeaders,
    );

// ---------------------------------------------------------------------------------------------
// Token providers
// ---------------------------------------------------------------------------------------------

/// An Auth provider whose answer a test sets. [calls] holds the `forceRefresh` of every call.
///
/// Install it with [installAuth] (or [AiTestEnv.installAuth]), not `app.authProvider = …`, so the
/// setter's warm-up call is not counted.
base class FakeAuthProvider extends AuthTokenProvider {
  /// A provider that gives [token] at once.
  FakeAuthProvider([String token = fakeAuthToken])
    : answer = ((bool _) async => GetTokenResult(token));

  /// A provider that answers every call with [answer].
  FakeAuthProvider.answering(this.answer);

  /// A provider whose every call fails with [error] (asynchronously).
  FakeAuthProvider.throwing(Object error)
    : answer = ((bool _) => Future<GetTokenResult>.error(error));

  /// A provider that never answers: every call waits on its entry of [waiting], which a test may
  /// complete or leave pending.
  FakeAuthProvider.silent() : answer = _unset {
    holdCalls();
  }

  static Future<GetTokenResult> _unset(bool _) => throw StateError('unset');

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

/// An App Check provider that cannot mint limited-use tokens (it does not implement
/// `LimitedUseAppCheckTokenProvider`). [calls] holds the `forceRefresh` of every `getToken` call.
base class FakeAppCheckProvider extends AppCheckTokenProvider {
  /// A provider that gives [token] at once.
  FakeAppCheckProvider([String token = fakeAppCheckToken])
    : answer = ((bool _) async => AppCheckTokenResult(token));

  /// A provider that answers every `getToken` call with [answer].
  FakeAppCheckProvider.answering(this.answer);

  /// A provider whose every `getToken` call fails with [error] (asynchronously), breaking rule S3.
  FakeAppCheckProvider.throwing(Object error)
    : answer = ((bool _) => Future<AppCheckTokenResult>.error(error));

  /// A provider that reports a failed request: `AppCheckTokenResult.failure(error)`, whose token
  /// is `AppCheckTokenResult.placeholderToken`.
  FakeAppCheckProvider.placeholder([Object error = 'FAKE-APPCHECK-ERROR'])
    : answer = ((bool _) async => AppCheckTokenResult.failure(error));

  /// A provider whose refresh failed while its cached token has not expired (rule S2's
  /// exception): it returns the real [token] together with [error].
  FakeAppCheckProvider.staleWithError({
    String token = fakeAppCheckToken,
    Object error = 'FAKE-APPCHECK-ERROR',
  }) : answer = ((bool _) async => AppCheckTokenResult(token, error: error));

  /// A provider that never answers `getToken`: every call waits on its entry of [waiting].
  FakeAppCheckProvider.silent() : answer = _unset {
    holdCalls();
  }

  static Future<AppCheckTokenResult> _unset(bool _) =>
      throw StateError('unset');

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
/// [FakeAppCheckProvider] (the session token); `getLimitedUseToken` follows [limitedAnswer],
/// which gives the limited-use token by default. [limitedCalls] counts the mints.
base class FakeLimitedUseProvider extends FakeAppCheckProvider
    implements LimitedUseAppCheckTokenProvider {
  /// A provider that gives [token] as its session token and [limitedToken] for each mint.
  FakeLimitedUseProvider({
    String token = fakeAppCheckToken,
    String limitedToken = fakeLimitedUseToken,
  }) : limitedAnswer = (() async => AppCheckTokenResult(limitedToken)),
       super(token);

  /// What `getLimitedUseToken` returns; it may throw synchronously. Replace it to fail a mint:
  /// `() async => AppCheckTokenResult.failure('x')` (placeholder), `() => Future.error(e)` (throw),
  /// or call [holdLimitedCalls] (hang).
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

/// The spec's `ThrowingAuth`: every call fails with an error (default an exception whose
/// `toString` is `FAKE-AUTH-ERROR`; see [providerError]).
final class ThrowingAuth extends FakeAuthProvider {
  /// A provider whose calls fail with [error].
  ThrowingAuth([super.error = const _FakeProviderError('FAKE-AUTH-ERROR')])
    : super.throwing();
}

/// The spec's `SilentAuth`: never answers (see [FakeAuthProvider.silent]).
final class SilentAuth extends FakeAuthProvider {
  /// A provider that never answers.
  SilentAuth() : super.silent();
}

/// The spec's `LimitedUseAppCheck`: a [FakeLimitedUseProvider] with the default tokens.
final class LimitedUseAppCheck extends FakeLimitedUseProvider {
  /// A provider with session token [token] and limited-use token [limitedToken].
  LimitedUseAppCheck({super.token, super.limitedToken});
}

/// The spec's `SessionOnlyAppCheck`: a [FakeAppCheckProvider] that does not implement
/// `LimitedUseAppCheckTokenProvider`.
final class SessionOnlyAppCheck extends FakeAppCheckProvider {
  /// A provider that gives [token].
  SessionOnlyAppCheck([super.token]);
}

/// The spec's `FailingAppCheck`: `getToken` returns `AppCheckTokenResult.failure(error)` (the
/// placeholder token). Use [FakeLimitedUseProvider.limitedAnswer] for failed mints.
final class FailingAppCheck extends FakeAppCheckProvider {
  /// A provider whose every `getToken` reports [error].
  FailingAppCheck([super.error = 'FAKE-APPCHECK-ERROR']) : super.placeholder();
}

/// An error a provider throws, whose `toString` is exactly [text] (put a marker in it).
final class _FakeProviderError implements Exception {
  const _FakeProviderError(this.text);

  final String text;

  @override
  String toString() => text;
}

/// An error whose `toString` is [text], for provider errors that must carry a marker.
Exception providerError(String text) => _FakeProviderError(text);

// ---------------------------------------------------------------------------------------------
// Futures and streams on fake time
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
