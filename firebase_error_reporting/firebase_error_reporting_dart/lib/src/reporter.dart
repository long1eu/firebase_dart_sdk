import 'dart:async';
import 'dart:developer' as developer;
import 'dart:math' as math;

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';

import 'format.dart';
import 'model.dart';
import 'options.dart';
import 'store.dart';
import 'transport.dart';
import 'wire.dart' show sentUrl;

/// Decides what happens to an event before it is queued: return it, a changed copy (see
/// [ErrorEvent.copyWith]), or null to drop it.
typedef BeforeSend = ErrorEvent? Function(ErrorEvent event);

/// Captures Dart errors and sends them to Google Cloud Error Reporting, in the project of a [FirebaseApp].
///
/// ```dart
/// final reporter = ErrorReporter(
///   app,
///   service: 'notes-desktop',
///   version: '1.4.0',
///   transport: ErrorReportingTransport.directWithApiKey(app.options.apiKey),
/// );
/// await reporter.runGuarded(() async {
///   // The program. Errors that escape it are reported.
/// });
/// ```
///
/// Errors are formatted when they are recorded ([MessageFormat]), kept in the [ErrorReportingStore] and sent
/// one at a time, a short while after they are recorded, on [flush] and on [close], or at once when recorded
/// as fatal. Failed sends are retried with backoff; events the server refuses are dropped. The reporter never
/// throws into its caller: problems go to `onDiagnostic` (by default `dart:developer`'s `log`).
///
/// A rate limit keeps a loop of errors from using up the project's quota: by default at most 30 events a
/// minute, and 5 a minute of the same error type at the same place. The header of the next event of a kind
/// says how many like it were dropped.
class ErrorReporter {
  /// Creates a reporter for [app].
  ///
  /// * [service] is the `serviceContext.service` the console groups and filters by: the name of the program.
  /// * [version] is the `serviceContext.version`: the release (`1.4.0`), not a build number, because Error
  ///   Reporting keeps at most 10,000 pairs of a version and an error group.
  /// * [transport] says how events travel; see [ErrorReportingTransport].
  /// * [store] keeps the queue between runs; memory by default.
  /// * [options] tunes formatting, the rate limits, the queue and the send delay; see [ErrorReporterOptions].
  /// * [beforeSend] sees each event after it is formatted, to scrub or drop it. An exception it throws drops
  ///   the event.
  /// * [httpClient] sends the reports, for example through a proxy or with custom TLS settings. A client
  ///   passed here is not closed by [close].
  /// * [onDiagnostic] receives the problems the reporter meets (by default `dart:developer`'s `log`). They never
  ///   hold a credential.
  ///
  /// Throws an [ArgumentError] for an empty [service], a limit of [options] under 1, or a direct transport on an
  /// app whose options have no valid `projectId`.
  ErrorReporter(
    FirebaseApp app, {
    required String service,
    String? version,
    required ErrorReportingTransport transport,
    ErrorReportingStore? store,
    ErrorReporterOptions options = const ErrorReporterOptions(),
    BeforeSend? beforeSend,
    http.Client? httpClient,
    void Function(ReporterDiagnostic diagnostic)? onDiagnostic,
  }) : this.test(
         app,
         service: service,
         version: version,
         transport: transport,
         store: store,
         options: options,
         beforeSend: beforeSend,
         httpClient: httpClient,
         onDiagnostic: onDiagnostic,
       );

