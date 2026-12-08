/// Fakes shared by the App Check tests: clocks, a logger, a random source, a store and an HTTP
/// client. Every fake is deterministic and safe to create inside `fakeAsync`.
library;

import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:firebase_app_check_dart/src/clocks.dart';
import 'package:http/http.dart' as http;
import 'package:secure_flow/secure_flow.dart'
    show RecaptchaPresenter, RecaptchaRequest, SecurePresenterKind;

// ---------------------------------------------------------------------------------------------
// Clocks
// ---------------------------------------------------------------------------------------------

/// The wall clock the fakes start at when a test names none: 2026-01-01 00:00:00 UTC.
final DateTime fakeWallStart = DateTime.utc(2026);

/// A wall clock and a monotonic clock that a test moves by hand, together or apart.
///
/// Pass [wallNow] and [elapsedNow] to `FirebaseAppCheck(clock: ..., elapsed: ...)` (the rig does
/// this), or [clocks] to an internal class that takes a `Clocks`.
///
/// Two modes:
/// - **Manual** (`FakeClocks()`): the readings change only through [advance], [advanceWall],
///   [advanceElapsed], [setWall] and [setElapsed]. Timers are not run by these calls.
/// - **Following fake time** (`FakeClocks.following(async)`): both readings also move with
///   `async.elapsed`, so `async.elapse(d)` advances both clocks by `d` and fires the timers due.
///   The manual calls then add a skew on top (for example [advanceWall] to move the wall clock
///   alone, as a user changing the system time would); they still fire no timers.
///
/// ```dart
/// fakeAsync((FakeAsync async) {
///   final FakeClocks clocks = FakeClocks.following(async);
///   async.elapse(const Duration(minutes: 5)); // both move, timers fire
///   clocks.advanceWall(const Duration(days: -1)); // wall alone goes back a day
/// });
/// ```
final class FakeClocks {
  /// Manual clocks starting at [wall] (default [fakeWallStart]) and [elapsed] (default zero).
  FakeClocks({DateTime? wall, Duration elapsed = Duration.zero})
    : _wallBase = (wall ?? fakeWallStart).toUtc(),
      _elapsedBase = elapsed,
      _fakeTime = null;

  /// Clocks that move with [async]'s fake time, starting at [wall] (default [fakeWallStart]) and
  /// [elapsed] (default zero) at the moment of this call.
  FakeClocks.following(
    FakeAsync async, {
    DateTime? wall,
    Duration elapsed = Duration.zero,
  }) : _wallBase = (wall ?? fakeWallStart).toUtc(),
       _elapsedBase = elapsed,
       _fakeTime = async,
       _fakeStart = async.elapsed;

  DateTime _wallBase;
  Duration _elapsedBase;
  final FakeAsync? _fakeTime;
  Duration _fakeStart = Duration.zero;

  Duration get _followed {
    final FakeAsync? fakeTime = _fakeTime;
    return fakeTime == null ? Duration.zero : fakeTime.elapsed - _fakeStart;
  }

  /// The wall clock's reading, in UTC. A tear-off fits `FirebaseAppCheck(clock:)`.
  DateTime wallNow() => _wallBase.add(_followed);

  /// The monotonic clock's reading. A tear-off fits `FirebaseAppCheck(elapsed:)`.
  Duration elapsedNow() => _elapsedBase + _followed;

  /// A `Clocks` over these readings, for internal classes under test.
  Clocks get clocks => Clocks(wall: wallNow, elapsed: elapsedNow);

  /// Moves both clocks forward by [by]. Fires no timers.
  void advance(Duration by) {
    _wallBase = _wallBase.add(by);
    _elapsedBase += by;
  }

  /// Moves the wall clock alone by [by], which may be negative (the system time was changed).
  void advanceWall(Duration by) => _wallBase = _wallBase.add(by);

  /// Moves the monotonic clock alone by [by]. Throws an [ArgumentError] when [by] is negative:
  /// a monotonic clock never goes back.
  void advanceElapsed(Duration by) {
    if (by.isNegative) {
      throw ArgumentError.value(by, 'by', 'a monotonic clock never goes back');
    }
    _elapsedBase += by;
  }

