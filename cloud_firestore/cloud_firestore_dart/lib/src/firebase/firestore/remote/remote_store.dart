// File created by
// Lung Razvan <long1eu>
// on 18/09/2018

/// @docImport 'package:cloud_firestore_dart/src/firebase/firestore/core/sync_engine.dart';
library;

import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:cloud_firestore_dart/src/database_collection/database_collection.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/aggregate_field.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/online_state.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/query.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/serial_queue.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/transaction.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/firestore_error.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/local_store.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/persistance/persistence.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/query_data.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/query_purpose.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/database_id.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document_key.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/mutation_batch.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/mutation_batch_result.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/mutation_result.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/snapshot_version.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/value/field_value.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/connectivity_change_detector.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/datastore.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/online_state_tracker.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/remote_event.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/target_change.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/watch_change.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/watch_change_aggregator.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/assert.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/grpc_status.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/retryable_operation_queue.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/timer_task.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/util.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/vector_query.dart';
import 'package:cloud_firestore_dart/src/proto/index.dart' as proto;
import 'package:firebase_app_dart/internal.dart';
import 'package:meta/meta.dart';
import 'package:rxdart/rxdart.dart';

/// [RemoteStore] handles all interaction with the backend through a simple,
/// clean interface. This class is not thread safe and should be only called
/// from the worker `AsyncQueue`.
class RemoteStore implements TargetMetadataProvider {
  /// Creates a store that reports to [_remoteStoreCallback], reads and writes local state through [_localStore] and
  /// talks to the backend through [_datastore]. [_onNetworkConnected] is the app's connectivity stream (its first, seed
  /// value is skipped and changes are debounced by [networkDebounce]); [scheduler] runs the stream timers, [queue]
  /// serialises the work and [connectivityDetector], when the platform has one, hints that the network may be back.
  RemoteStore(
    this._remoteStoreCallback,
    this._localStore,
    this._datastore,
    this._onNetworkConnected,
    TaskScheduler scheduler, {
    Duration networkDebounce = const Duration(seconds: 5),
    SerialQueue? queue,
    ConnectivityChangeDetector? connectivityDetector,
  }) : _queue = queue ?? SerialQueue(),
       _scheduler = scheduler,
       _connectivityDetector = connectivityDetector,
       _listenTargets = <int, QueryData>{},
       _writePipeline = Queue<MutationBatch>(),
       _watchStream = _datastore.watchStream,
       _writeStream = _datastore.writeStream {
    _watchStreamSub = _watchStream.listen(_watchEvents);
    _writeStreamSub = _writeStream.listen(_writeEvents);
    // we skip the seed value
    _onNetworkConnectedSub = _onNetworkConnected
        .skip(1)
        // An app that reports the connectivity itself knows better than the
        // built-in detector, which is switched off for good by its first event.
        .doOnData((_) => _disposeConnectivityDetector())
        .debounceTime(networkDebounce)
        .listen(
          (bool isConnected) =>
              onNetworkConnectivityChanged(isConnected: isConnected),
        );
    _connectivityDetector?.onChange = _onConnectivityMayHaveChanged;
  }

  /// Hints that the connectivity may be back, used to retry failed streams
  /// without waiting for their backoff. Null where the platform has none, and
  /// once the app reported the connectivity itself.
  ConnectivityChangeDetector? _connectivityDetector;

  /// Whether the watch (write) stream failed and was not seen working since.
  bool _watchStreamFailed = false;
  bool _writeStreamFailed = false;

  /// Whether the built-in connectivity detector is looking for changes, which
  /// it only does while a stream is failing.
  @visibleForTesting
  bool get isWatchingConnectivity => _connectivityDetector?.isRunning ?? false;

  void _disposeConnectivityDetector() {
    _connectivityDetector?.dispose();
    _connectivityDetector = null;
  }

  /// Runs the connectivity detector while a stream is failing and the network
  /// is wanted, and stops it otherwise.
  void _updateConnectivityDetector() {
    final ConnectivityChangeDetector? detector = _connectivityDetector;
    if (detector == null) {
      return;
    }
    if (_canUseNetwork && (_watchStreamFailed || _writeStreamFailed)) {
      detector.start();
    } else {
      detector.stop();
    }
  }

  void _onConnectivityMayHaveChanged() {
    if (_eventsDisabled) {
      return;
    }
    _queue.enqueueAndForget(() async {
      // The streams may have recovered, or the network may have been disabled,
      // while this was waiting for its turn.
      if (!_canUseNetwork || !(_watchStreamFailed || _writeStreamFailed)) {
        return;
      }
      Log.d(
        '$runtimeType',
        'Restarting streams: the network interfaces changed or the machine woke up.',
      );
      await _restartNetwork();
    });
  }

  /// The queue on which every operation and every stream event handler runs, one at a time (see [SerialQueue]).
  final SerialQueue _queue;

  final TaskScheduler _scheduler;

  /// The operations retried while the persistence fails (the JS `AsyncQueue.enqueueRetryable`).
  late final RetryableOperationQueue _retryableOperations =
      RetryableOperationQueue(_scheduler, _queue);

  /// The persistence failed and the network stays offline until a retried operation succeeds (the JS
  /// `OfflineCause.IndexedDbFailed`).
  bool _persistenceFailed = false;

  /// The streams are being torn down for a credential change (the JS `OfflineCause.CredentialChange`). Stays set when
  /// the change failed, until its retry succeeds.
  bool _credentialChangeInProgress = false;

  /// How many user changes wait behind other retryable operations and were not tried yet (see
  /// [holdNetworkForCredentialChange]). The network stays offline until the last of them was applied.
  int _credentialChangesWaiting = 0;

  final RemoteStoreCallback _remoteStoreCallback;
  final LocalStore _localStore;
  final Datastore _datastore;

  /// A mapping of watched targets that the client cares about tracking and the
  /// user has explicitly called a 'listen' for this target.
  ///
  /// These targets may or may not have been sent to or acknowledged by the
  /// server. On re-establishing the listen stream, these targets should be sent
  /// to the server. The targets removed with unlistens are removed eagerly
  /// without waiting for confirmation from the listen stream.
  ///
  /// The keys, and the target ids of the values, are remote target ids (see [_sdkToRemoteTargetId]).
  final Map<int, QueryData> _listenTargets;

