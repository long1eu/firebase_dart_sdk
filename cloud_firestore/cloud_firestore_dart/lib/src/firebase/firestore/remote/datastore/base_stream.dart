// File created by
// Lung Razvan <long1eu>
// on 01/12/2019

part of 'datastore.dart';

/// Base of the persistent gRPC streams (watch and write). It owns the call, its request controller,
/// the idle and health timers and the backoff between restarts, and publishes [StreamEvent]s to its
/// listeners. Mirrors the Android SDK's `AbstractStream`.
abstract class BaseStream<
  Req extends GeneratedMessage,
  Res extends GeneratedMessage
>
    extends DelegatingStream<StreamEvent> {
  /// Creates a stream that publishes its events on [eventsController] and schedules its idle,
  /// backoff and health timers on [scheduler] under the given task ids.
  BaseStream(
    StreamController<StreamEvent> eventsController,
    TaskScheduler scheduler,
    TaskId idleTaskId,
    TaskId connectionTaskId,
    TaskId healthTaskId,
  ) : _backoff = ExponentialBackoff(scheduler, connectionTaskId),
      _eventsController = eventsController,
      _scheduler = scheduler,
      _idleTimerId = idleTaskId,
      _healthTimerId = healthTaskId,
      super(eventsController.stream);

  final ExponentialBackoff _backoff;
  final StreamController<StreamEvent> _eventsController;
  final TaskScheduler _scheduler;
  final TaskId _idleTimerId;
  final TaskId _healthTimerId;

  State _state = State.initial;
  TimerTask? _idleTimer;

  /// Marks the stream [State.healthy] once it has been open for
  /// [healthyTimeout].
  TimerTask? _healthCheck;

  /// The client of the calls of this stream.
  FirestoreClient get _client;

  ResponseStream<Res>? _writeResponse;
  StreamSubscription<Res>? _responseSub;
  StreamController<Req>? _requestsController;

  /// Incremented whenever a call is opened or closed. A start() that finds a
  /// different value after an await knows its call is stale.
  int _generation = 0;

  /// Completes when the close in flight (if any) has finished tearing down.
  Future<void>? _closeFuture;

  /// Whether the stream is starting, open or waiting to restart after an error, that is, whether
  /// [stop] has something to do.
  bool get isStarted =>
      _state == State.starting || isOpen || _state == State.backoff;

  /// => Whether a call is open, whether or not it has been open long enough to count as healthy.
  bool get isOpen => _state == State.open || _state == State.healthy;

  /// Opens a call and moves the stream to [State.open]. When the stream is in [State.error] it only
  /// schedules the backed-off restart instead. Does nothing if a [stop] raced the call being built.
  @mustCallSuper
  Future<void> start() async {
    // A close that is still releasing its call must finish first, otherwise it
    // would reset the state of this new call.
    while (_closeFuture != null) {
      await _closeFuture;
    }

    assert(_requestsController == null, 'Last stream is still active');
    assert(_responseSub == null, 'Last subscription is still active');
    assert(_idleTimer == null, 'Idle timer still set');

    if (_state == State.error) {
      _performBackoff();
      return;
    }

    assert(_state == State.initial, 'Already started');
    _changeState(State.starting);
    final int generation = ++_generation;
    // Not a broadcast controller: gRPC only starts listening to the requests
    // once the connection is up, anything written before must be buffered.
    final StreamController<Req> requestsController = StreamController<Req>();
    _requestsController = requestsController;
    final ResponseStream<Res> writeResponse = await _buildCall(
      requestsController.stream,
    );

    // The stream might have been stopped while the call was being built (for
    // example when the network was toggled). In that case the call is stale and
    // must not be opened, as its requests controller was already torn down.
    if (_generation != generation ||
        _state != State.starting ||
        _requestsController != requestsController) {
      // Half-closed (the stop closed the requests) and released rather than cancelled: gRPC may have started the
      // call already, and the backend ends a call without requests at once; a reset racing its trailers would fail
      // the other calls on the connection, see [CallReleaser].
      unawaited(requestsController.close());
      _callReleaser.release(
        writeResponse.listen(null, onError: (Object _) {}),
        writeResponse.cancel,
      );
      return;
    }
    _writeResponse = writeResponse;

    _connectedReported = false;
    final Future<void>? connected = writeResponse.connected;
    if (connected != null) {
      unawaited(
        connected.then((_) {
          if (_generation == generation && isOpen) {
            _reportConnected();
          }
        }),
      );
    }
    _responseSub = writeResponse.listen(
      _onData,
      onError: _onError,
      onDone: _onDone,
      cancelOnError: false,
    );
    // A call that fails before the headers arrive completes this future with
    // the error. It is reported through the response stream instead.
    unawaited(writeResponse.headers.then(_onHeaders, onError: (Object _) {}));
    _changeState(State.open);

    // Mark this stream as healthy if it's still open after 10 seconds: a
    // rejected token is only invalidated before that, see [_close].
    _healthCheck ??= _scheduler.add(_healthTimerId, healthyTimeout, () {
      _healthCheck = null;
      if (isOpen) {
        _state = State.healthy;
      }
    });
  }

  /// Closes the stream on request (client side): the requests are half-closed, backoff is reset,
  /// and a [CloseEvent] with an OK status is emitted. Does nothing if the stream is not started.
  Future<void> stop() async {
    if (isStarted) {
      return _close(State.initial, const GrpcError.ok());
    }
  }

  /// Hook run when a stream is closed without an error (on request or because it went idle), before its state changes,
  /// so subclasses can drop their per-call state or send a last request. Not run for closes caused by an error.
  void tearDown() {}

  /// Returns a stopped stream to [State.initial] and resets the backoff, so the next [start]
  /// connects at once. Only valid while the stream is not started.
  void inhibitBackoff() {
    assert(!isStarted, 'Can inhibit backoff only after in a stopped state');
    _changeState(State.initial);
    _backoff.reset();
  }

  /// Sends [request] on the open call and cancels a pending idle timer. If the stream was torn down
  /// in the meantime the request is dropped, since it is sent again when the stream restarts.
  void writeRequest(Req request) {
    if (Log.isDebugEnabled) {
      Log.d(
        '$runtimeType',
        '($hashCode) Stream sending: ${describeForLog(request)}',
      );
    }
    _cancelIdleCheck();
    final StreamController<Req>? requestsController = _requestsController;
    if (requestsController == null) {
      // The stream was torn down in the meantime. The request will be sent
      // again when the stream restarts.
      Log.d(
        '$runtimeType',
        '($hashCode) Dropping request, the stream is not active.',
      );
      return;
    }
    requestsController.add(request);
  }

  /// Marks this stream as idle. If no further actions are performed on the
  /// stream for one minute, the stream will automatically close itself and
  /// emit a [CloseEvent] with [GrpcError.ok]. The stream will then be in a
  /// ![isStarted] state, requiring the caller to start the stream again before
  /// further use.
  ///
  /// Only streams that are in state [State.open] can be marked idle, as all
  /// other states imply pending network operations.
  void markIdle() {
    // Starts the idle timer if we are in state [State.open] and are not yet
    // already running a timer (in which case the previous idle timeout still
    // applies).
    if (isOpen && _idleTimer == null) {
      _idleTimer = _scheduler.add(
        _idleTimerId,
        idleTimeout,
        _handleIdleCloseTimer,
      );
    }
  }

  /// Called when GRPC closes the stream, which should always be due to some error.
  @visibleForTesting
  Future<void> handleServerClose(GrpcError status) async {
    assert(isStarted, 'Can\'t handle server close on non-started stream!');

    // In theory the stream could close cleanly, however, in our current model we never expect this to happen because
    // if we stop a stream ourselves, this callback will never be called. To  prevent cases where we retry without a
    // backoff accidentally, we set the stream to error in  all cases.
    await _close(State.error, status);
  }

  /// Publishes [event] to the listeners of the stream. Exposed so tests can inject events.
  @visibleForTesting
  void addEvent(StreamEvent event) {
    _eventsController.add(event);
  }

  Future<ResponseStream<Res>> _buildCall(Stream<Req> requests);

  /// Lets go of the call of a stream that the client closed, see [CallReleaser].
  CallReleaser get _callReleaser;

  /// Whether the [ConnectedEvent] of the current call was emitted.
  bool _connectedReported = false;

  /// Emits the [ConnectedEvent] of the current call, once. Port of the
  /// `onConnected` callback of the JS SDK's `PersistentStream`
  /// (firebase-js-sdk #8145): the transport reports a connection
  /// ([ResponseStream.connected]) or, without that signal, the first message
  /// does, before the message itself is handled.
  void _reportConnected() {
    if (!_connectedReported) {
      _connectedReported = true;
      addEvent(const ConnectedEvent());
    }
  }

  @mustCallSuper
  void _onData(Res response) {
    if (_state != State.closing) {
      _reportConnected();
      if (Log.isDebugEnabled) {
        Log.d(
          '$runtimeType',
          '($hashCode) Stream received: ${describeForLog(response)}',
        );
      }
    }
  }

  void _onHeaders(Map<String, String> headers) {
    if (Log.isDebugEnabled) {
      final Iterable<MapEntry<String, String>> entries = headers.entries.where(
        (MapEntry<String, String> entry) =>
            Datastore.whiteListedHeaders.contains(entry.key.toLowerCase()),
      );

      final Map<String, String> values = Map<String, String>.fromEntries(
        entries,
      );
      if (values.isNotEmpty) {
        Log.d('$runtimeType', '($hashCode) Stream received headers: $values');
      }
    }
  }

  void _onError(Object error, StackTrace stackTrace) {
    if (_state != State.closing) {
      // FirestoreClient converts gRPC errors into FirestoreErrors, restore the
      // original status here so the stream can classify it.
      final Object err = error is FirestoreException
          ? GrpcError.custom(error.errorCode.value, error.message)
          : error;
      if (err is GrpcError) {
        if (err.code == StatusCode.ok) {
          Log.d('$runtimeType', '($hashCode) Stream closed.');
        } else {
          Log.d('$runtimeType', '($hashCode) Stream closed with status: $err.');
        }

        handleServerClose(err);
      } else {
        Log.d(
          '$runtimeType',
          '($hashCode) Stream closed with status: ${StatusCode.unknown} $error.',
        );
        handleServerClose(GrpcError.unknown(error.toString()));
      }
    }
  }

  /// The response stream finished without an error event. Streams are only
  /// ever stopped by this class (which cancels the subscription first, so this
  /// callback is not reached), hence a clean finish is the server hanging up.
  /// Treat it as an error-state close so the stream backs off and restarts,
  /// like the Java client (whose onClose always calls handleServerClose).
  ///
  /// PORTING NOTE: the status is reported as UNAVAILABLE rather than OK so the
  /// stream owner does not mistake it for a requested stop (its OK path
  /// asserts that the stream is no longer needed).
  void _onDone() {
    if (_state == State.closing || !isOpen) {
      return;
    }
    Log.d('$runtimeType', '($hashCode) Stream closed by the server.');
    handleServerClose(
      const GrpcError.unavailable('Stream closed by the server'),
    );
  }

  void _performBackoff() {
    assert(
      _state == State.error,
      'Should only perform backoff in an error state',
    );
    _changeState(State.backoff);
    _backoff.backoffAndRun(_restart);
  }

  Future<void> _restart() async {
    assert(
      _state == State.backoff,
      'State should still be backoff but was $_state',
    );
    // Momentarily set state to Initial as start() expects it.
    _changeState(State.initial);
    await start();
    assert(isStarted, 'Stream should have started');
  }

  Future<void> _close(State state, GrpcError grpcError) async {
    assert(isStarted, 'Only started streams should be closed.');
    assert(
      state == State.error || grpcError.code == StatusCode.ok,
      'Can\'t provide an error when not in an error state.',
    );

    if (state != State.error) {
      Log.d('$runtimeType', '($hashCode) Performing stream teardown');
      tearDown();
    }

    final bool wasHealthy = _state == State.healthy;
    _changeState(State.closing);

    // Cancel any outstanding timers (they're guaranteed not to execute).
    _cancelIdleCheck();
    _cancelHealthCheck();
    _backoff.cancel();

    final int code = grpcError.code;
    if (code == StatusCode.ok) {
      // If this is an intentional close ensure we don't delay our next
      // connection attempt.
      _backoff.reset();
    } else if (code == StatusCode.resourceExhausted) {
      Log.d(
        '$runtimeType',
        '($hashCode) Using maximum backoff delay to prevent overloading the backend.',
      );
      _backoff.resetToMax();
    } else if (code == StatusCode.unauthenticated && !wasHealthy) {
      // "unauthenticated" means the token was rejected. This should rarely
      // happen since both Auth and App Check ensure a sufficient TTL when we
      // request a token. If a user manually resets their system clock this can
      // fail, however. In this case, we should get an UNAUTHENTICATED error
      // before we received the first message and we need to invalidate the
      // token to ensure that we fetch a new token. A stream that was healthy
      // keeps its token, as upstream.
      Log.d(
        '$runtimeType',
        '($hashCode) Unauthenticated, invalidating the token.',
      );
      _client.invalidateToken();
    }

    if (grpcError.code == StatusCode.ok) {
      Log.d('$runtimeType', '($hashCode) Closing stream client-side');
    }

    // Detach the call synchronously: from here on a new call can be opened
    // (once this close completes) without this close touching its fields.
    final StreamController<Req>? requestsController = _requestsController;
    final StreamSubscription<Res>? responseSub = _responseSub;
    final ResponseStream<Res>? writeResponse = _writeResponse;
    _requestsController = null;
    _responseSub = null;
    _writeResponse = null;
    _generation++;

    final Completer<void> closing = Completer<void>();
    _closeFuture = closing.future;
    try {
      // these are null only when called from tests
      // Not awaited: the future of a buffering controller only completes once
      // gRPC consumed the requests, which never happens if it never connected.
      unawaited(requestsController?.close());
      if (state != State.error &&
          responseSub != null &&
          writeResponse != null) {
        // A close by the client: closing the requests (above) is the half-close that tells the backend to finish
        // the call, as upstream does. The call is not reset, see [CallReleaser]; what it still delivers is ignored.
        _callReleaser.release(responseSub, writeResponse.cancel);
        // The close stays asynchronous, as it is when the call is cancelled: a listener that subscribes right after
        // calling stop() still receives the [CloseEvent].
        await Future<void>.value();
      } else {
        // The call already failed or ended.
        await responseSub?.cancel();
        await writeResponse?.cancel();
      }
    } finally {
      _closeFuture = null;
      closing.complete();
    }

    // This state must be assigned before emitting [CloseEvent] to allow the
    // callback to inhibit backoff or otherwise manipulate the state in its
    // non-started state.
    _changeState(state);

    // Notify the listener that the stream closed.
    addEvent(CloseEvent(grpcError));
  }

  void _cancelIdleCheck() {
    _idleTimer?.cancel();
    _idleTimer = null;
  }

  void _cancelHealthCheck() {
    _healthCheck?.cancel();
    _healthCheck = null;
  }

  /// Called by the idle timer when the stream should close due to inactivity.
  Future<void> _handleIdleCloseTimer() async {
    if (isOpen) {
      // When timing out an idle stream there's no reason to force the stream
      // into backoff when it restarts so set the stream state to initial
      // instead of error.
      return _close(State.initial, const GrpcError.ok());
    }
  }

  void _changeState(State state) {
    _state = state;
    if (state == State.open) {
      addEvent(const OpenEvent());
    }
  }

  /// The time a stream stays open after it is marked idle (one minute, as on
  /// Android).
  static const Duration idleTimeout = Duration(minutes: 1);

  /// The time a stream stays open until it is considered healthy (10 seconds,
  /// as on Android and in the JS SDK).
  static const Duration healthyTimeout = Duration(seconds: 10);
}