  /// Sets the wall clock's reading to [wall] now (it keeps following fake time afterwards).
  void setWall(DateTime wall) => _wallBase = wall.toUtc().subtract(_followed);

  /// Sets the monotonic reading to [elapsed] now. Throws an [ArgumentError] when that is earlier
  /// than the current reading.
  void setElapsed(Duration elapsed) => advanceElapsed(elapsed - elapsedNow());
}

// ---------------------------------------------------------------------------------------------
// Logger and random
// ---------------------------------------------------------------------------------------------

/// One line given to a [RecordingLogger].
typedef LogLine = ({AppCheckLogLevel level, String message});

/// An `AppCheckLogger` that records every line.
///
/// Pass [log] (or the object itself, which is callable) as `FirebaseAppCheck(logger:)`. Set
/// [throwing] to make every call record the line and then throw that object (an `Exception` or
/// an `Error`), to check that a failing logger changes nothing.
final class RecordingLogger {
  /// An empty recorder.
  RecordingLogger();

  /// Every line, in order.
  final List<LogLine> lines = <LogLine>[];

  /// When not null, each call records its line, then throws this.
  Object? throwing;

  /// Records a line; the signature of `AppCheckLogger`.
  void call(AppCheckLogLevel level, String message) {
    lines.add((level: level, message: message));
    final Object? error = throwing;
    if (error != null) {
      Error.throwWithStackTrace(error, StackTrace.current);
    }
  }

  /// This recorder as an `AppCheckLogger`.
  AppCheckLogger get log => call;

  /// The messages of every line, in order.
  List<String> get messages => <String>[
    for (final LogLine line in lines) line.message,
  ];

  /// The messages logged at [level], in order.
  List<String> at(AppCheckLogLevel level) => <String>[
    for (final LogLine line in lines)
      if (line.level == level) line.message,
  ];

  /// Every message joined with new lines: one string to search for a secret that must not appear.
  String get text => messages.join('\n');

  /// Forgets every line.
  void clear() => lines.clear();
}

/// A random source that always returns [value], for `FirebaseAppCheck(random:)`.
///
/// `0.5` is the middle of every jitter range. Throws an [ArgumentError] unless `0 <= value < 1`.
double Function() fixedRandom(double value) {
  if (value < 0 || value >= 1) {
    throw ArgumentError.value(value, 'value', 'must be in [0, 1)');
  }
  return () => value;
}

// ---------------------------------------------------------------------------------------------
// Store
// ---------------------------------------------------------------------------------------------

/// The operations of a [ScriptedStore].
enum StoreOp {
  /// `read`.
  read,

  /// `write` (with a null value: a removal).
  write,

  /// `update`.
  update,

  /// `close`.
  close,
}

/// One call a [ScriptedStore] received. `value` is the value written by a `write` (null for a
/// removal), and null for the other operations.
typedef StoreCall = ({StoreOp op, String? key, String? value});

/// A `KeyValueStore` in memory whose calls a test can delay, hold, fail and observe.
///
/// Each call runs in this order: it is recorded in [calls]; it waits for a pending [hold] of its
/// operation; it waits for its [delays] entry (a timer, so `fakeAsync` drives it); it fails with
/// the next [failNext] error of its operation, else with its [failures] entry; else it acts on
/// [values]. A failure is thrown as given, so an `Exception` and an `Error` can both be tested.
///
/// [emitChange] adds a key to [changes], as another tab writing the key would. A call after
/// [close] fails with a [StateError], as the real stores do.
final class ScriptedStore implements KeyValueStore {
  /// A store holding [initial] (copied).
  ScriptedStore([Map<String, String> initial = const <String, String>{}])
    : values = Map<String, String>.of(initial);

  /// The stored values; a test may read or change them directly (that is not a call).
  final Map<String, String> values;

  /// Every call received, in order, including those that failed.
  final List<StoreCall> calls = <StoreCall>[];