  /// The remote target id that the current listen of an SDK target id (the id the [LocalStore] and the [SyncEngine]
  /// use) was sent to the backend with.
  ///
  /// Every listen gets a fresh remote target id, so that messages the backend sends for an earlier listen of the same
  /// target (a late removal, an error, documents) can't be mistaken for messages of the current listen.
  final Map<int, int> _sdkToRemoteTargetId = <int, int>{};
  final Map<int, int> _remoteToSdkTargetId = <int, int>{};

  /// The last remote target id handed out for an even (query cache) and for an odd (sync engine) SDK target id.
  int _lastQueryCacheRemoteTargetId = 1000;
  int _lastSyncEngineRemoteTargetId = 1001;

  /// Returns the remote target id that the SDK target id [sdkTargetId] is currently listened to with, or null.
  @visibleForTesting
  int? getRemoteTargetId(int sdkTargetId) => _sdkToRemoteTargetId[sdkTargetId];

  /// Maps [sdkTargetId] to a new remote target id.
  ///
  /// [sdkTargetId] is never mapped already: a mapping exists exactly while its listen target does ([stopListening]
  /// and a target error remove both), and [listen] returns early for a target that is still listened to.
  int _allocateRemoteTargetId(int sdkTargetId) {
    // Remote ids keep the parity of the SDK id: odd for the sync engine (limbo resolution), even for the query cache.
    final int remoteTargetId = sdkTargetId.isOdd
        ? _lastSyncEngineRemoteTargetId += 2
        : _lastQueryCacheRemoteTargetId += 2;
    _sdkToRemoteTargetId[sdkTargetId] = remoteTargetId;
    _remoteToSdkTargetId[remoteTargetId] = sdkTargetId;
    return remoteTargetId;
  }

  /// The timer of the tracker runs its work on [_queue], like the other events (the JS `enqueueAfterDelay`).
  late final OnlineStateTracker _onlineStateTracker = OnlineStateTracker(
    _scheduler,
    _remoteStoreCallback.handleOnlineStateChange,
    runOnQueue: _queue.enqueueAndForget,
  );
  final BehaviorSubject<bool> _onNetworkConnected;
  final WatchStream _watchStream;
  final WriteStream _writeStream;

  late final StreamSubscription<StreamEvent> _watchStreamSub;
  late final StreamSubscription<StreamEvent> _writeStreamSub;
  late final StreamSubscription<bool> _onNetworkConnectedSub;

  bool _networkEnabled = false;
  WatchChangeAggregator? _watchChangeAggregator;

  /// The maximum number of pending writes to allow.
  // TODO(long1eu): Negotiate this value with the backend.
  static const int _maxPendingWrites = 10;

  /// A list of up to [_maxPendingWrites] writes that we have fetched from the [LocalStore] via [fillWritePipeline] and
  /// have or will send to the write stream.
  ///
  /// Whenever `_writePipeline.length` > 0 the [RemoteStore] will attempt to start or restart the write stream. When the
  /// stream is established the writes in the pipeline will be sent in order.
  ///
  /// Writes remain in [_writePipeline] until they are acknowledged by the backend and thus will automatically be
  /// re-sent if the stream is interrupted / restarted before they're acknowledged.
  ///
  /// Write responses from the backend are linked to their originating request purely based on order, and so we can just
  /// poll writes from the front of the [_writePipeline] as we receive responses.
  final Queue<MutationBatch> _writePipeline;

  /// Re-enables the network. Only to be called as the counterpart to [disableNetwork].
  ///
  /// Like the other methods that [SyncEngine] and the client call, it runs on the queue already and does not queue
  /// itself (the JS `remoteStoreEnableNetwork`).
  Future<void> enableNetwork() => _enableNetwork();

  Future<void> _enableNetwork() async {
    _networkEnabled = true;
    await _startNetworkIfPossible();
  }

  Future<void> _startNetworkIfPossible() async {
    if (_canUseNetwork) {
      _writeStream.lastStreamToken = _localStore.lastStreamToken;

      if (_shouldStartWatchStream) {
        await _startWatchStream();
      } else {
        await _onlineStateTracker.updateState(OnlineState.unknown);
      }

      // This will start the write stream if necessary.
      await _fillWritePipeline();
    }
  }

  /// Whether this client is the primary client of its cache. Only the primary client uses the network (the
  /// `OfflineCause.IsSecondary` of the JS SDK); a client that is not primary keeps its listen targets and pending
  /// writes and starts the network again when it becomes primary. Independent of [enableNetwork] and
  /// [disableNetwork]: becoming primary does not enable a network that the user disabled.
  bool _isPrimary = true;

  /// Starts or stops the network when this client becomes or stops being the primary client of its cache
  /// (`remoteStoreApplyPrimaryState` of the JS SDK).
  ///
  /// PORTING NOTE: the JS SDK sets the online state of a secondary to unknown and takes the online state of the
  /// primary from the state the clients share. Clients do not share state yet, so a secondary reports
  /// [OnlineState.offline] as with a disabled network: its listeners and gets are served from the cache instead of
  /// waiting for a connection that it does not open.
  Future<void> applyPrimaryState({required bool isPrimary}) async {
    if (_isPrimary == isPrimary) {
      return;
    }
    _isPrimary = isPrimary;
    if (isPrimary) {
      await _startNetworkIfPossible();
    } else {
      await _disableNetworkInternal();
      if (_networkEnabled) {
        await _onlineStateTracker.updateState(OnlineState.offline);
      }
    }
  }

  /// Temporarily disables the network. The network can be re-enabled using
  /// [enableNetwork].
  Future<void> disableNetwork() => _disableNetwork();

  Future<void> _disableNetwork() async {
    _networkEnabled = false;
    await _disableNetworkInternal();

    // Set the OnlineState to OFFLINE so get()s return from cache, etc.
    await _onlineStateTracker.updateState(OnlineState.offline);
  }

  Future<void> _disableNetworkInternal() async {
    Log.d('RemoteStore', 'Performing write stream teardown');
    _writeHandshakeHandled = false;

    await _watchStream.stop();
    await _writeStream.stop();

    if (_writePipeline.isNotEmpty) {
      Log.d(
        'RemoteStore',
        'Stopping write stream with ${_writePipeline.length} pending writes',
      );
      _writePipeline.clear();
    }

    _cleanUpWatchStreamState();

    // Everything the torn down streams reported (including their close) is stale from now on.
    _networkEpoch++;

    _watchStreamFailed = false;
    _writeStreamFailed = false;
    _updateConnectivityDetector();
  }

  /// Starts up the remote store, creating streams, restoring state from [LocalStore], etc. This should called before
  /// using any other API endpoints in this class.
  Future<void> start() async {
    // For now, all setup is handled by enableNetwork(). We might expand on this in the future.
    await enableNetwork();
  }