  /// Creates a reporter with the seams tests need: [clock] for the time of events, rate limits and backoff,
  /// and [random] for the backoff jitter. The other parameters are those of [ErrorReporter.new].
  @visibleForTesting
  ErrorReporter.test(
    this.app, {
    required this.service,
    this.version,
    required this.transport,
    ErrorReportingStore? store,
    ErrorReporterOptions options = const ErrorReporterOptions(),
    BeforeSend? beforeSend,
    http.Client? httpClient,
    DateTime Function()? clock,
    math.Random? random,
    void Function(ReporterDiagnostic diagnostic)? onDiagnostic,
  }) : options = options.copyWith(
         libraryFramePrefixes: Set<String>.unmodifiable(
           options.libraryFramePrefixes,
         ),
       ),
       _store = store ?? ErrorReportingStore.memory(),
       _beforeSend = beforeSend,
       _client = httpClient ?? http.Client(),
       _ownsClient = httpClient == null,
       _clock = clock ?? DateTime.now,
       _random = random ?? math.Random(),
       _logSink = onDiagnostic ?? _defaultLog {
    if (service.trim().isEmpty) {
      throw ArgumentError.value(service, 'service', 'must not be empty');
    }
    if (options.maxQueueLength < 1 ||
        options.maxEventsPerMinute < 1 ||
        options.maxSimilarEventsPerMinute < 1) {
      throw ArgumentError(
        'The queue length and the rate limits must be at least 1.',
      );
    }
    if (transport is DirectTransport) {
      final String projectId = app.options.projectId ?? '';
      if (!_projectIdPattern.hasMatch(projectId)) {
        throw ArgumentError(
          'The direct transport needs the projectId of the app options; it is missing or malformed.',
        );
      }
    }
    _ready = _load();
    // A broadcast stream that closes with the app: nothing is held once the
    // app is deleted. On an app deleted already it is closed and emits
    // nothing: onDone, and the check below, close the reporter then.
    _appDeleted = app.onDeleteApp.listen(
      (_) => _closeUnsent(),
      onDone: _closeUnsent,
    );
    try {
      app.name;
    } on StateError {
      // Synchronously: a call right after the constructor finds it closed.
      unawaited(_closeUnsent());
    }
  }

  /// Closes this reporter when [app] is deleted.
  late final StreamSubscription<String> _appDeleted;

  static final RegExp _projectIdPattern = RegExp(r'^[a-z][a-z0-9.:\-]{3,62}$');

  /// The app whose project receives the errors.
  final FirebaseApp app;

  /// The `serviceContext.service`.
  final String service;

  /// The `serviceContext.version`, or null.
  final String? version;

  /// How events are delivered.
  final ErrorReportingTransport transport;

  /// How events are formatted, limited and queued.
  final ErrorReporterOptions options;

  /// Events older than this are dropped from the queue: Error Reporting keeps 30 days and refuses an
  /// `eventTime` beyond the retention of the logs.
  static const Duration _maxEventAge = Duration(days: 30);

  final ErrorReportingStore _store;
  final BeforeSend? _beforeSend;
  final http.Client _client;
  final bool _ownsClient;
  final DateTime Function() _clock;
  final math.Random _random;
  final void Function(ReporterDiagnostic diagnostic) _logSink;

  /// The most attempts at one event that fail with a retryable error before it is dropped: an event the
  /// server always answers with 5xx would otherwise block the queue for 30 days.
  static const int _maxAttemptsPerEvent = 10;

  /// The longest `context.user` kept, in characters.
  static const int _maxUserLength = 256;

  /// The longest text field of an [HttpRequestContext] kept, in characters. The URLs are not cut: one longer than
  /// 2,048 characters once stripped of its secrets is left out.
  static const int _maxRequestFieldLength = 2048;

  /// The longest fingerprint kept for the rate limit, in characters.
  static const int _maxKindLength = 300;

  late final Future<void> _ready;

  /// The zone the reporter was created in. Its timers and sends run there, not in the zone of the code that
  /// recorded an error, so a guarded zone of [runGuarded] never sees the reporter's own work.
  final Zone _zone = Zone.current;
  final List<_Queued> _queue = <_Queued>[];
  String? _user;
  bool? _enabledSetting;
  bool _closed = false;
  Timer? _timer;
  Future<void>? _pumping;
  int _attempt = 0;
  bool _loaded = false;

  /// Set when the saved state could not be read, also at a second try: it may hold an opt-out, so nothing
  /// is recorded, sent or saved over it until [setCollectionEnabled] is called.
  bool _unread = false;

  /// Whether [setUser] was called while the state was unread: that user then wins over the saved one.
  bool _userSetUnread = false;

  /// The last [setCollectionEnabled] given while the state was unread, kept at the call, before any wait:
  /// the calls share one read ([_rereading]), and the last of them wins whatever the store answers first.
  bool? _choiceUnread;

  /// The read a [setCollectionEnabled] started for an unread state; null when none runs.
  Future<void>? _rereading;

  /// No send before this time (the backoff after a failure), except by [flush].
  DateTime? _notBefore;

  /// The event the last failed attempts were for, and how many there were.
  _Queued? _failing;
  int _failingAttempts = 0;

  Future<void> _saveChain = Future<void>.value();
  bool _saveWanted = false;