  /// A persistent failure per operation: every call of that operation throws it until removed.
  final Map<StoreOp, Object> failures = <StoreOp, Object>{};

  /// A persistent delay per operation, run as a timer before the call acts.
  final Map<StoreOp, Duration> delays = <StoreOp, Duration>{};

  final Map<StoreOp, List<Object>> _failNext = <StoreOp, List<Object>>{};
  final Map<StoreOp, Completer<void>> _holds = <StoreOp, Completer<void>>{};
  final StreamController<String> _changes =
      StreamController<String>.broadcast();
  bool _closed = false;

  /// True once [close] was called.
  bool get isClosed => _closed;

  /// True while someone listens to [changes].
  bool get hasChangeListener => _changes.hasListener;

  /// The calls of [op], in order.
  List<StoreCall> callsOf(StoreOp op) => <StoreCall>[
    for (final StoreCall call in calls)
      if (call.op == op) call,
  ];

  /// Makes the next call of [op] throw [error]; queued calls fail in the order given.
  void failNext(StoreOp op, Object error) =>
      (_failNext[op] ??= <Object>[]).add(error);

  /// Holds every call of [op] from now until the returned completer completes. Complete it with
  /// an error to fail the held calls with that error. Calling again while a hold is pending
  /// returns the same completer.
  Completer<void> hold(StoreOp op) {
    final Completer<void>? pending = _holds[op];
    if (pending != null && !pending.isCompleted) {
      return pending;
    }
    return _holds[op] = Completer<void>();
  }

  /// Adds [key] to [changes]. Does nothing after [close].
  void emitChange(String key) {
    if (!_changes.isClosed) {
      _changes.add(key);
    }
  }

  @override
  Stream<String> get changes => _changes.stream;

  @override
  Future<String?> read(String key) async {
    await _enter(StoreOp.read, key, null);
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    await _enter(StoreOp.write, key, value);
    _put(key, value);
  }

  @override
  Future<void> remove(String key) async {
    await _enter(StoreOp.write, key, null);
    _put(key, null);
  }

  @override
  Future<String?> update(
    String key,
    String? Function(String? current) transform,
  ) async {
    await _enter(StoreOp.update, key, null);
    final String? next = transform(values[key]);
    _put(key, next);
    return next;
  }

  /// Marks the store closed and closes [changes] (without awaiting it). Recorded, and it can be
  /// held, delayed or failed like any call; it does not fail when already closed.
  @override
  Future<void> close() async {
    calls.add((op: StoreOp.close, key: null, value: null));
    await _wait(StoreOp.close);
    _closed = true;
    unawaited(_changes.close());
  }

  Future<void> _enter(StoreOp op, String key, String? value) async {
    calls.add((op: op, key: key, value: value));
    if (_closed) {
      throw StateError('ScriptedStore: $op after close');
    }
    await _wait(op);
  }

  Future<void> _wait(StoreOp op) async {
    final Completer<void>? held = _holds[op];
    if (held != null) {
      await held.future;
    }
    final Duration? delay = delays[op];
    if (delay != null) {
      await Future<void>.delayed(delay);
    }
    final List<Object>? queued = _failNext[op];
    if (queued != null && queued.isNotEmpty) {
      Error.throwWithStackTrace(queued.removeAt(0), StackTrace.current);
    }
    final Object? failure = failures[op];
    if (failure != null) {
      Error.throwWithStackTrace(failure, StackTrace.current);
    }
  }