  /// Shuts down the remote store, tearing down connections and otherwise cleaning up. This is not reversible and
  /// renders the Remote Store unusable.
  Future<void> shutdown() {
    // Events that are still waiting for their turn must not run against a store that is going away.
    _eventsDisabled = true;
    // Also on a queue that failed: the client can always be shut down.
    return _queue.run<void>(_shutdown, evenIfFailed: true);
  }

  Future<void> _shutdown() async {
    Log.d('RemoteStore', 'Shutting down');
    _retryableOperations.stop();
    _networkEnabled = false;
    await _disableNetworkInternal();
    await _datastore.shutdown();
    // Set the OnlineState to UNKNOWN (rather than OFFLINE) to avoid potentially triggering spurious listener events
    // with cached data, etc.
    await _onlineStateTracker.updateState(OnlineState.unknown);
    await _watchStreamSub.cancel();
    await _writeStreamSub.cancel();
    await _onNetworkConnectedSub.cancel();
    _disposeConnectivityDetector();
  }

  /// Tells the [RemoteStore] that the currently authenticated user has changed.
  ///
  /// In response the remote store tears down streams and clears up any tracked operations that should not persist
  /// across users. Restarts the streams if appropriate.
  ///
  /// [switchUser] switches the local state to the new user while the streams are down (the JS
  /// `remoteStoreHandleCredentialChange`). When it fails, the network stays offline; run the change through
  /// [enqueueRetryable] so that it is retried.
  Future<void> handleCredentialChange(Future<void> Function() switchUser) =>
      _handleCredentialChange(switchUser);

  Future<void> _handleCredentialChange(
    Future<void> Function() switchUser,
  ) async {
    // Tear down and re-create our network streams. This will ensure we get a fresh auth token for the new user and
    // re-fill the write pipeline with new mutations from the [LocalStore] (since mutations are per-user). If the network
    // has been explicitly disabled, it stays disabled.
    Log.d('RemoteStore', 'Restarting streams for new credential.');
    final bool usesNetwork = _canUseNetwork;
    _credentialChangeInProgress = true;
    await _disableNetworkInternal();
    if (usesNetwork) {
      // Don't set the network status to unknown if we are offline.
      await _onlineStateTracker.updateState(OnlineState.unknown);
    }
    try {
      await switchUser();
    } catch (error) {
      if (isRecoverablePersistenceError(error)) {
        // The network stays offline until the retry of the change succeeds.
        rethrow;
      }
      _credentialChangeInProgress = false;
      await _startNetworkIfPossible();
      rethrow;
    }
    _credentialChangeInProgress = false;
    await _startNetworkIfPossible();
  }

  /// Runs [operation] after the operations on the queue, and after the retryable operations that are still waiting for
  /// the persistence, and retries it with a backoff while it fails because the persistence is not available (the JS
  /// `enqueueRetryable`). Completes after the first attempt; code that runs on the queue must not wait for it.
  Future<void> enqueueRetryable(Future<void> Function() operation) =>
      _retryableOperations.enqueue(operation);

  /// [enqueueRetryable] for code that already runs on the queue: [operation] is tried in this call, behind the
  /// retryable operations that are still waiting (see [RetryableOperationQueue.runOnQueue]).
  Future<void> runRetryableOnQueue(Future<void> Function() operation) =>
      _retryableOperations.runOnQueue(operation);

  /// Whether a retryable operation waits for the persistence.
  bool get hasPendingRetryableOperations =>
      _retryableOperations.hasPendingOperations;

  /// Takes the network offline for a user change that can not be tried yet, because other retryable operations wait
  /// ahead of it: until the change is applied, the local store holds the mutation queue of the earlier user, while
  /// the credentials provider already hands out the token of the new one. A stream that opened meanwhile would send
  /// the earlier user's writes with that token. (A change that was tried and failed keeps the network offline
  /// itself, see [handleCredentialChange].) The caller runs on the queue and calls
  /// [releaseNetworkAfterCredentialChange] once the change was applied.
  ///
  /// PORTING NOTE: the JS SDK adds its `OfflineCause.CredentialChange` only when the change is tried.
  Future<void> holdNetworkForCredentialChange() async {
    final bool usesNetwork = _canUseNetwork;
    _credentialChangesWaiting++;
    await _disableNetworkInternal();
    if (usesNetwork) {
      // Don't set the network status to unknown if we are offline.
      await _onlineStateTracker.updateState(OnlineState.unknown);
    }
  }

  /// The user change that called [holdNetworkForCredentialChange] was applied: the network comes back, unless
  /// another change still waits.
  Future<void> releaseNetworkAfterCredentialChange() async {
    _credentialChangesWaiting--;
    await _startNetworkIfPossible();
  }

  /// Tries the retryable operations that are still waiting now, in order, for code that already runs on the queue (see
  /// [RetryableOperationQueue.runPendingOnQueue]).
  Future<void> runPendingRetryableOnQueue() =>
      _retryableOperations.runPendingOnQueue();

  /// The recovery of the JS SDK for a persistence that fails: takes the network offline and probes the persistence
  /// with [operation] (by default a read of the last remote snapshot version) with a backoff; the network comes back
  /// once [operation] succeeds. Rethrows [error] when it is not a recoverable persistence error.
  ///
  /// Unlike JS, the backoff is only reset once the persistence stored a remote event or an acknowledgement again
  /// ([RetryableOperationQueue.confirmRecovery]): a failure that comes back before that is probed after the backoff,
  /// not right away, so a disk that stays full does not loop through reconnecting, downloading the same changes again
  /// and failing to store them.
  Future<void> _disableNetworkUntilRecovery(
    Object error,
    StackTrace stackTrace, [
    Future<void> Function()? operation,
  ]) async {
    if (!isRecoverablePersistenceError(error)) {
      Error.throwWithStackTrace(error, stackTrace);
    }
    Log.w('RemoteStore', 'The persistence failed, going offline: $error');
    _persistenceFailed = true;

    // Disable the network and raise offline snapshots.
    await _disableNetworkInternal();
    await _onlineStateTracker.updateState(OnlineState.offline);

    final Future<void> Function() probe =
        operation ?? _localStore.readLastRemoteSnapshotVersion;
    // Probe the persistence periodically and re-enable the network. The first attempt runs after the running operation,
    // unless the last recovery was not confirmed. This runs on the queue: as in JS, it does not wait for the probe.
    unawaited(
      _retryableOperations
          .enqueueRecovery(() async {
            Log.d('RemoteStore', 'Retrying the persistence');
            await probe();
            _persistenceFailed = false;
            await _startNetworkIfPossible();
          })
          .catchError(_reportError),
    );
  }