  final List<DateTime> _recent = <DateTime>[];
  final Map<String, List<DateTime>> _recentByKind = <String, List<DateTime>>{};
  final Map<String, int> _droppedByKind = <String, int>{};

  /// Whether events are recorded and sent: the last [setCollectionEnabled], or
  /// [ErrorReporterOptions.collectionEnabledByDefault]. Read it after [ready]: before the store is read, it is the
  /// default.
  ///
  /// False while the saved state could not be read ([ReporterDiagnosticKind.stateNotRead]), whatever the
  /// default: the state may hold an opt-out. [setCollectionEnabled] ends that.
  bool get isCollectionEnabled =>
      !_unread && (_enabledSetting ?? options.collectionEnabledByDefault);

  /// The number of events waiting to be sent.
  int get pendingCount => _queue.length;

  /// Completes when the saved state is loaded.
  Future<void> get ready => _ready;

  Future<void> _load() async {
    ErrorReportingState state;
    try {
      state = await _store.load();
    } on Object {
      // Once more: a file another program holds for a moment does not cost the run.
      try {
        state = await _store.load();
      } on Object catch (error) {
        // It may hold an opt-out (decided 2026-12-25): off, and nothing is saved over it.
        _unread = true;
        _loaded = true;
        _log(
          ReporterDiagnosticKind.stateNotRead,
          'The saved state could not be read (${error.runtimeType}), so it may hold an opt-out. Nothing is '
          'recorded, sent or saved until setCollectionEnabled is called.',
        );
        return;
      }
    }
    _user = state.user;
    _enabledSetting = state.collectionEnabled;
    _restoreQueue(state);
    _loaded = true;
    if (!isCollectionEnabled && _queue.isNotEmpty) {
      // Collection was turned off with events still saved: remove them from the store too.
      _queue.clear();
      await _save();
    }
    _trimQueue();
    if (_queue.isNotEmpty) {
      _schedule(Duration.zero);
    }
  }

  /// Queues the events of [state], each with the user it was recorded for: without that user, the relay
  /// transport could not tell whose ID token may go with it.
  void _restoreQueue(ErrorReportingState state) {
    for (int index = 0; index < state.queue.length; index++) {
      _queue.add(_Queued(state.queue[index], authUidAt(state, index)));
    }
  }

  /// Records [error], thrown with [stack], and queues it.
  ///
  /// Without a [stack] (or with an empty one) the stack of this call is used. [reason] says what the program
  /// was doing; its first line goes into the header. [fatal] means the program is about to end: the event is
  /// sent at once and the header says `[fatal]`. [httpRequest] describes the request a server was handling, and
  /// [trace] its trace, which only the structured-log transport sends.
  ///
  /// [typeName] replaces the runtime type of [error] in the header. Pass it on the web: a release build of
  /// `dart2js` shortens type names, so the runtime type changes from build to build.
  ///
  /// Completes when the event is stored (and, on the structured-log transport, written). Never throws. Each
  /// recorded event saves the queue to the store: with a file store, a loop that awaits one `recordError` after
  /// another writes the file once per event (saves asked for while one runs become one), so record in bulk
  /// without awaiting each call.
  Future<void> recordError(
    Object error,
    StackTrace? stack, {
    Object? reason,
    bool fatal = false,
    HttpRequestContext? httpRequest,
    String? typeName,
    TraceContext? trace,
  }) {
    return _record(
      typeName ?? error.runtimeType.toString(),
      _describe(error),
      stack,
      reason: reason,
      fatal: fatal,
      httpRequest: httpRequest,
      traceContext: trace,
    );
  }

  /// Records an error known only as text: [description] and the text of its [stack], as an isolate's error
  /// listener receives them. [typeName] goes in front of the description.
  Future<void> recordErrorText(
    String description,
    String stack, {
    String typeName = 'Error',
    Object? reason,
    bool fatal = false,
  }) => _record(
    typeName,
    description,
    StackTrace.fromString(stack),
    reason: reason,
    fatal: fatal,
    // An isolate may report no stack: do not put the reporter's own in its place.
    substituteStack: false,
  );