  void _put(String key, String? value) {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

// ---------------------------------------------------------------------------------------------
// HTTP client
// ---------------------------------------------------------------------------------------------

/// A streamed response that carries the URL it came from, as the clients of `package:http`
/// give. A [url] other than the request's is how `sendCapped` sees a followed redirect.
final class ScriptedResponse extends http.StreamedResponse
    implements http.BaseResponseWithUrl {
  /// A response from [url].
  ScriptedResponse(
    super.stream,
    super.statusCode, {
    required this.url,
    super.headers,
    super.request,
  });

  @override
  final Uri url;
}

/// One answer in a [ScriptedClient]'s script.
sealed class ScriptStep {
  const ScriptStep();

  /// A response with [status], [body] (UTF-8), [headers], and [url] (the request's when null).
  factory ScriptStep.respond(
    int status, {
    String body,
    Map<String, String> headers,
    Uri? url,
  }) = RespondStep;

  /// A response whose body is [bytes] exactly, for size caps and malformed UTF-8.
  factory ScriptStep.bytes(
    int status,
    List<int> bytes, {
    Map<String, String> headers,
    Uri? url,
  }) = RespondStep.bytes;

  /// A 200 answer of the exchange endpoint: `{"token": token, "ttl": ttl}`.
  ///
  /// [token] must not look like a real token; [ttl] is the server's string form, e.g. `"3600s"`.
  factory ScriptStep.token(String token, {String ttl}) = RespondStep.token;

  /// `send` fails with [error] (for example an `http.ClientException`).
  factory ScriptStep.fail(Object error) = FailStep;

  /// `send` waits for the test to complete `PendingStep.completer`. Honours the abort
  /// trigger: an abort before the completer completes fails `send` with
  /// `http.RequestAbortedException`.
  factory ScriptStep.pending() = PendingStep;
}

/// A [ScriptStep] answering with a response at once.
final class RespondStep extends ScriptStep {
  /// See [ScriptStep.respond].
  RespondStep(
    this.status, {
    String body = '',
    this.headers = const <String, String>{},
    this.url,
  }) : bytes = utf8.encode(body);

  /// See [ScriptStep.bytes].
  RespondStep.bytes(
    this.status,
    this.bytes, {
    this.headers = const <String, String>{},
    this.url,
  });

  /// See [ScriptStep.token].
  RespondStep.token(String token, {String ttl = '3600s'})
    : status = 200,
      bytes = utf8.encode(
        jsonEncode(<String, String>{'token': token, 'ttl': ttl}),
      ),
      headers = const <String, String>{'content-type': 'application/json'},
      url = null;

  /// The status code.
  final int status;

  /// The body.
  final List<int> bytes;

  /// The response headers.
  final Map<String, String> headers;

  /// The URL the response says it came from; the request's URL when null.
  final Uri? url;
}

/// A [ScriptStep] failing `send` with [error].
final class FailStep extends ScriptStep {
  /// See [ScriptStep.fail].
  FailStep(this.error);

  /// What `send` throws.
  final Object error;
}

/// A [ScriptStep] that answers when the test says.
///
/// Complete [completer] with a response (build one with [ScriptedClient.responseFor] so it
/// carries a URL) or with an error. [aborted] turns true when the request's abort trigger fires.
final class PendingStep extends ScriptStep {
  /// See [ScriptStep.pending].
  PendingStep();

  /// What `send` returns.
  final Completer<http.StreamedResponse> completer =
      Completer<http.StreamedResponse>();

  /// The request this step answers, once sent.
  http.BaseRequest? request;

  /// True once the request's abort trigger fired.
  bool aborted = false;
}

/// An `http.BaseClient` that answers each request with the next [ScriptStep] of its script.
///
/// Unlike `MockClient` it sees the request object itself, so the abort trigger of an
/// `http.Abortable` request is visible: [abortTriggers] holds it, [aborted] says whether it
/// fired. Responses are [ScriptedResponse]s (they implement `http.BaseResponseWithUrl`).
///
/// A request with no step left fails with a [StateError] and is also counted in [unscripted],
/// so a test can assert none happened even when the code under test turned the error into a
/// network failure.
///
/// ```dart
/// final ScriptedClient client = ScriptedClient(<ScriptStep>[
///   ScriptStep.token('fake-app-check-token-1'),
///   ScriptStep.respond(403, body: '{"error":{"status":"PERMISSION_DENIED"}}'),
/// ]);
/// ```
final class ScriptedClient extends http.BaseClient {
  /// A client answering from [script] (copied; [add] appends more later).
  ScriptedClient([List<ScriptStep> script = const <ScriptStep>[]])
    : _script = List<ScriptStep>.of(script);

  final List<ScriptStep> _script;

  /// Every request received, in order.
  final List<http.BaseRequest> requests = <http.BaseRequest>[];

  /// The abort trigger of each request in [requests] (null when not `http.Abortable` or none).
  final List<Future<void>?> abortTriggers = <Future<void>?>[];

  /// Whether each request's abort trigger fired, by index in [requests].
  final List<bool> aborted = <bool>[];

  /// The requests that found no step left.
  final List<http.BaseRequest> unscripted = <http.BaseRequest>[];

  /// How many times [close] was called.
  int closeCount = 0;

  /// Steps not used yet.
  int get remaining => _script.length;

  /// Appends [step] to the script.
  void add(ScriptStep step) => _script.add(step);

  /// The body of request [index] as text (empty for a request that is not an `http.Request`).
  String bodyOf(int index) {
    final http.BaseRequest request = requests[index];
    return request is http.Request ? request.body : '';
  }

  /// The body of request [index] decoded as a JSON object.
  Map<String, Object?> jsonOf(int index) =>
      jsonDecode(bodyOf(index)) as Map<String, Object?>;

  /// A response to [request] with [status] and [body], from [url] (the request's when null): for
  /// completing a [PendingStep].
  static ScriptedResponse responseFor(
    http.BaseRequest request,
    int status, {
    String body = '',
    Map<String, String> headers = const <String, String>{},
    Uri? url,
  }) => ScriptedResponse(
    Stream<List<int>>.value(utf8.encode(body)),
    status,
    url: url ?? request.url,
    headers: headers,
    request: request,
  );

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final int index = requests.length;
    requests.add(request);
    aborted.add(false);
    final Future<void>? trigger = request is http.Abortable
        ? request.abortTrigger
        : null;
    abortTriggers.add(trigger);
    if (_script.isEmpty) {
      unscripted.add(request);
      return Future<http.StreamedResponse>.error(
        StateError('ScriptedClient: no step left for request $index'),
      );
    }
    final ScriptStep step = _script.removeAt(0);
    unawaited(trigger?.then((void _) => _onAbort(index, step)));
    switch (step) {
      case RespondStep():
        return Future<http.StreamedResponse>.value(
          ScriptedResponse(
            Stream<List<int>>.value(step.bytes),
            step.status,
            url: step.url ?? request.url,
            headers: step.headers,
            request: request,
          ),
        );
      case FailStep():
        return Future<http.StreamedResponse>.error(step.error);
      case PendingStep():
        step.request = request;
        return step.completer.future;
    }
  }

  void _onAbort(int index, ScriptStep step) {
    aborted[index] = true;
    if (step is PendingStep) {
      step.aborted = true;
      if (!step.completer.isCompleted) {
        step.completer.completeError(
          http.RequestAbortedException(requests[index].url),
        );
      }
    }
  }

  @override
  void close() => closeCount++;
}

/// A `RecaptchaPresenter` of the test: it records each request and answers with what [answer]
/// returns (or throws). Nothing of it touches a page.
///
/// By default every check answers at once with a new token, `fake-recaptcha-token-<n>`.
final class FakeRecaptchaPresenter implements RecaptchaPresenter {
  /// A presenter that answers each check with [answer], or with a new token at once.
  FakeRecaptchaPresenter([this.answer]);

  /// What a check returns; called once per check, with the request. Replaceable between checks.
  Future<String> Function(RecaptchaRequest request)? answer;

  /// The request of each check, in order.
  final List<RecaptchaRequest> requests = <RecaptchaRequest>[];

  /// The tokens the default answer gave, in order.
  final List<String> tokens = <String>[];

  @override
  SecurePresenterKind get kind => SecurePresenterKind.inPage;

  @override
  Future<String> recaptcha(RecaptchaRequest request) {
    requests.add(request);
    final Future<String> Function(RecaptchaRequest request)? answer =
        this.answer;
    if (answer != null) {
      return answer(request);
    }
    final String token = 'fake-recaptcha-token-${requests.length}';
    tokens.add(token);
    return Future<String>.value(token);
  }
}