  /// Runs [operation]; when it fails because the persistence is not available, takes the network offline until a
  /// retry of [operation] succeeds. Completes after the first attempt.
  Future<void> _executeWithRecovery(Future<void> Function() operation) async {
    // The operations run this way store something: when one succeeds, the persistence works again.
    Future<void> storing() async {
      await operation();
      _retryableOperations.confirmRecovery();
    }

    try {
      await storing();
    } catch (error, stackTrace) {
      await _disableNetworkUntilRecovery(error, stackTrace, storing);
    }
  }

  Future<void> _restartNetwork() async {
    // If the network has been explicitly disabled, make sure we don't accidentally re-enable it.
    if (!_canUseNetwork) {
      return;
    }
    _networkEnabled = false;
    await _disableNetworkInternal();
    await _onlineStateTracker.updateState(OnlineState.unknown);
    // A stream that failed while the network was down is waiting for its
    // backoff: reset it so the connection is re-established immediately now
    // that the connectivity changed (upstream firebase-android-sdk #1706).
    _writeStream.inhibitBackoff();
    _watchStream.inhibitBackoff();
    await _enableNetwork();
  }

  /// Called when the network reachability changes. Restarts the streams when the network is reachable again, unless
  /// the user disabled the network.
  @visibleForTesting
  Future<void> onNetworkConnectivityChanged({required bool isConnected}) {
    if (!isConnected) {
      return Future<void>.value();
    }
    // Tear down and re-create our network streams. This will ensure the backoffs are reset.
    Log.d(
      '$runtimeType',
      'Restarting streams for network reachability change.',
    );
    return _queue.enqueueAndForget(_restartNetwork);
  }

  void _reportError(Object error, StackTrace stackTrace) {
    Zone.current.handleUncaughtError(error, stackTrace);
  }

  // Watch Stream

  bool _eventsDisabled = false;

  /// Incremented whenever the streams are torn down. Data events that were received from an older generation of the
  /// streams are dropped: their pipeline and aggregator no longer exist.
  int _networkEpoch = 0;

  /// Whether the open event of the current watch stream was handled, which sends every target listened to so far.
  /// The stream is open before that (the event waits for its turn in the queue): a listen or an unlisten in between
  /// is left to that handler, otherwise the backend gets the same target twice and fails the stream.
  bool _watchStreamOpenHandled = false;

  /// Whether the pipeline was already sent for the current write stream handshake. Writes that are added before that
  /// are sent together with the pipeline, writes added after are sent right away.
  bool _writeHandshakeHandled = false;

  /// The network epoch in which the write stream failed while the handler of that close still waits in the queue, or
  /// null. Until it runs, the write stream is not started again: the handlers queued before it (the acknowledgements
  /// the stream received before it failed) refill the pipeline, and a stream they started would get writes before its
  /// handshake (the handshake state of the closed stream is still set), and the close would then be taken for a
  /// failed handshake, retrying a rejected write instead of rejecting it. Upstream runs the close at once, before any
  /// other handler (and drops the callbacks of a closed stream, CloseGuardedRunner).
  int? _writeClosePendingEpoch;

  void _enqueueEvent(
    Future<void> Function() handler, {
    bool staleWhenNetworkRestarted = false,
  }) {
    final int epoch = _networkEpoch;
    _queue.enqueueAndForget(() async {
      if (_eventsDisabled) {
        return;
      }
      if (staleWhenNetworkRestarted && epoch != _networkEpoch) {
        return;
      }
      await handler();
    });
  }

  void _watchEvents(StreamEvent event) {
    if (event is OpenEvent) {
      _enqueueEvent(_handleWatchStreamOpen, staleWhenNetworkRestarted: true);
    } else if (event is ConnectedEvent) {
      _enqueueEvent(
        _handleWatchStreamConnected,
        staleWhenNetworkRestarted: true,
      );
    } else if (event is CloseEvent) {
      _enqueueEvent(
        () => _handleWatchStreamClose(event.error),
        staleWhenNetworkRestarted: true,
      );
    } else if (event is OnWatchChange) {
      _enqueueEvent(
        () => _handleWatchChange(event.snapshotVersion, event.watchChange),
        staleWhenNetworkRestarted: true,
      );
    }
  }

  /// Listens to the target identified by the given [QueryData].
  ///
  /// It is a no-op if the target of the given query data is already being listened to.
  Future<void> listen(QueryData queryData) async {
    final int? currentRemoteTargetId = _sdkToRemoteTargetId[queryData.targetId];
    if (currentRemoteTargetId != null &&
        _listenTargets.containsKey(currentRemoteTargetId)) {
      return;
    }

    final int remoteTargetId = _allocateRemoteTargetId(queryData.targetId);
    final QueryData remoteQueryData = QueryData(
      queryData.target,
      remoteTargetId,
      queryData.sequenceNumber,
      queryData.purpose,
      queryData.snapshotVersion,
      queryData.resumeToken,
    );
    _listenTargets[remoteTargetId] = remoteQueryData;

    if (_shouldStartWatchStream) {
      await _startWatchStream();
    } else if (_watchStreamOpenHandled && _watchStream.isOpen) {
      _sendWatchRequest(remoteQueryData);
    }
  }

  void _sendWatchRequest(QueryData queryData) {
    _watchChangeAggregator!.recordPendingTargetRequest(queryData.targetId);

    // When resuming a target, tell the backend how many documents the client currently has for it, so that it can
    // answer a mismatch with a bloom filter instead of making the client re-run the query.
    if (queryData.resumeToken.isNotEmpty ||
        queryData.snapshotVersion.compareTo(SnapshotVersion.none) > 0) {
      final int? sdkTargetId = _remoteToSdkTargetId[queryData.targetId];
      if (sdkTargetId == null) {
        // The target was listened to again under a new remote target id, so this request is obsolete.
        return;
      }
      final int expectedCount = _remoteStoreCallback
          .getRemoteKeysForTarget(sdkTargetId)
          .length;
      queryData = queryData.withExpectedCount(expectedCount);
    }

    _watchStream.watchQuery(queryData);
  }