  /// Runs [body] in a zone that records what escapes it, and completes with its result, or with null when it
  /// failed.
  ///
  /// Errors of work [body] started and nobody waits for are recorded too, without ending the program, as Dart
  /// does for errors in a guarded zone.
  Future<R?> runGuarded<R>(FutureOr<R> Function() body) {
    final Completer<R?> done = Completer<R?>();
    runZonedGuarded<void>(
      () {
        Future<R>.sync(body).then(
          done.complete,
          onError: (Object error, StackTrace stack) {
            recordError(error, stack);
            if (!done.isCompleted) {
              done.complete(null);
            }
          },
        );
      },
      (Object error, StackTrace stack) {
        recordError(error, stack);
      },
    );
    return done.future;
  }

  /// Sets the `context.user` of the events recorded from now on; null clears it. Saved in the store.
  ///
  /// The console shows it to everyone with access to the project. Send an opaque id, not an e-mail address.
  Future<void> setUser(String? user) async {
    await _ready;
    if (_rereading case final Future<void> rereading?) {
      // A choice is being applied: the user is set, and saved, after it.
      await rereading;
    }
    _userSetUnread = _unread;
    _user = user == null ? null : _cut(user, _maxUserLength);
    await _save();
  }

  /// Turns recording and sending on or off. Off drops the queue. Saved in the store, and it outlasts
  /// `collectionEnabledByDefault`.
  ///
  /// It is also the way back when the saved state could not be read
  /// ([ReporterDiagnosticKind.stateNotRead]): the reporter is off until this is called. The state is read
  /// once more; when that still fails, the new state is saved over the unread one, whose queue is lost.
  /// Calls made while that read runs share it, and the last of them is the one applied. A reporter closed
  /// before the read answers is not turned on and saves no queue; turning it off is still saved.
  // Published API; batch B/C.
  // ignore: avoid_positional_boolean_parameters
  Future<void> setCollectionEnabled(bool enabled) async {
    await _ready;
    if (_unread) {
      if (_closed && enabled) {
        // Nothing to turn on, and its state must not go over what a newer reporter saved.
        return;
      }
      // Here, before the wait: the calls are applied in the order they were made.
      _choiceUnread = enabled;
      await (_rereading ??= _readAgain());
      return;
    }
    await _setEnabled(enabled);
  }

  /// Reads the unread state once more for the choice of [_choiceUnread], and applies the choice that is the
  /// last when the store answers. Never throws.
  Future<void> _readAgain() async {
    try {
      ErrorReportingState? saved;
      try {
        saved = await Future<ErrorReportingState>.sync(_store.load);
      } on Object {
        // Still not: the choice is written over it.
      }
      final bool enabled = _choiceUnread ?? false;
      _choiceUnread = null;
      if (_closed && enabled) {
        // Closed meanwhile: a newer reporter may have saved an opt-out on this store. It stays unread, so
        // nothing of it is saved.
        return;
      }
      _unread = false;
      if (saved != null) {
        // Its user and its queue are kept; the switch is the one given.
        if (!_userSetUnread) {
          _user = saved.user;
        }
        if (enabled) {
          _restoreQueue(saved);
          _trimQueue();
        }
      }
      await _setEnabled(enabled);
    } finally {
      _rereading = null;
    }
  }

  Future<void> _setEnabled(bool enabled) async {
    _enabledSetting = enabled;
    if (!enabled) {
      _queue.clear();
      _timer?.cancel();
      _timer = null;
    }
    await _save();
    if (enabled && _queue.isNotEmpty) {
      _schedule(Duration.zero);
    }
  }

  /// Sends the queue now and completes when it is empty or a send failed. Never throws.
  Future<void> flush() async {
    await _ready;
    if (_rereading case final Future<void> rereading?) {
      // A setCollectionEnabled made before this call is applied first, as with a state that was read.
      await rereading;
    }
    _timer?.cancel();
    _timer = null;
    await _pump(ignoreBackoff: true);
  }

  /// Sends what it can within [timeout], saves the queue and releases the HTTP client. Events left over are
  /// sent by the next reporter on the same store. Later calls record nothing.
  ///
  /// The reporter also closes itself when [app] is deleted (`FirebaseApp.delete`), without sending: the queue is
  /// saved for the next reporter on the same store.
  Future<void> close({Duration timeout = const Duration(seconds: 10)}) async {
    if (_closed) {
      return;
    }
    try {
      await flush().timeout(timeout);
    } on TimeoutException {
      _log(
        ReporterDiagnosticKind.closeTimedOut,
        'close: the queue was not sent within $timeout; it stays in the store.',
      );
    }
    await _closeUnsent();
  }