/// The states of a stream. [healthy] is [open] for 10 seconds or more.
enum State {
  /// Not started, or stopped; a [BaseStream.start] opens a new call at once.
  initial,

  /// A call is being built.
  starting,

  /// The call is open and the stream is usable.
  open,

  /// The call has stayed open for [BaseStream.healthyTimeout].
  healthy,

  /// The call failed or ended; the next [BaseStream.start] backs off first.
  error,

  /// Waiting out the backoff delay before restarting.
  backoff,

  /// A close is releasing the call.
  closing,
}

/// Base of the events a stream publishes to its listeners.
abstract class StreamEvent {
  /// Base constructor of the events of a stream; the data is in the subclasses.
  const StreamEvent();
}

/// The call was opened. Emitted every time the stream enters [State.open].
class OpenEvent extends StreamEvent {
  /// Creates the event; it carries no data.
  const OpenEvent();
}

/// The stream has a connection to the backend: the WebChannel handshake
/// succeeded, or the first message arrived. Emitted at most once per call,
/// after [OpenEvent] and before the first message. Port of `onConnected` of
/// the JS SDK.
class ConnectedEvent extends StreamEvent {
  /// Creates the event; it carries no data.
  const ConnectedEvent();
}

/// The stream closed, on request or because of an error.
class CloseEvent extends StreamEvent {
  /// Creates a close event carrying [error].
  const CloseEvent(this.error);

  /// The status that closed the stream. An OK status means the close was requested by the client or
  /// the stream went idle; any other status makes the stream back off before it restarts.
  final GrpcError error;
}