  /// Stops listening to the target with the given target ID.
  ///
  /// If this is called with the last active targetId, the watch stream enters idle mode and will be  torn down after
  /// one minute of inactivity.
  Future<void> stopListening(int targetId) async {
    final int? remoteTargetId = _sdkToRemoteTargetId.remove(targetId);
    final QueryData? queryData = remoteTargetId == null
        ? null
        : _listenTargets.remove(remoteTargetId);
    hardAssertLazy(
      queryData != null,
      () => 'stopListening called on target no currently watched: $targetId',
    );
    _remoteToSdkTargetId.remove(remoteTargetId);

    // The watch stream might not be started if we're in a disconnected state
    if (_watchStreamOpenHandled && _watchStream.isOpen) {
      _sendUnwatchRequest(remoteTargetId!);
    }

    if (_listenTargets.isEmpty) {
      if (_watchStream.isOpen) {
        _watchStream.markIdle();
      } else if (_canUseNetwork) {
        // Revert to [OnlineState.unknown] if the watch stream is not open and we have no listeners, since without any
        // listens to send we cannot confirm if the stream is healthy and upgrade to [OnlineState.online].
        await _onlineStateTracker.updateState(OnlineState.unknown);
      }
    }
  }

  void _sendUnwatchRequest(int targetId) {
    _watchChangeAggregator!.recordPendingTargetRequest(targetId);
    _watchStream.unwatchTarget(targetId);
  }

  /// Returns true if the network is enabled, the write stream has not yet been started and there are pending writes.
  bool get _shouldStartWriteStream {
    return _canUseNetwork &&
        !_writeStream.isStarted &&
        _writeClosePendingEpoch != _networkEpoch &&
        _writePipeline.isNotEmpty;
  }

  /// Returns true if the network is enabled, the watch stream has not yet been started and there are active watch
  /// targets.
  bool get _shouldStartWatchStream =>
      _canUseNetwork && !_watchStream.isStarted && _listenTargets.isNotEmpty;

  void _cleanUpWatchStreamState() {
    // If the connection is closed then we'll never get a snapshot version for the accumulated changes and so we'll
    // never be able to complete the batch. When we start up again the server is going to resend these changes anyway,
    // so just toss the accumulated state.
    _watchChangeAggregator = null;
  }

  Future<void> _startWatchStream() async {
    hardAssert(
      _shouldStartWatchStream,
      'startWatchStream() called when shouldStartWatchStream() is false.',
    );
    _watchChangeAggregator = WatchChangeAggregator(this);
    _watchStreamOpenHandled = false;
    final int epoch = _networkEpoch;
    await _watchStream.start();
    if (epoch != _networkEpoch) {
      // The streams were torn down while this one was being started: whoever restarted them tracks the new stream.
      return;
    }
    await _onlineStateTracker.handleWatchStreamStart();
  }

  /// Port of `onWatchStreamConnected` of the JS SDK (firebase-js-sdk #8145):
  /// the client is online as soon as the watch stream has a connection, not
  /// only once the backend sent the first message. A connection whose first
  /// answer is slow (a large initial query) no longer reports the client
  /// offline after [OnlineStateTracker]'s 10 seconds.
  Future<void> _handleWatchStreamConnected() async {
    await _onlineStateTracker.updateState(OnlineState.online);
  }

  Future<void> _handleWatchStreamOpen() async {
    if (!_watchStream.isOpen) {
      // The stream failed while this report waited in the queue; its close comes next (see
      // [_handleWriteStreamHandshakeComplete]).
      return;
    }
    // A close event of the previous stream can be handled after the new stream was started and has dropped the
    // aggregator that the new stream needs; every open stream starts with a fresh one.
    _watchChangeAggregator ??= WatchChangeAggregator(this);
    _watchStreamOpenHandled = true;
    // Restore any existing watches.
    _listenTargets.values.forEach(_sendWatchRequest);
  }

  Future<void> _handleWatchChange(
    SnapshotVersion snapshotVersion,
    WatchChange watchChange,
  ) async {
    // Mark the connection as ONLINE because we got a message from the server.
    await _onlineStateTracker.updateState(OnlineState.online);
    _watchStreamFailed = false;
    _updateConnectivityDetector();

    if (_watchChangeAggregator == null) {
      // The watch stream state was cleaned up (the network was disabled or restarted) while this event was waiting.
      return;
    }

    final WatchChangeWatchTargetChange? watchTargetChange =
        watchChange is WatchChangeWatchTargetChange ? watchChange : null;

    if (watchTargetChange != null &&
        watchTargetChange.changeType == WatchTargetChangeType.removed &&
        watchTargetChange.cause != null) {
      // There was an error on a target, don't wait for a consistent snapshot to raise events
      await _processTargetError(watchTargetChange);
    } else {
      if (watchChange is WatchChangeDocumentChange) {
        _watchChangeAggregator!.handleDocumentChange(watchChange);
      } else if (watchChange is WatchChangeExistenceFilterWatchChange) {
        _watchChangeAggregator!.handleExistenceFilter(watchChange);
      } else if (watchChange is WatchChangeWatchTargetChange) {
        _watchChangeAggregator!.handleTargetChange(watchChange);
      } else {
        fail('Expected watchChange to be an instance of WatchTargetChange');
      }

      if (snapshotVersion != SnapshotVersion.none) {
        try {
          final SnapshotVersion lastRemoteSnapshotVersion = await _localStore
              .readLastRemoteSnapshotVersion();

          if (snapshotVersion.compareTo(lastRemoteSnapshotVersion) >= 0) {
            // We have received a target change with a global snapshot if the snapshot version is not equal to
            // SnapshotVersion.MIN.
            await _raiseWatchSnapshot(snapshotVersion);
            // The event was stored: a recovery from an earlier failure is confirmed.
            _retryableOperations.confirmRecovery();
          }
        } catch (error, stackTrace) {
          Log.d('RemoteStore', 'Failed to raise snapshot: $error');
          await _disableNetworkUntilRecovery(error, stackTrace);
        }
      }
    }
  }

  Future<void> _handleWatchStreamClose(GrpcError status) async {
    if (status.code == StatusCode.ok) {
      // Graceful stop (due to stop() or idle timeout). Make sure that's desirable.
      hardAssert(
        !_shouldStartWatchStream,
        'Watch stream was stopped gracefully while still needed.',
      );
    }

    _cleanUpWatchStreamState();
    _watchStreamOpenHandled = false;

    // If we still need the watch stream, retry the connection.
    if (_shouldStartWatchStream) {
      _watchStreamFailed = true;
      _updateConnectivityDetector();
      await _onlineStateTracker.handleWatchStreamFailure(status);

      await _startWatchStream();
    } else {
      // We don't need to restart the watch stream because there are no active targets. The online state is set to
      // unknown because there is no active attempt at establishing a connection.
      await _onlineStateTracker.updateState(OnlineState.unknown);
    }
  }