  /// Closes without sending: the queue is saved and the HTTP client released. Also called when [app] is deleted:
  /// nothing is posted for an app that is gone, with the tokens of the providers it still holds.
  Future<void> _closeUnsent() async {
    if (_closed) {
      return;
    }
    _closed = true;
    unawaited(_appDeleted.cancel());
    _timer?.cancel();
    _timer = null;
    // Before the store was read, the state in memory is empty: saving it would erase the saved one.
    await _save();
    await _saveChain;
    if (_ownsClient) {
      _client.close();
    }
  }

  Future<void> _record(
    String typeName,
    String description,
    StackTrace? stack, {
    Object? reason,
    bool fatal = false,
    HttpRequestContext? httpRequest,
    TraceContext? traceContext,
    bool substituteStack = true,
  }) async {
    if (_closed) {
      _log(
        ReporterDiagnosticKind.recordedAfterClose,
        'recordError after close: the error is not recorded.',
      );
      return;
    }
    // Before the first wait: the user at the call, not one who signs in while the store is read.
    final String? authUid = _signedInUid();
    try {
      final bool noStack = stack == null || stack.toString().trim().isEmpty;
      final StackTrace? trace = noStack
          ? (substituteStack ? StackTrace.current : null)
          : stack;
      await _ready;
      if (_unread && (_choiceUnread ?? false)) {
        // Turned on by a call before this one; the state is being read for it.
        await _rereading;
      }
      if (!isCollectionEnabled) {
        return;
      }
      final FormattedError formatted = formatError(
        typeName: typeName,
        description: description,
        stack: trace,
        format: options.messageFormat,
        libraryFramePrefixes: options.libraryFramePrefixes,
        reason: reason == null ? null : _describe(reason),
        fatal: fatal,
      );
      final String kind = _cut(formatted.fingerprint, _maxKindLength);
      if (!_admit(kind)) {
        _droppedByKind[kind] = (_droppedByKind[kind] ?? 0) + 1;
        return;
      }
      String message = formatted.message;
      final int dropped = _droppedByKind.remove(kind) ?? 0;
      if (dropped > 0) {
        message = _noteInHeader(message, '[+$dropped similar dropped]');
      }
      ErrorEvent? event = ErrorEvent(
        eventTime: _clock().toUtc(),
        message: message,
        reportLocation: formatted.reportLocation,
        user: _user,
        httpRequest: httpRequest == null ? null : _capRequest(httpRequest),
        fatal: fatal,
        trace: traceContext,
      );
      final BeforeSend? hook = _beforeSend;
      if (hook != null) {
        try {
          event = hook(event);
        } on Object catch (error) {
          _log(
            ReporterDiagnosticKind.beforeSendThrew,
            'beforeSend threw ${error.runtimeType}; the event is dropped.',
          );
          return;
        }
        if (event == null) {
          return;
        }
      }
      _queue.add(_Queued(event, authUid));
      _trimQueue();
      await _save();
      if (transport is StructuredLogTransport) {
        // A line on standard output costs nothing to write: write it before completing, so a program that exits
        // right after `await recordError(...)` has written it. A fatal event does not wait for a backoff.
        await _pump(ignoreBackoff: fatal);
      } else {
        _schedule(fatal ? Duration.zero : options.sendDelay);
      }
    } on Object catch (error) {
      // Never report an error of the reporter: it could loop.
      _log(
        ReporterDiagnosticKind.recordFailed,
        'The error could not be recorded (${error.runtimeType}).',
      );
    }
  }

  bool _admit(String kind) {
    final DateTime now = _clock();
    final DateTime since = now.subtract(const Duration(minutes: 1));
    _recent.removeWhere((DateTime t) => !t.isAfter(since));
    for (final List<DateTime> times in _recentByKind.values) {
      times.removeWhere((DateTime t) => !t.isAfter(since));
    }
    _recentByKind.removeWhere(
      (String key, List<DateTime> times) => times.isEmpty && key != kind,
    );
    // A kind with dropped events but nothing recent will never get its note: forget it.
    _droppedByKind.removeWhere(
      (String key, int _) => key != kind && !_recentByKind.containsKey(key),
    );
    final List<DateTime> similar = _recentByKind.putIfAbsent(
      kind,
      () => <DateTime>[],
    );
    if (_recent.length >= options.maxEventsPerMinute ||
        similar.length >= options.maxSimilarEventsPerMinute) {
      return false;
    }
    _recent.add(now);
    similar.add(now);
    return true;
  }