  /// Whether the network is enabled (it is not disabled by the user, the store was not shut down, and this client is
  /// the primary client of its cache).
  bool get canUseNetwork => _canUseNetwork;

  bool get _canUseNetwork =>
      _networkEnabled &&
      _isPrimary &&
      !_persistenceFailed &&
      !_credentialChangeInProgress &&
      _credentialChangesWaiting == 0;

  /// Takes a batch of changes from the [Datastore], repackages them as a [RemoteEvent], and passes that on to the
  /// listener, which is typically the [SyncEngine].
  Future<void> _raiseWatchSnapshot(SnapshotVersion snapshotVersion) async {
    hardAssert(
      snapshotVersion != SnapshotVersion.none,
      'Can\'t raise event for unknown SnapshotVersion',
    );
    final RemoteEvent remoteEvent = _watchChangeAggregator!.createRemoteEvent(
      snapshotVersion,
    );

    // The in-memory resume tokens are updated once the [LocalStore] has applied the event (and updated the persistent
    // view of these): when it fails, the targets are listened to again with the tokens they had, so the backend sends
    // the changes again. (JS updates them first.)

    // Re-establish listens for the targets that have been invalidated by existence filter mismatches.
    for (final MapEntry<int, QueryPurpose> entry
        in remoteEvent.targetMismatches.entries) {
      final int targetId = entry.key;
      final QueryData? queryData = _listenTargets[targetId];
      // A watched target might have been removed already.
      if (queryData != null) {
        // Clear the resume token for the query, since we're in a known mismatch state.
        _listenTargets[targetId] = queryData.copyWith(
          snapshotVersion: queryData.snapshotVersion,
          sequenceNumber: queryData.sequenceNumber,
          resumeToken: Uint8List.fromList(<int>[]),
        );

        // Cause a hard reset by unwatching and rewatching immediately, but deliberately don't send a resume token so
        // that we get a full update.
        _sendUnwatchRequest(targetId);

        // Mark the query we send as being on behalf of an existence filter mismatch, but don't actually retain that in
        // [listenTargets]. This ensures that we flag the first re-listen this way without impacting future listens of
        // this target (that might happen e.g. on reconnect).
        final QueryData requestQueryData = QueryData(
          queryData.target,
          targetId,
          queryData.sequenceNumber,
          entry.value,
        );
        _sendWatchRequest(requestQueryData);
      }
    }

    // Finally raise remote event
    await _remoteStoreCallback.handleRemoteEvent(
      _toSdkRemoteEvent(remoteEvent),
    );

    // Update in-memory resume tokens.
    for (final MapEntry<int, TargetChange> entry
        in remoteEvent.targetChanges.entries) {
      final TargetChange targetChange = entry.value;
      final int targetId = entry.key;
      if (targetChange.resumeToken.isNotEmpty &&
          !remoteEvent.targetMismatches.containsKey(targetId)) {
        final QueryData? queryData = _listenTargets[targetId];
        // A watched target might have been removed already.
        if (queryData != null) {
          _listenTargets[targetId] = queryData.copyWith(
            snapshotVersion: snapshotVersion,
            resumeToken: targetChange.resumeToken,
            sequenceNumber: queryData.sequenceNumber,
          );
        }
      }
    }
  }

  /// Converts a [RemoteEvent] keyed by remote target ids to one keyed by SDK target ids, dropping the changes of
  /// targets that are no longer tracked.
  RemoteEvent _toSdkRemoteEvent(RemoteEvent remoteEvent) {
    final Map<int, TargetChange> targetChanges = <int, TargetChange>{};
    for (final MapEntry<int, TargetChange> entry
        in remoteEvent.targetChanges.entries) {
      final int? sdkTargetId = _remoteToSdkTargetId[entry.key];
      if (sdkTargetId != null) {
        targetChanges[sdkTargetId] = entry.value;
      }
    }

    final Map<int, QueryPurpose> targetMismatches = <int, QueryPurpose>{};
    for (final MapEntry<int, QueryPurpose> entry
        in remoteEvent.targetMismatches.entries) {
      final int? sdkTargetId = _remoteToSdkTargetId[entry.key];
      if (sdkTargetId != null) {
        targetMismatches[sdkTargetId] = entry.value;
      }
    }

    final Set<int> currentTargets = <int>{
      for (final int remoteTargetId in remoteEvent.currentTargets)
        if (_remoteToSdkTargetId[remoteTargetId] case final int sdkTargetId)
          sdkTargetId,
    };

    return RemoteEvent(
      snapshotVersion: remoteEvent.snapshotVersion,
      targetChanges: targetChanges,
      targetMismatches: targetMismatches,
      currentTargets: currentTargets,
      documentUpdates: remoteEvent.documentUpdates,
      resolvedLimboDocuments: remoteEvent.resolvedLimboDocuments,
    );
  }

  Future<void> _processTargetError(
    WatchChangeWatchTargetChange targetChange,
  ) async {
    final GrpcError? cause = targetChange.cause;
    hardAssert(cause != null, 'Processing target error without a cause');
    for (final int targetId in targetChange.targetIds) {
      // Ignore targets that have been removed already (an error for an earlier listen of a target names a remote
      // target id that is no longer tracked).
      if (_listenTargets.containsKey(targetId)) {
        final QueryData queryData = _listenTargets.remove(targetId)!;
        final int? sdkTargetId = _remoteToSdkTargetId.remove(targetId);
        _watchChangeAggregator!.removeTarget(targetId);
        if (sdkTargetId != null) {
          _sdkToRemoteTargetId.remove(sdkTargetId);
          try {
            await _remoteStoreCallback.handleRejectedListen(
              sdkTargetId,
              cause!,
            );
          } catch (error, stackTrace) {
            if (!isRecoverablePersistenceError(error)) {
              rethrow;
            }
            // As JS: the target stays listened when the rejection could not be stored, so it is listened to again once
            // the persistence works, and the backend rejects it again.
            Log.d('RemoteStore', 'Failed to remove target $targetId: $error');
            _listenTargets[targetId] = queryData;
            _remoteToSdkTargetId[targetId] = sdkTargetId;
            _sdkToRemoteTargetId[sdkTargetId] = targetId;
            await _disableNetworkUntilRecovery(error, stackTrace);
            return;
          }
        }
      } else {
        _watchChangeAggregator!.removeTarget(targetId);
      }
    }
  }

  // Write Stream

  void _writeEvents(StreamEvent event) {
    if (event is OpenEvent) {
      _enqueueEvent(() async {
        _writeHandshakeHandled = false;
        if (_writeStream.isOpen) {
          _writeStream.writeHandshake();
        }
      }, staleWhenNetworkRestarted: true);
    } else if (event is CloseEvent) {
      if (event.error.code != StatusCode.ok) {
        _writeClosePendingEpoch = _networkEpoch;
      }
      _enqueueEvent(() {
        _writeClosePendingEpoch = null;
        return _handleWriteStreamClose(event.error);
      }, staleWhenNetworkRestarted: true);
    } else if (event is HandshakeCompleteEvent) {
      _enqueueEvent(
        _handleWriteStreamHandshakeComplete,
        staleWhenNetworkRestarted: true,
      );
    } else if (event is OnWriteResponse) {
      _enqueueEvent(
        () => _handleWriteStreamMutationResults(event.version, event.results),
        staleWhenNetworkRestarted: true,
      );
    }
  }

  /// Attempts to fill our write pipeline with writes from the [LocalStore].
  ///
  /// Called internally to bootstrap or refill the write pipeline by
  /// [SyncEngine] whenever there are new mutations to process.
  ///
  /// Starts the write stream if necessary.
  Future<void> fillWritePipeline() => _fillWritePipeline();

  Future<void> _fillWritePipeline() async {
    int lastBatchIdRetrieved = _writePipeline.isEmpty
        ? MutationBatch.unknown
        : _writePipeline.last.batchId;

    while (_canAddToWritePipeline()) {
      final MutationBatch? batch;
      try {
        batch = await _localStore.getNextMutationBatch(lastBatchIdRetrieved);
      } catch (error, stackTrace) {
        // Probe with the read that failed: another read (the default probe) can work while this one does not.
        final int afterBatchId = lastBatchIdRetrieved;
        await _disableNetworkUntilRecovery(
          error,
          stackTrace,
          () => _localStore.getNextMutationBatch(afterBatchId),
        );
        // The first probe of the recovery runs right away (JS only queues it): when it succeeds, starting the network
        // again already refilled the pipeline, so continue after what is in it now, not after what this loop read.
        lastBatchIdRetrieved = _writePipeline.isEmpty
            ? MutationBatch.unknown
            : _writePipeline.last.batchId;
        continue;
      }

      if (batch == null) {
        if (_writePipeline.isEmpty) {
          _writeStream.markIdle();
        }
        break;
      }
      _addToWritePipeline(batch);
      lastBatchIdRetrieved = batch.batchId;
    }

    if (_shouldStartWriteStream) {
      _startWriteStream();
    }
  }

  /// Returns true if we can add to the write pipeline (i.e. it is not full and
  /// the network is enabled).
  bool _canAddToWritePipeline() {
    return _canUseNetwork && _writePipeline.length < _maxPendingWrites;
  }

  /// Queues additional writes to be sent to the write stream, sending them immediately if the write stream is
  /// established.
  void _addToWritePipeline(MutationBatch mutationBatch) {
    hardAssert(
      _canAddToWritePipeline(),
      'addToWritePipeline called when pipeline is full',
    );

    _writePipeline.add(mutationBatch);

    if (_writeStream.isOpen && _writeHandshakeHandled) {
      _writeStream.writeMutations(mutationBatch.mutations);
    }
  }

  void _startWriteStream() {
    hardAssert(
      _shouldStartWriteStream,
      'startWriteStream() called when shouldStartWriteStream() is false.',
    );
    // A new stream: nothing is sent to it before its own handshake.
    _writeHandshakeHandled = false;
    _writeStream.start();
  }

  /// Handles a successful handshake response from the server, which is our cue
  /// to send any pending writes.
  Future<void> _handleWriteStreamHandshakeComplete() async {
    if (!_writeStream.isOpen) {
      // The stream failed after its handshake, while this report waited in the queue. Its close comes next and
      // restarts it. Upstream drops the callbacks of a stream that closed in the meantime (CloseGuardedRunner).
      return;
    }
    // Send the write pipeline now that stream is established. From now on new writes are sent right away.
    _writeHandshakeHandled = true;
    _writeStreamFailed = false;
    _updateConnectivityDetector();
    for (final MutationBatch batch in _writePipeline) {
      _writeStream.writeMutations(batch.mutations);
    }

    // Record the stream token.
    await _localStore.setLastStreamToken(_writeStream.lastStreamToken);
  }

  /// Handles a successful `StreamingWriteResponse` from the server that contains a mutation result.
  Future<void> _handleWriteStreamMutationResults(
    SnapshotVersion commitVersion,
    List<MutationResult> results,
  ) async {
    // This is a response to a write containing mutations and should be correlated to the first write in our write
    // pipeline.
    if (_writePipeline.isEmpty) {
      // The pipeline was cleared (the network was restarted) after this response was received.
      return;
    }
    final MutationBatch batch = _writePipeline.removeFirst();

    final MutationBatchResult mutationBatchResult = MutationBatchResult.create(
      batch,
      commitVersion,
      results,
      _writeStream.lastStreamToken,
    );
    // When the acknowledgement can not be stored, the network goes offline and the acknowledgement is stored by a
    // retry (as JS).
    await _executeWithRecovery(
      () => _remoteStoreCallback.handleSuccessfulWrite(mutationBatchResult),
    );

    // It's possible that with the completion of this mutation another slot has freed up.
    await fillWritePipeline();
  }

  Future<void> _handleWriteStreamClose(GrpcError status) async {
    _writeHandshakeHandled = false;
    if (status.code == StatusCode.ok) {
      // Graceful stop (due to stop() or idle timeout). Make sure that's desirable.
      hardAssert(
        !_shouldStartWriteStream,
        'Write stream was stopped gracefully while still needed.',
      );
    }

    // If the write stream closed due to an error, invoke the error callbacks if there are pending  writes.
    if (status.code != StatusCode.ok && _writePipeline.isNotEmpty) {
      // TODO(long1eu): handle UNAUTHENTICATED status, see go/firestore-client-errors
      if (_writeStream.handshakeComplete) {
        // This error affects the actual writes
        await _handleWriteError(status);
      } else {
        // If there was an error before the handshake has finished, it's possible that the server is unable to process
        // the stream token we're sending. (Perhaps it's too old?)
        await _handleWriteHandshakeError(status);
      }
    }

    // The write stream may have already been restarted by refilling the write pipeline for failed writes. In that case,
    // we don't want to start the write stream again.
    if (_shouldStartWriteStream) {
      _startWriteStream();
    }

    // A stream that is retried after an error may be failing because the network is gone.
    if (status.code != StatusCode.ok && _writeStream.isStarted) {
      _writeStreamFailed = true;
      _updateConnectivityDetector();
    }
  }