  void _trimQueue() {
    final DateTime oldest = _clock().toUtc().subtract(_maxEventAge);
    _queue.removeWhere((_Queued q) => q.event.eventTime.isBefore(oldest));
    if (_queue.length > options.maxQueueLength) {
      final int extra = _queue.length - options.maxQueueLength;
      _queue.removeRange(0, extra);
      _log(
        ReporterDiagnosticKind.queueFull,
        'The queue is full: dropped the $extra oldest events.',
      );
    }
  }

  void _schedule(Duration delay, {bool replace = false}) {
    if (_closed || !isCollectionEnabled) {
      return;
    }
    Duration wait = delay;
    final DateTime? notBefore = _notBefore;
    if (notBefore != null) {
      final Duration backoff = notBefore.difference(_clock());
      if (backoff > wait) {
        wait = backoff;
      }
    }
    final Timer? current = _timer;
    if (!replace &&
        current != null &&
        current.isActive &&
        wait > Duration.zero) {
      // A send is already planned; an error recorded meanwhile goes with it. If it fires during a backoff,
      // the drain waits for the backoff.
      return;
    }
    current?.cancel();
    _timer = _zone.createTimer(wait, () {
      _timer = null;
      _pump();
    });
  }

  /// Sends the queue, one event at a time, until it is empty or a send fails.
  Future<void> _pump({bool ignoreBackoff = false}) {
    final Future<void>? running = _pumping;
    if (running != null) {
      return running;
    }
    final Future<void> pumping = _zone
        .run(() => _drain(ignoreBackoff))
        .whenComplete(() {
          _pumping = null;
        });
    _pumping = pumping;
    return pumping;
  }

  Future<void> _drain(bool ignoreBackoff) async {
    final DateTime? notBefore = _notBefore;
    if (!ignoreBackoff && notBefore != null && _clock().isBefore(notBefore)) {
      _schedule(Duration.zero, replace: true);
      return;
    }
    while (!_closed && isCollectionEnabled && _queue.isNotEmpty) {
      _trimQueue();
      if (_queue.isEmpty) {
        break;
      }
      final _Queued event = _queue.first;
      SendResult result;
      try {
        result = await transport.send(
          event.event,
          contextOfAttempt(
            app: app,
            client: _client,
            service: service,
            version: version,
            proceed: () => !_closed && isCollectionEnabled,
            authUid: event.authUid,
          ),
        );
      } on Object catch (error) {
        result = RetryLater('the transport threw ${error.runtimeType}');
      }
      switch (result) {
        case Cancelled():
          return;
        case Delivered():
          _succeeded();
          _remove(event);
          await _save();
        case Dropped(:final int status, :final String body):
          _succeeded();
          _remove(event);
          await _save();
          _log(
            ReporterDiagnosticKind.eventRefused,
            'Error Reporting refused an event (HTTP $status); it is dropped: ${_cap(body)}',
          );
        case RetryLater(:final String reason, :final Duration? after):
          _failingAttempts = identical(_failing, event)
              ? _failingAttempts + 1
              : 1;
          _failing = event;
          if (_failingAttempts >= _maxAttemptsPerEvent) {
            _log(
              ReporterDiagnosticKind.eventGaveUp,
              'Sending an event failed $_failingAttempts times ($reason); it is dropped.',
            );
            _failing = null;
            _failingAttempts = 0;
            _remove(event);
            await _save();
            continue;
          }
          _attempt++;
          // A Retry-After of 0 must not turn into a loop: never wait less than the backoff.
          final Duration backoff = _backoff(_attempt);
          final Duration wait = after != null && after > backoff
              ? after
              : backoff;
          _notBefore = _clock().add(wait);
          _log(
            ReporterDiagnosticKind.sendFailed,
            'Sending failed ($reason); trying again in ${wait.inSeconds} s.',
          );
          _schedule(wait, replace: true);
          return;
      }
    }
  }

  void _succeeded() {
    _attempt = 0;
    _notBefore = null;
    _failing = null;
    _failingAttempts = 0;
  }

  void _remove(_Queued event) {
    // By identity only: an equal event recorded in the same millisecond was never sent.
    final int index = _queue.indexWhere((_Queued q) => identical(q, event));
    if (index >= 0) {
      _queue.removeAt(index);
    }
  }

  Duration _backoff(int attempt) => backoffFor(attempt, _random.nextDouble());

  /// Saves the state: one save at a time, each writing the state as it is when it starts, so saves asked for
  /// while one runs become one. Nothing is saved before the store was read, nor over a state that could not
  /// be read.
  Future<void> _save() {
    if (!_loaded || _unread) {
      return Future<void>.value();
    }
    _saveWanted = true;
    return _saveChain = _saveChain.then((_) async {
      if (!_saveWanted) {
        return;
      }
      _saveWanted = false;
      try {
        await _store.save(
          labelledState(
            user: _user,
            collectionEnabled: _enabledSetting,
            queue: <ErrorEvent>[for (final _Queued q in _queue) q.event],
            authUids: <String?>[for (final _Queued q in _queue) q.authUid],
          ),
        );
      } on Object catch (error) {
        _log(
          ReporterDiagnosticKind.stateNotSaved,
          'The state could not be saved (${error.runtimeType}).',
        );
      }
    });
  }

  /// The Firebase user signed in now, for the transports that may send an ID token with the event: null for
  /// nobody, and with the direct and structured-log transports, which send none (so their stores hold no uid).
  String? _signedInUid() {
    if (transport is DirectTransport || transport is StructuredLogTransport) {
      return null;
    }
    try {
      final AuthTokenProvider provider = app.authProvider;
      // The app is its own provider when none was set: nobody can be signed in.
      final String? uid = identical(provider, app) ? null : provider.uid;
      return uid == null || uid.isEmpty ? null : uid;
    } on Object {
      return null;
    }
  }

  void _log(ReporterDiagnosticKind kind, String message) {
    try {
      _logSink(ReporterDiagnostic(kind, message));
    } on Object {
      // A diagnostic sink that throws must not break the reporter.
    }
  }

  static HttpRequestContext _capRequest(
    HttpRequestContext r,
  ) => HttpRequestContext(
    method: r.method == null ? null : _cut(r.method!, _maxRequestFieldLength),
    // Stripped and capped here, so neither beforeSend nor the store sees a secret; the serializers do it again for
    // an event a beforeSend changed or an older version stored.
    url: _sentUri(r.url),
    userAgent: r.userAgent == null
        ? null
        : _cut(r.userAgent!, _maxRequestFieldLength),
    referrer: _sentUri(r.referrer),
    responseStatusCode: r.responseStatusCode,
    remoteIp: r.remoteIp == null
        ? null
        : _cut(r.remoteIp!, _maxRequestFieldLength),
  );

  static Uri? _sentUri(Uri? uri) {
    final String? text = sentUrl(uri);
    return text == null ? null : Uri.parse(text);
  }

  /// [text] cut to [max] UTF-16 units, without splitting a surrogate pair.
  static String _cut(String text, int max) => cutText(text, max);

  static String _describe(Object value) {
    try {
      return value.toString();
    } on Object {
      return 'Instance of ${value.runtimeType} (its toString threw)';
    }
  }

  static String _noteInHeader(String message, String note) {
    final int end = message.indexOf('\n');
    return end < 0
        ? '$message $note'
        : '${message.substring(0, end)} $note${message.substring(end)}';
  }

  static String _cap(String text) {
    final String flat = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return flat.length <= 500 ? flat : '${cutText(flat, 500)}…';
  }

  static void _defaultLog(ReporterDiagnostic diagnostic) {
    developer.log(diagnostic.message, name: 'firebase_error_reporting');
  }
}

/// An event in the queue with the Firebase user who was signed in when it was recorded ([authUid], null for
/// nobody and when it is not known). The uid is kept beside the event, not in it: it is never sent, and a
/// `beforeSend` neither sees nor changes it.
final class _Queued {
  _Queued(this.event, this.authUid);

  final ErrorEvent event;
  final String? authUid;
}

/// Exposed for tests: the backoff before attempt [attempt] with a jitter of [jitter] (0 to 1).
@visibleForTesting
Duration backoffFor(int attempt, double jitter) {
  final int exponent = math.min(attempt - 1, 10);
  final int base = math.min(2000 * (1 << exponent), 5 * 60 * 1000);
  return Duration(milliseconds: (base * (0.5 + jitter / 2)).round());
}

/// The number of error kinds the rate limit of [reporter] keeps track of. For tests; not exported.
@visibleForTesting
int trackedKindsOf(ErrorReporter reporter) =>
    reporter._recentByKind.length + reporter._droppedByKind.length;