  Future<void> _handleWriteHandshakeError(GrpcError status) async {
    hardAssert(
      status.code != StatusCode.ok,
      'Handling write error with status OK.',
    );
    // Reset the token if it's a permanent error, signaling the write stream is no longer valid.
    // Note that the handshake does not count as a write: see comments on isPermanentWriteError for details.
    if (Datastore.isPermanentGrpcError(status)) {
      final String token = toDebugString(_writeStream.lastStreamToken);
      Log.d(
        'RemoteStore',
        'RemoteStore error before completed handshake; resetting stream token $token: $status',
      );
      _writeStream.lastStreamToken = WriteStream.emptyStreamToken;
      await _localStore.setLastStreamToken(WriteStream.emptyStreamToken);
    }
  }

  Future<void> _handleWriteError(GrpcError status) async {
    hardAssert(
      status.code != StatusCode.ok,
      'Handling write error with status OK.',
    );
    // Only handle permanent errors here. If it's transient, just let the retry logic kick in.
    if (Datastore.isPermanentWriteError(status)) {
      // If this was a permanent error, the request itself was the problem so it's not going to succeed if we resend it.
      final MutationBatch batch = _writePipeline.removeFirst();

      // In this case it's also unlikely that the server itself is melting down -- this was just a bad request, so
      // inhibit backoff on the next restart
      _writeStream.inhibitBackoff();

      await _executeWithRecovery(
        () => _remoteStoreCallback.handleRejectedWrite(batch.batchId, status),
      );

      // It's possible that with the completion of this mutation another slot has freed up.
      await fillWritePipeline();
    }
  }

  /// Runs an aggregation query on the server. Fails with an `unavailable`
  /// error when the network is disabled, since aggregations are never computed
  /// from the local cache.
  Future<Map<String, FieldValue>> runAggregateQuery(
    Query query,
    List<AggregateField> aggregateFields,
  ) {
    if (_canUseNetwork) {
      return _datastore.runAggregateQuery(query, aggregateFields);
    }
    return Future<Map<String, FieldValue>>.error(
      FirestoreException(
        message: 'Failed to get result from server.',
        errorCode: FirestoreErrorCode.unavailable,
      ),
    );
  }

  /// Runs a vector query over [query] on the server. Fails with an
  /// `unavailable` error when the network is disabled, since vector queries are
  /// never answered from the local cache.
  Future<List<Document>> runVectorQuery(Query query, VectorQuery vectorQuery) {
    if (_canUseNetwork) {
      return _datastore.runVectorQuery(query, vectorQuery);
    }
    return Future<List<Document>>.error(
      FirestoreException(
        message: 'Failed to get result from server.',
        errorCode: FirestoreErrorCode.unavailable,
      ),
    );
  }

  /// Executes a pipeline on the server. Fails with an `unavailable` error when
  /// the network is disabled, since pipelines are never answered from the
  /// local cache.
  Future<List<proto.ExecutePipelineResponse>> executePipeline(
    proto.ExecutePipelineRequest request,
  ) {
    if (_canUseNetwork) {
      return _datastore.executePipeline(request);
    }
    return Future<List<proto.ExecutePipelineResponse>>.error(
      FirestoreException(
        message: 'Failed to get result from server.',
        errorCode: FirestoreErrorCode.unavailable,
      ),
    );
  }

  /// Creates a transaction on the datastore. A read-only transaction reads at [readTime] when given, otherwise at the
  /// time it starts.
  Transaction createTransaction({
    bool readOnly = false,
    SnapshotVersion? readTime,
  }) => Transaction(
    _datastore.transactionClient,
    readOnly: readOnly,
    readTime: readTime,
  );

  @override
  QueryData? Function(int targetId) get getQueryDataForTarget {
    return (int targetId) => _listenTargets[targetId];
  }

  @override
  DatabaseId Function() get getDatabaseId {
    return () => _datastore.databaseInfo.databaseId;
  }

  @override
  ImmutableSortedSet<DocumentKey> Function(int targetId)
  get getRemoteKeysForTarget {
    // The [WatchChangeAggregator] asks with remote target ids; the callback knows SDK target ids.
    return (int targetId) {
      final int? sdkTargetId = _remoteToSdkTargetId[targetId];
      return sdkTargetId == null
          ? DocumentKey.emptyKeySet
          : _remoteStoreCallback.getRemoteKeysForTarget(sdkTargetId);
    };
  }
}

/// A callback interface for events from RemoteStore.
abstract class RemoteStoreCallback {
  /// Handle a remote event to the sync engine, notifying any views of the changes, and releasing any pending mutation
  /// batches that would become visible because of the snapshot version the remote event contains.
  Future<void> handleRemoteEvent(RemoteEvent remoteEvent);

  /// Reject the listen for the given [targetId]. This can be triggered by the backend for any active target.
  ///
  /// The [targetId] corresponding to a listen initiated via listen(). [error] is a description of the condition that
  /// has forced the rejection. Nearly always this will be an indication that the user is no longer authorized to see
  /// the data matching the target.
  Future<void> handleRejectedListen(int targetId, GrpcError error);

  /// Applies the result of a successful write of a mutation batch to the sync engine, emitting snapshots in any views
  /// that the mutation applies to, and removing the batch from the mutation queue.
  Future<void> handleSuccessfulWrite(MutationBatchResult successfulWrite);

  /// Rejects the batch, removing the batch from the mutation queue, recomputing the local view of any documents
  /// affected by the batch and then, emitting snapshots with the reverted value.
  Future<void> handleRejectedWrite(int batchId, GrpcError error);

  /// Called whenever the online state of the client changes. This is based on the watch stream for now.
  Future<void> handleOnlineStateChange(OnlineState onlineState);

  /// Returns the set of remote document keys for the given target ID. This list includes the documents that were
  /// assigned to the target when we received the last snapshot.
  ///
  /// Returns an empty set of document keys for unknown targets.
  ImmutableSortedSet<DocumentKey> Function(int targetId)
  get getRemoteKeysForTarget;
}
