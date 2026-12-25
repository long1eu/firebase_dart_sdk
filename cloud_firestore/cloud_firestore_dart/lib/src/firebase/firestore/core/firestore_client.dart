// File created by
// Lung Razvan <long1eu>
// on 18/09/2018

import 'dart:async';
import 'dart:math';

import 'package:cloud_firestore_dart/src/firebase/firestore/model/snapshot_version.dart';
import 'package:cloud_firestore_dart/src/database_collection/database_collection.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/aggregate_field.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/auth/app_check_token_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/auth/credentials_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/auth/user.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/bundle/bundle_reader.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/bundle/bundle_serializer.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/bundle/named_query.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/database_info.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/event_manager.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/online_state.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/query.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/query_stream.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/serial_queue.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/sync_engine.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/transaction.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/transaction_runner.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/view.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/view_snapshot.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/firestore_error.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/firestore_settings.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/load_bundle_task.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/index_backfiller.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/indexeddb/indexeddb_persistence.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/indexeddb/indexeddb_schema.dart'
    show indexedDbStoragePrefix;
import 'package:cloud_firestore_dart/src/firebase/firestore/local/keyvalue/key_value_persistence.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/local_serializer.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/local_store.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/lru_garbage_collector.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/memory/memory_persistence.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/persistance/persistence.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/query_result.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/shared_client_state.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/shared_client_state_storage.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/sqlite/client_metadata_refresher.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/sqlite/sqlite_persistence.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local_cache_settings.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document_key.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/field_index.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/maybe_document.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/mutation.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/mutation_batch_result.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/no_document.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/value/field_value.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/connectivity_change_detector.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/datastore.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/remote_event.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/remote_serializer.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/remote_store.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/assert.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/database.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/exponential_backoff.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/grpc_status.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/timer_task.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/vector_query.dart';
import 'package:cloud_firestore_dart/src/proto/index.dart' as proto;
import 'package:firebase_app_dart/internal.dart';
import 'package:meta/meta.dart';
import 'package:rxdart/rxdart.dart';

/// [FirestoreClient] is a top-level class that constructs and owns all of the pieces of the client SDK architecture.
class FirestoreClient implements RemoteStoreCallback {
  FirestoreClient._(
    this.databaseInfo,
    this.credentialsProvider,
    this.appCheckProvider,
    this.supportsFieldIndexes,
  );

  /// The tag under which this class writes its log messages.
  static const String logTag = 'FirestoreClient';

  /// The backend this client talks to and the key of the cache it opens; fixed for the life of the client.
  final DatabaseInfo databaseInfo;

  /// Source of the current user and of auth tokens; changes of user are observed through
  /// [onCredentialChangeSubscription].
  final CredentialsProvider credentialsProvider;

  /// Source of App Check tokens, or null when App Check is not in use.
  final FirebaseAppCheckTokenProvider? appCheckProvider;

  /// The subscription to user changes of [credentialsProvider]. Cancelled on shutdown.
  late StreamSubscription<User> onCredentialChangeSubscription;

  /// The cache the stores read and write. Assigned during initialisation and closed on shutdown.
  late Persistence persistence;

  /// The local view of documents and mutations, on top of [persistence]; all reads and writes of users go through it.
  late LocalStore localStore;

  /// The connection to the backend (watch and write streams); online state and network enabling are handled here.
  late RemoteStore remoteStore;

  /// Coordinates [localStore], [remoteStore] and the views of the listened queries.
  late SyncEngine syncEngine;

  /// Fans the results of [syncEngine] out to the listeners of each query; one query has one backend target however many
  /// listeners it has.
  late EventManager eventManager;
  bool _isShutdown = false;

  /// Why the client stopped on its own (the persistence lost its database or its primary lease), or null: the error
  /// of every operation after that, instead of [terminatedMessage].
  FirestoreException? _terminationCause;
  Future<void>? _shutdownFuture;

  LruGarbageCollectorScheduler? _lruScheduler;

  /// Fills the field indexes in the background. Only with SQLite or IndexedDB persistence: memory persistence has no
  /// field indexes.
  IndexBackfillerScheduler? _indexBackfillScheduler;
  IndexBackfiller? _indexBackfiller;

  /// Refreshes the client metadata and the primary lease. Only with SQLite or IndexedDB persistence.
  ClientMetadataRefresher? _clientMetadataRefresher;

  /// Whether this client holds the primary lease of its cache. Always true with memory persistence. Only the primary
  /// client uses the network, collects garbage and backfills indexes; unless the clients share their state (see
  /// [start]), they share nothing else.
  @visibleForTesting
  bool get isPrimaryClient {
    final Persistence persistence = this.persistence;
    return switch (persistence) {
      final SQLitePersistence sqlite => sqlite.isPrimary,
      final IndexedDbPersistence indexedDb => indexedDb.isPrimary,
      _ => true,
    };
  }

  /// Whether this client has field indexes: only with SQLite or IndexedDB persistence. Known when the client is
  /// created, before
  /// the persistence is opened.
  final bool supportsFieldIndexes;

  /// Completes when the client is initialized: the first user is known, the persistence is open (and migrated) and
  /// the local and remote stores are started. Fails with the error of the initialization.
  late final Future<void> _initialized;

  /// The error the initialization failed with: every operation fails with it.
  Object? _initError;
  StackTrace? _initStackTrace;

  /// Whether [persistence] was started and [remoteStore] created, so that [shutdown] knows what to close after an
  /// initialization that failed half way.
  bool _persistenceStarted = false;

  /// Whether the start of [persistence] was attempted, also when it failed: [clearPersistence] then still has a cache
  /// to delete (or to report as not deleted).
  bool _persistenceStartAttempted = false;
  bool _remoteStoreCreated = false;
  bool _eventManagerCreated = false;

  /// Waits for the initialization of the client (see [start]) and throws its error if it failed.
  Future<void> get initialized => _initialized;

  /// Creates a client and starts it [initialize]s, then returns once that is done (or throws its error).
  static Future<FirestoreClient> initialize(
    DatabaseInfo databaseInfo,
    Settings settings,
    CredentialsProvider credentialsProvider,
    OpenDatabase? openDatabase,
    BehaviorSubject<bool> onNetworkConnected,
    TaskScheduler scheduler, {
    FirebaseAppCheckTokenProvider? appCheckProvider,
    ConnectivityChangeDetector? connectivityDetector,
    SharedClientStateStorage? sharedClientStateStorage,
  }) async {
    final FirestoreClient client = start(
      databaseInfo,
      settings,
      credentialsProvider,
      openDatabase,
      onNetworkConnected,
      scheduler,
      appCheckProvider: appCheckProvider,
      connectivityDetector: connectivityDetector,
      sharedClientStateStorage: sharedClientStateStorage,
    );
    await client._initialized;
    return client;
  }

  /// Creates a client and returns it at once. The initialization (waiting for the first user of [credentialsProvider],
  /// opening the persistence, starting the stores) is the first task of the client's queue, so every operation runs
  /// after it, as in the Android and JS SDKs. If [after] is given, the initialization waits for it first (and ignores
  /// its error): the shutdown of another client that has the same persistence open.
  ///
  /// When the initialization fails, every operation fails with its error.
  ///
  /// With [sharedClientStateStorage] the client shares its state with the other clients of its cache that use the
  /// same storage (the JS SDK's multi-tab mode, `MultiTabOfflineComponentProvider`), when its persistence can be
  /// opened by several clients (SQLite, IndexedDB): the primary client listens and writes for all of them and tells
  /// them the results, and a secondary client takes its online state from the primary. Each client needs its own
  /// [SharedClientStateStorage] (for example one `InMemorySharedClientStateStorage.connect()` per client), since a
  /// storage does not report a client's own changes to it. A SQLite cache is then opened with the election of the JS
  /// SDK ([PrimaryLeaseMode.multipleClients]): a client that opens the cache respects the lease of a live primary.
  /// Ignored with a memory or key-value cache. Not part of the public API.
  static FirestoreClient start(
    DatabaseInfo databaseInfo,
    Settings settings,
    CredentialsProvider credentialsProvider,
    OpenDatabase? openDatabase,
    BehaviorSubject<bool> onNetworkConnected,
    TaskScheduler scheduler, {
    FirebaseAppCheckTokenProvider? appCheckProvider,
    ConnectivityChangeDetector? connectivityDetector,
    Future<void>? after,
    SharedClientStateStorage? sharedClientStateStorage,
  }) {
    // The IndexedDB and key-value caches need no database function, and win over one.
    final bool useIndexedDb = settings.cacheSettings is IndexedDbCacheSettings;
    final bool useKeyValue = settings.cacheSettings is KeyValueCacheSettings;
    final bool usePersistence =
        // TODO(long1eu): Make sure you remove the openDatabase != null once we
        //  provide a default way to instantiate a db instance
        !useIndexedDb &&
        !useKeyValue &&
        settings.persistenceEnabled &&
        openDatabase != null;
    final FirestoreClient client = FirestoreClient._(
      databaseInfo,
      credentialsProvider,
      appCheckProvider,
      usePersistence || useIndexedDb || useKeyValue,
    );

    final Completer<User> firstUser = Completer<User>();
    bool initialized = false;

    client.onCredentialChangeSubscription = credentialsProvider.onChange.listen(
      (User user) {
        if (initialized == false) {
          initialized = true;
          hardAssert(
            !firstUser.isCompleted,
            'Already fulfilled first user task',
          );
          client._announcedUser = user;
          firstUser.complete(user);
        } else {
          client._queueCredentialChange(user);
        }
      },
    );

    // The first task of the queue: every operation is queued behind it. An initialization that fails is an expected
    // error (a cache that can not be opened): the task settles [_initialized] itself.
    final Completer<void> initialization = Completer<void>();
    client._initialized = initialization.future;
    client._queue.run<void>(() async {
      try {
        if (after != null) {
          await after.then<void>((_) {}, onError: (Object _) {});
        }
        final User user = await firstUser.future;
        await client._initialize(
          user,
          usePersistence,
          settings.cacheSizeBytes,
          openDatabase,
          useIndexedDb: useIndexedDb,
          onNetworkConnected,
          scheduler,
          connectivityDetector: connectivityDetector,
          sharedClientStateStorage: sharedClientStateStorage,
          memoryLruGcSettings: switch (settings.cacheSettings) {
            final MemoryCacheSettings memory => memory.gcSettings,
            _ => null,
          },
          persistentCacheSettings: switch (settings.cacheSettings) {
            final PersistentCacheSettings persistent => persistent,
            _ => null,
          },
          indexedDbCacheSettings: switch (settings.cacheSettings) {
            final IndexedDbCacheSettings indexedDb => indexedDb,
            _ => null,
          },
          keyValueCacheSettings: switch (settings.cacheSettings) {
            final KeyValueCacheSettings keyValue => keyValue,
            _ => null,
          },
          mergeUnsentWrites: switch (settings.cacheSettings) {
            final PersistentCacheSettings persistent =>
              persistent.mergeUnsentWrites,
            final IndexedDbCacheSettings indexedDb =>
              indexedDb.mergeUnsentWrites,
            final KeyValueCacheSettings keyValue => keyValue.mergeUnsentWrites,
            final MemoryCacheSettings memory => memory.mergeUnsentWrites,
            _ => false,
          },
        );
        initialization.complete();
      } catch (error, stackTrace) {
        initialization.completeError(error, stackTrace);
      }
    });
    client._initialized.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {
        client._initError = error;
        client._initStackTrace = stackTrace;
        Log.w(logTag, 'Initializing the client failed: $error');
      },
    );
    return client;
  }

  /// Takes the place of the change to [user] on the queue, in this call: the caller is the listener of the credentials
  /// provider, which runs inside the event of the auth provider (see `FirebaseAuthCredentialsProvider`). So what the
  /// app requested before the event runs as the earlier user, and what it requests after it, even in the same turn
  /// (a write in its own auth listener), runs as [user]. The JS, Android and iOS SDKs queue the change in their token
  /// listener in the same way.
  ///
  /// **One order for all changes.** Every change, before and after the initialization, is a task of the queue that
  /// is queued here, and joins the retryable operations only when its turn comes
  /// (`RetryableOperationQueue.runOnQueue`). So:
  /// - the changes are applied in the order they were announced: their tasks run in that order, and each is added
  ///   behind the earlier ones that are still waiting for the persistence;
  /// - a change is never applied before its turn. A retryable operation that is on the list is run by whichever
  ///   attempt comes first, also one that was queued for another operation or by a retry timer. A change that was put
  ///   on the list when it was announced could so be applied ahead of a write that was requested before it;
  /// - after the last change the engine works for the user the provider shows.
  ///
  /// The change is a retryable operation (the JS credential providers call `enqueueRetryable`): it is retried while
  /// the persistence fails, and the changes that follow it wait for it. An error that is not recoverable fails the
  /// queue, which reports it.
  ///
  /// An event for the user that was announced last (a refreshed token; the provider publishes every token change) is
  /// queued and retried the same way and restarts the streams, but it is no user change: it is not counted in
  /// [_pendingUserChanges], refuses nothing and does not hold the network.
  ///
  /// **Nothing the app requests runs as the earlier user while a change of users waits.** The task of a change completes after
  /// its first attempt, also when that failed because the persistence is not available, and the queue goes on: the
  /// retry, the stream events and the other retryable operations need it. From then until the change is applied
  /// ([_pendingUserChanges]), the engine still belongs to the earlier user, so an operation of the app whose turn
  /// comes first tries the waiting changes itself, in order ([_applyPendingUserChanges]), and fails with
  /// `unavailable` when they still can not be applied. It is never held: see [_enqueue].
  /// The network is offline for as long: a change that was tried and failed keeps it so (the JS
  /// `OfflineCause.CredentialChange`), and one that waits behind other retryable operations takes it offline when
  /// its turn comes (`RemoteStore.holdNetworkForCredentialChange`), so no stream sends the earlier user's queue
  /// with the token of the new user, which the credentials provider hands out since the event.
  ///
  /// PORTING NOTE: the JS SDK has this gap. Its `enqueueRetryable` also completes after the failed attempt, and an
  /// operation that was enqueued behind the change then runs against the local store of the earlier user. The Android
  /// and iOS SDKs run the change as one task of the worker queue and do not recover from a failing persistence at
  /// all.
  ///
  /// While the client initializes the task waits behind the initialization (the first task of the queue). After an
  /// initialization that failed it does nothing. A change that comes after [shutdown] was called does nothing; one
  /// whose turn (or retry) comes after it is dropped, and what the app requested behind it fails as an operation on a
  /// terminated client does ([_userChangeDropped]).
  void _queueCredentialChange(User user) {
    if (_isShutdown) {
      return;
    }
    // The provider publishes every change of the token, also the refresh of the user it showed already. Such an
    // event changes no user: it restarts the streams at its turn as before, and neither counts as a waiting change
    // nor holds the network, whatever waits ahead of it. It is compared with the user announced last, not with the
    // user of the engine: while a change from A to B waits, a refresh of B is no change, and one back to A is.
    final bool isUserChange = user != _announcedUser;
    _announcedUser = user;
    // Whether the change waits behind other retryable operations and keeps the network offline meanwhile.
    bool holdsNetwork = false;
    Future<void> change() async {
      if (_isShutdown) {
        _userChangeDropped = _userChangeDropped || isUserChange;
        return;
      }
      Log.d(logTag, 'Credential changed. Current user: ${user.uid}');
      await syncEngine.switchUserOnQueue(user);
      if (isUserChange) {
        _pendingUserChanges--;
      }
      if (holdsNetwork) {
        await remoteStore.releaseNetworkAfterCredentialChange();
      }
    }

    _queue.run<void>(() async {
      try {
        await _initialized;
      } catch (_) {
        return;
      }
      if (_isShutdown) {
        _userChangeDropped = _userChangeDropped || isUserChange;
        return;
      }
      if (!isUserChange) {
        await remoteStore.runRetryableOnQueue(change);
        return;
      }
      // Counted before the attempt and until it succeeded: an attempt that fails leaves the change waiting.
      _pendingUserChanges++;
      if (remoteStore.hasPendingRetryableOperations) {
        // The change is not tried in this turn when an operation ahead of it still fails, and then nothing else
        // takes the streams down: until it is applied they would work with the queue of the earlier user and the
        // token of the new one.
        holdsNetwork = true;
        await remoteStore.holdNetworkForCredentialChange();
      }
      await remoteStore.runRetryableOnQueue(change);
    }).ignore();
  }

  /// The changes to another user than the one announced before them (an event for the same user is not counted)
  /// whose turn on the queue came and that are not applied yet: they wait for the persistence, as
  /// retryable operations of the remote store. Only read and written on the queue. Not zero: the engine works for an
  /// earlier user than the one who was announced before the operation that runs now was requested.
  int _pendingUserChanges = 0;

  /// The user of the last event of the credentials provider, the first one included: an event that names this user
  /// again (a refreshed token) is no user change. See [_queueCredentialChange].
  User? _announcedUser;

  /// A user change was dropped because [shutdown] was called before it could be applied. The engine stays with the
  /// earlier user until the client is closed, and runs nothing more for the app.
  bool _userChangeDropped = false;

  /// The number of user changes that wait for the persistence. For tests.
  @visibleForTesting
  int get pendingUserChanges => _pendingUserChanges;

  /// Applies the user changes that wait for the persistence, for an operation of the app that runs on the queue now
  /// and was requested after them. Returns null when the engine works for the user the operation was requested by,
  /// and otherwise the error the operation fails with, without running:
  /// - `unavailable`, when a change still fails with a recoverable error of the persistence. The change stays
  ///   pending and is retried after its backoff, or by the next operation of the app;
  /// - the error of an operation on a terminated client, when a change was dropped by a shutdown.
  ///
  /// Throws the error of a retryable operation that is not recoverable. It fails the queue: the caller rethrows it.
  ///
  /// The retryable operations are tried in order, so the ones ahead of a change (a recovery probe, a primary state
  /// change) are tried first, as when a change is announced.
  Future<FirestoreException?> _applyPendingUserChanges() async {
    if (!_userChangeDropped && !_isShutdown) {
      await remoteStore.runPendingRetryableOnQueue();
    }
    if (_userChangeDropped || (_pendingUserChanges > 0 && _isShutdown)) {
      return _terminationCause ??
          FirestoreException(
            message: terminatedMessage,
            errorCode: FirestoreErrorCode.failedPrecondition,
          );
    }
    if (_pendingUserChanges > 0) {
      return FirestoreException(
        message: userChangePendingMessage,
        errorCode: FirestoreErrorCode.unavailable,
      );
    }
    return null;
  }

  /// The message of the `unavailable` error of an operation that was requested after a user change which the local
  /// cache could not apply yet.
  static const String userChangePendingMessage =
      'The signed-in user changed, and the local cache is not available to switch to the new user yet. The operation '
      'was not run, so that it does not run as the previous user. The client retries the switch; try the operation '
      'again.';

  /// PORTING NOTE: the Android SDK runs every client operation, and every callback of the remote store, on a single
  /// worker queue, so an operation always observes the effects of the operations that were requested before it. This
  /// queue plays that role; it is shared with the [RemoteStore].
  final SerialQueue _queue = SerialQueue();

  /// The queue of this client, for tests.
  @visibleForTesting
  SerialQueue get queue => _queue;

  /// Runs [task] on the queue, after the initialization. Fails with the error of the initialization if that failed.
  ///
  /// The operation on the queue settles the returned future itself, with the result or the error of [task] (the JS
  /// operations do that with a `Deferred`): the error of a client operation is for its caller and does not leave the
  /// operation on the queue. The exception is a failed internal assertion ([hardAssert]): the state of the client can
  /// not be trusted any more, so it also fails the queue, and with it every later operation (as an assertion that
  /// fails outside of the guarded part of a JS operation does).
  ///
  /// The initialization future is awaited rather than [_initError] read: a task that was queued while the
  /// initialization ran starts before the listener that records the error (the queue listens to the future first),
  /// and would otherwise run against a client whose stores were never created.
  ///
  /// **For what the app requests.** [task] runs as the user who was announced last before it was requested: when a
  /// user change still waits for the persistence at its turn, the change is tried first, and [task] does not run and
  /// fails with `unavailable` when the change still can not be applied (see [_applyPendingUserChanges]). Failing is
  /// what the operation would mostly do anyway, since the persistence it needs is the one that fails, and unlike
  /// holding it, it can not hang the caller, reorder the operations or keep one alive past a shutdown. Without a
  /// waiting change nothing is awaited that was not before. The work of the client itself, and what must run for
  /// whichever user the engine has, uses [_enqueueInternal].
  Future<T> _enqueue<T>(Future<T> Function() task) =>
      _enqueueTask<T>(task, forUser: true);

  /// [_enqueue] for a task that does not depend on the user of the engine, or that has to run for the user the engine
  /// has: removing a listener, the network switch, the maintenance of the cache. It does not wait for, try or fail on
  /// a user change that waits for the persistence.
  Future<T> _enqueueInternal<T>(Future<T> Function() task) =>
      _enqueueTask<T>(task, forUser: false);

  Future<T> _enqueueTask<T>(
    Future<T> Function() task, {
    required bool forUser,
  }) {
    final Completer<T> result = Completer<T>();
    _queue
        .run<void>(() async {
          try {
            final Object? initError = _initError;
            if (initError != null) {
              Error.throwWithStackTrace(initError, _initStackTrace!);
            }
            await _initialized;
          } catch (error, stackTrace) {
            result.completeError(error, stackTrace);
            return;
          }
          if (forUser && (_pendingUserChanges > 0 || _userChangeDropped)) {
            final FirestoreException? refused;
            try {
              refused = await _applyPendingUserChanges();
            } catch (error, stackTrace) {
              // A retryable operation failed with an error that is not recoverable: it fails the queue, as when its
              // own attempt does.
              result.completeError(error, stackTrace);
              rethrow;
            }
            if (refused != null) {
              result.completeError(refused, StackTrace.current);
              return;
            }
          }
          try {
            result.complete(await task());
          } catch (error, stackTrace) {
            result.completeError(error, stackTrace);
            if (error is AssertionError) {
              rethrow;
            }
          }
        })
        .catchError((Object error, StackTrace stackTrace) {
          // The queue failed before the operation ran.
          if (!result.isCompleted) {
            result.completeError(error, stackTrace);
          }
        });
    return result.future;
  }

  /// Runs [task] on the queue of the client, after its initialization: no other operation of this client runs in
  /// between. For the import of the JS SDK's cache, which reads another database between its transactions.
  Future<T> runExclusive<T>(Future<T> Function() task) {
    _verifyNotShutdown();
    return _enqueue<T>(task);
  }

  /// Returns a future that completes when all the writes that are pending right now were acknowledged (or rejected)
  /// by the backend.
  Future<void> waitForPendingWrites() async {
    _verifyNotShutdown();

    final Completer<void> source = Completer<void>();
    unawaited(
      _enqueue<void>(
        () => syncEngine.registerPendingWritesTask(source),
      ).catchError((Object error, StackTrace stackTrace) {
        if (!source.isCompleted) {
          source.completeError(error, stackTrace);
        }
      }),
    );
    return source.future;
  }

  /// The shortest time between two reads of the count by a stream of [pendingWriteCounts]: the changes of the
  /// mutation queue within that time are read and emitted together, so a stream emits at most 4 times a second.
  static const Duration pendingWriteCountInterval = Duration(milliseconds: 250);

  /// The streams of [pendingWriteCounts] that are listened to. [shutdown] closes them.
  final Set<_PendingWriteCounts> _pendingWriteCounts = <_PendingWriteCounts>{};

  /// Returns the number of batches in the mutation queue of the current user.
  Future<int> getPendingWriteCount() async {
    _verifyNotShutdown();
    return _enqueue<int>(() => localStore.getPendingWriteCount());
  }

  /// A stream of [getPendingWriteCount]: the count when it is listened to, and then the count after the mutation queue
  /// changed, at most once per [pendingWriteCountInterval] and only when it differs from the last one. Closes when the
  /// client shuts down.
  Stream<int> pendingWriteCounts() {
    late final _PendingWriteCounts counts;
    final StreamController<int> controller = StreamController<int>(
      onListen: () {
        if (_isShutdown) {
          counts.fail(
            _terminationCause ??
                FirestoreException(
                  message: terminatedMessage,
                  errorCode: FirestoreErrorCode.failedPrecondition,
                ),
          );
          return;
        }
        _pendingWriteCounts.add(counts);
        counts.read();
      },
      onCancel: () {
        _pendingWriteCounts.remove(counts);
        counts.stop();
      },
    );
    counts = _PendingWriteCounts(controller, getPendingWriteCount);
    return controller.stream;
  }

  void _onPendingWritesChanged() {
    for (final _PendingWriteCounts counts in _pendingWriteCounts) {
      counts.changed();
    }
  }

  /// The run of [_mergeQueuedWrites] that was started last, or null.
  Future<void>? _queuedWritesMerge;

  /// Completes when the merge of the writes that were queued before the instance started (or before the current user
  /// signed in) has ended: with `mergeUnsentWrites` on, see `SyncEngine.startMergingQueuedWrites`. At once when there
  /// was nothing to merge.
  @visibleForTesting
  Future<void> get queuedWritesMerged async {
    await _initialized;
    await _queuedWritesMerge;
  }

  /// NOT IN THE OFFICIAL SDKS: runs the merge of the queued writes (`SyncEngine.mergeQueuedWritesStep`), one
  /// transaction per operation of the queue: the operations that the app queues meanwhile, like its first reads, run
  /// between two parts instead of after the whole merge.
  void _mergeQueuedWrites() {
    _queuedWritesMerge = _runQueuedWritesMerge();
  }

  Future<void> _runQueuedWritesMerge() async {
    try {
      while (await _enqueueInternal<bool>(
        () async => !_isShutdown && await syncEngine.mergeQueuedWritesStep(),
      )) {}
    } catch (e) {
      // The queue stays as the last part left it, and the batches are sent as they are.
      Log.w(logTag, 'Merging the queued writes failed: $e');
    }
  }

  /// Adds a listener that is called whenever all the snapshot listeners are in sync with each other (and once right
  /// away).
  Future<void> addSnapshotsInSyncListener(void Function() listener) async {
    _verifyNotShutdown();
    return _enqueueInternal<void>(
      () async => eventManager.addSnapshotsInSyncListener(listener),
    );
  }

  /// Removes a listener that was added with [addSnapshotsInSyncListener]. A no-op after the client was shut down.
  Future<void> removeSnapshotsInSyncListener(void Function() listener) {
    if (_isShutdown) {
      return Future<void>.value();
    }
    return _enqueueInternal<void>(
      () async => eventManager.removeSnapshotsInSyncListener(listener),
    );
  }

  /// Stops using the network: listeners keep getting cached data and writes queue locally until [enableNetwork] is
  /// called. The setting is stored in the persistence only when the cache is persistent (SQLite or IndexedDB); with the
  /// memory cache it is not stored.
  Future<void> disableNetwork() async {
    _verifyNotShutdown();
    return _enqueueInternal<void>(() async {
      await remoteStore.disableNetwork();
      await _setPersistenceNetworkEnabled(false);
    });
  }

  /// Resumes using the network after [disableNetwork]; queued writes are sent and listeners resync. As there, the
  /// setting is stored only when the cache is persistent.
  Future<void> enableNetwork() async {
    _verifyNotShutdown();
    return _enqueueInternal<void>(() async {
      await remoteStore.enableNetwork();
      await _setPersistenceNetworkEnabled(true);
    });
  }

  /// Shuts down this client, cancels all writes / listeners, and releases all resources.
  ///
  /// Concurrent calls share one shutdown: the second call completes when the first one does.
  Future<void> shutdown() => _shutdownFuture ??= _shutdown();

  Future<void> _shutdown() async {
    // Reject new client calls and stop the background GC before anything is closed, so nothing starts against a
    // closed database.
    _isShutdown = true;
    for (final _PendingWriteCounts counts in _pendingWriteCounts) {
      counts.close();
    }
    _pendingWriteCounts.clear();
    // An initialization that is still running (the instance was terminated right after it was created) finishes
    // first: it may already have opened the persistence, and clearPersistence needs to know the file it opened.
    try {
      await _initialized;
    } catch (_) {
      // Close what the failed initialization opened.
    }
    _lruScheduler?.stop();
    _indexBackfillScheduler?.stop();
    _clientMetadataRefresher?.stop();
    final Persistence? opened = _persistenceStarted ? persistence : null;
    if (_sharedClientState != null && opened is IndexedDbPersistence) {
      // Before the other tabs learn that this one is gone (below): they no longer count on its lease and can take it
      // over at once.
      opened.markClosing();
    }
    // Before the remote store is shut down: the changes of the other clients are no longer applied, and the other
    // clients learn that this one is gone (the primary stops listening to the targets of this client).
    _sharedClientState?.shutdown();

    await onCredentialChangeSubscription.cancel();
    await appCheckProvider?.close();
    if (_remoteStoreCreated) {
      await remoteStore.shutdown();
    }
    if (_persistenceStarted) {
      await persistence.shutdown();
    }
  }

  /// Whether [shutdown] was called on this client.
  bool get isTerminated => _isShutdown;

  /// Deletes the local persistence files of this client. Only allowed after
  /// [shutdown]; a no-op for memory persistence.
  ///
  /// Throws a [FirestoreException] with [FirestoreErrorCode.failedPrecondition]
  /// while the client is running, and one with [FirestoreErrorCode.unknown]
  /// when a file can't be deleted (like upstream).
  Future<void> clearPersistence() async {
    if (!_isShutdown) {
      throw FirestoreException(
        message:
            'Persistence cannot be cleared while the firestore instance is running.',
        errorCode: FirestoreErrorCode.failedPrecondition,
      );
    }
    // The database has to be closed before its files go away.
    await _shutdownFuture;
    if (!_persistenceStartAttempted) {
      // [supportsFieldIndexes]: the client was configured with a persistent cache.
      if (_initError != null && supportsFieldIndexes) {
        // The initialization failed before it came to the cache, which may hold data from an earlier run: saying
        // nothing would tell the caller that it is gone.
        throw FirestoreException(
          message:
              'Failed to clear persistence: the instance failed before it opened its cache, which was not deleted '
              '($_initError).',
          errorCode: FirestoreErrorCode.unknown,
          cause: _initError,
        );
      }
      // A memory cache: nothing is stored.
      return;
    }
    // Also after a start that failed (a damaged file, a cache of another schema version): each persistence deletes
    // what it can identify as the cache of this app and database, and throws when it deleted nothing.
    final Persistence persistence = this.persistence;
    if (persistence is SQLitePersistence) {
      await persistence.clearPersistence();
    } else if (persistence is IndexedDbPersistence) {
      await persistence.clearPersistence();
    } else if (persistence is KeyValuePersistence) {
      await persistence.clearPersistence();
    }
  }

  /// Starts listening to a query. */
  Future<QueryStream> listen(Query query, ListenOptions options) async {
    _verifyNotShutdown();

    final QueryStream queryListener = QueryStream(
      query,
      options,
      stopListening,
    );
    await _enqueue<int>(() => eventManager.addQueryListener(queryListener));
    return queryListener;
  }

  /// Stops listening to a query previously listened to.
  Future<void> stopListening(QueryStream listener) {
    // Removing a listener after the client was shut down is not an error (the listener is gone with the client).
    if (_isShutdown) {
      return Future<void>.value();
    }

    return _enqueueInternal<bool>(
      () => eventManager.removeQueryListener(listener),
    );
  }

  /// Reads [docKey] from the local cache only. Returns null when the cache knows that the document does not exist (a
  /// cached deletion), and throws an `unavailable` error when the cache has nothing usable for it: the document is not
  /// cached at all, or only an `UnknownDocument` is, whose data is not known yet.
  Future<Document?> getDocumentFromLocalCache(DocumentKey docKey) async {
    _verifyNotShutdown();

    // As the JS `readDocumentFromCache`: the error of the read is turned into the error of the user on the queue.
    final MaybeDocument? maybeDoc = await _enqueue<MaybeDocument?>(
      () => _userErrorIfRecoverable(
        localStore.readDocument(docKey),
        'Failed to get document \'$docKey\' from cache',
      ),
    );

    if (maybeDoc is Document) {
      return maybeDoc;
    } else if (maybeDoc is NoDocument) {
      return null;
    } else {
      throw FirestoreException(
        message:
            'Failed to get document from cache. (However, this document may exist on the server. Run again without '
            'setting source to CACHE to attempt to retrieve the document from the server.)',
        errorCode: FirestoreErrorCode.unavailable,
      );
    }
  }

  /// Fails with an `unavailable` [FirestoreException] when [future] fails because the persistence is not available
  /// (the JS
  /// `wrapInUserErrorIfRecoverable`).
  static Future<T> _userErrorIfRecoverable<T>(
    Future<T> future,
    String message,
  ) {
    return future.catchError(
      (Object error) => throw FirestoreException(
        message: '$message: $error',
        errorCode: FirestoreErrorCode.unavailable,
      ),
      test: isRecoverablePersistenceError,
    );
  }

  /// Runs [query] against the local cache only and returns the result as a snapshot that is marked as from cache.
  Future<ViewSnapshot> getDocumentsFromLocalCache(Query query) async {
    _verifyNotShutdown();

    // As the JS `executeQueryFromCache`.
    final QueryResult queryResult = await _enqueue<QueryResult>(
      () => _userErrorIfRecoverable(
        localStore.executeQuery(query, usePreviousResults: true),
        'Failed to execute query \'$query\' against cache',
      ),
    );

    final View view = View(query, queryResult.remoteKeys);
    final ViewDocumentChanges viewDocChanges = view.computeDocChanges(
      queryResult.documents,
    );
    return view.applyChanges(viewDocChanges).snapshot!;
  }

  /// Loads the bundle read from [bundleData] into the local cache, reporting the progress to [resultTask].
  Future<void> loadBundle(
    Stream<List<int>> bundleData,
    LoadBundleTask resultTask,
  ) async {
    _verifyNotShutdown();

    final BundleReader bundleReader = BundleReader(
      BundleSerializer(RemoteSerializer(databaseInfo.databaseId)),
      bundleData,
    );
    return _enqueue<void>(
      () => syncEngine.loadBundle(bundleReader, resultTask),
    );
  }

  /// Makes [fieldIndexes] the configured field indexes, see [LocalStore.configureFieldIndexes].
  Future<void> configureFieldIndexes(List<FieldIndex> fieldIndexes) async {
    _verifyNotShutdown();
    return _enqueue<void>(() => localStore.configureFieldIndexes(fieldIndexes));
  }

  /// Turns the automatic creation of field indexes on or off.
  Future<void> setIndexAutoCreationEnabled({required bool enabled}) async {
    _verifyNotShutdown();
    return _enqueue<void>(
      () async => localStore.indexAutoCreationEnabled = enabled,
    );
  }

  /// Removes all field indexes and their entries.
  Future<void> deleteAllFieldIndexes() async {
    _verifyNotShutdown();
    return _enqueue<void>(() => localStore.deleteAllFieldIndexes());
  }

  /// Runs one index backfill now, without waiting for the scheduled one, and returns the number of documents that
  /// were processed (at most [maxDocuments], by default `IndexBackfillSettings.documentsPerRun`; 0 when the indexes
  /// are up to date, the client has no field indexes or was shut down).
  @visibleForTesting
  Future<int> backfillIndexes({int? maxDocuments}) async {
    _verifyNotShutdown();
    return _enqueue<int>(() async {
      final IndexBackfiller? backfiller = _indexBackfiller;
      if (backfiller == null || _isShutdown) {
        return 0;
      }
      try {
        return await backfiller.backfill(maxDocuments: maxDocuments);
      } on FirestoreException catch (e) {
        // Only the primary client of the cache backfills.
        if (isPrimaryLeaseLoss(e)) {
          return 0;
        }
        rethrow;
      }
    });
  }

  /// The documents of one run of [fillIndexes]. A run blocks the queue of the client; at 50 to 200 us per document
  /// (docs/spikes/offline_forever.md) a run of 100 lasts about 5 to 20 ms plus the fixed cost of a run, and the other
  /// operations of the client run between two runs.
  static const int fillIndexesDocumentsPerRun = 100;

  /// Fills the field indexes now, in runs of [fillIndexesDocumentsPerRun] documents, each a separate task of the
  /// queue, until a run finds nothing to index or [maxDocuments] documents were indexed (no limit when null). Returns
  /// the number of documents indexed. Stops early, with the count so far, when the client is shut down meanwhile.
  Future<int> fillIndexes({int? maxDocuments}) async {
    _verifyNotShutdown();
    int total = 0;
    while (!_isShutdown && (maxDocuments == null || total < maxDocuments)) {
      final int cap = maxDocuments == null
          ? fillIndexesDocumentsPerRun
          : min(fillIndexesDocumentsPerRun, maxDocuments - total);
      final int processed = await backfillIndexes(maxDocuments: cap);
      if (processed == 0) {
        break;
      }
      total += processed;
    }
    return total;
  }

  /// Returns the named query saved by a loaded bundle under [queryName], or null if there is none.
  Future<Query?> getNamedQuery(String queryName) async {
    _verifyNotShutdown();

    return _enqueue<Query?>(() async {
      final NamedQuery? namedQuery = await localStore.getNamedQuery(queryName);
      if (namedQuery == null) {
        return null;
      }
      return namedQuery.bundledQuery.toQuery();
    });
  }

  /// Writes mutations. The returned Future will be notified when it's written to the backend.
  Future<void> write(final List<Mutation> mutations) async {
    _verifyNotShutdown();

    // As firestoreClientWrite in the JS SDK: the caller listens to the future of the write from the start. The sync
    // engine can fail it while the queued task is still running (a mutation that could not be stored), and awaiting
    // the task first would leave that error without a listener.
    final Completer<void> source = Completer<void>();
    unawaited(
      _enqueue<void>(
        () => syncEngine.writeMutations(mutations, source),
      ).catchError((Object error, StackTrace stackTrace) {
        if (!source.isCompleted) {
          source.completeError(error, stackTrace);
        }
      }),
    );
    return source.future;
  }

  /// Runs an aggregation over [query] on the server. Fails with an
  /// `unavailable` error when offline.
  Future<Map<String, FieldValue>> runAggregateQuery(
    Query query,
    List<AggregateField> aggregateFields,
  ) async {
    _verifyNotShutdown();

    return _enqueue<Map<String, FieldValue>>(
      () => syncEngine.runAggregateQuery(query, aggregateFields),
    );
  }

  /// Runs a vector query over [query] on the server. Fails with an
  /// `unavailable` error when offline.
  Future<List<Document>> runVectorQuery(
    Query query,
    VectorQuery vectorQuery,
  ) async {
    _verifyNotShutdown();

    return _enqueue<List<Document>>(
      () => syncEngine.runVectorQuery(query, vectorQuery),
    );
  }

  /// Executes a pipeline on the server. Fails with an `unavailable` error when
  /// offline.
  Future<List<proto.ExecutePipelineResponse>> executePipeline(
    proto.ExecutePipelineRequest request,
  ) async {
    _verifyNotShutdown();

    return _enqueue<List<proto.ExecutePipelineResponse>>(
      () => remoteStore.executePipeline(request),
    );
  }

  /// Executes the transaction in [updateFunction], with up to [maxAttempts] attempts (with a backoff in between).
  Future<TResult> transaction<TResult>(
    Future<TResult> Function(Transaction) updateFunction,
    int maxAttempts, {
    bool readOnly = false,
    SnapshotVersion? readTime,
  }) async {
    _verifyNotShutdown();
    // The runner calls the remote store outside the queue: it has to exist.
    await _initialized;

    return TransactionRunner<TResult>(
      createTransaction: () =>
          remoteStore.createTransaction(readOnly: readOnly, readTime: readTime),
      maxAttempts: maxAttempts,
      // A scheduler of its own: a [TaskScheduler] holds only one pending task per [TaskId], and transactions run
      // concurrently, each one waiting for its own backoff.
      backoff: ExponentialBackoff(
        TaskScheduler('transaction'),
        TaskId.retryTransaction,
      ),
      updateFunction: updateFunction,
      isTerminated: () => _isShutdown,
    ).run();
  }

  Future<void> _initialize(
    User user,
    bool usePersistence,
    int cacheSizeBytes,
    OpenDatabase? openDatabase,
    BehaviorSubject<bool> onNetworkConnected,
    TaskScheduler scheduler, {
    MemoryGarbageCollectorSettings? memoryLruGcSettings,
    PersistentCacheSettings? persistentCacheSettings,
    IndexedDbCacheSettings? indexedDbCacheSettings,
    KeyValueCacheSettings? keyValueCacheSettings,
    ConnectivityChangeDetector? connectivityDetector,
    SharedClientStateStorage? sharedClientStateStorage,
    bool mergeUnsentWrites = false,
    bool useIndexedDb = false,
  }) async {
    // Note: The initialization work must all be synchronous (we can't dispatch more work) since external write/listen
    // operations could get queued to run before that subsequent work completes.
    Log.d(logTag, 'Initializing. user=${user.uid}');

    LruGarbageCollector? gc;
    if (keyValueCacheSettings != null) {
      final KeyValuePersistence
      keyValue = keyValueCacheSettings.createPersistence(
        databaseId: databaseInfo.databaseId,
        serializer: LocalSerializer(RemoteSerializer(databaseInfo.databaseId)),
        lruParams: LruGarbageCollectorParams.withCacheSizeBytes(cacheSizeBytes),
      );
      gc = keyValue.garbageCollector;
      persistence = keyValue;
    } else if (useIndexedDb) {
      final IndexedDbCacheSettings indexedDbSettings = indexedDbCacheSettings!;
      // Multi-tab: the tabs share their state through LocalStorage (`WebStorageSharedClientState.isAvailable` of the
      // JS SDK, checked in `MultiTabOfflineComponentProvider`). A test gives the storage of another window.
      final bool multiTab =
          indexedDbSettings.multiTab || sharedClientStateStorage != null;
      if (multiTab) {
        sharedClientStateStorage ??= indexedDbSettings
            .createSharedClientStateStorage();
        if (sharedClientStateStorage == null) {
          throw FirestoreException(
            message:
                'IndexedDbCacheSettings.multiTab needs window.localStorage, which is not available here (a worker, or '
                'the storage of the page is blocked). Use the cache of one tab (multiTab: false) instead.',
            errorCode: FirestoreErrorCode.unimplemented,
          );
        }
      }
      final IndexedDbPersistence
      indexedDb = indexedDbSettings.createPersistence(
        persistenceKey: databaseInfo.persistenceKey,
        databaseId: databaseInfo.databaseId,
        serializer: LocalSerializer(RemoteSerializer(databaseInfo.databaseId)),
        lruParams: LruGarbageCollectorParams.withCacheSizeBytes(cacheSizeBytes),
        multiTab: multiTab,
      );
      gc = indexedDb.garbageCollector;
      persistence = indexedDb;
    } else if (usePersistence && openDatabase != null) {
      final LocalSerializer serializer = LocalSerializer(
        RemoteSerializer(databaseInfo.databaseId),
      );
      final LruGarbageCollectorParams params =
          LruGarbageCollectorParams.withCacheSizeBytes(cacheSizeBytes);

      final SQLitePersistence
      persistence = await SQLitePersistence.createWithLease(
        databaseInfo.persistenceKey,
        databaseInfo.databaseId,
        serializer,
        openDatabase,
        params,
        // Clients that share their state elect the primary as JS tabs with tab synchronization do; the others
        // take the lease when they start (see PrimaryLeaseMode.forceOwnership).
        leaseMode: sharedClientStateStorage != null
            ? PrimaryLeaseMode.multipleClients
            : PrimaryLeaseMode.forceOwnership,
      );

      final SQLiteLruReferenceDelegate lruDelegate =
          persistence.referenceDelegate;
      gc = lruDelegate.garbageCollector;
      this.persistence = persistence;
    } else if (memoryLruGcSettings is MemoryLruGcSettings) {
      final MemoryPersistence memoryPersistence =
          MemoryPersistence.createLruGcMemoryPersistence(
            LruGarbageCollectorParams.withCacheSizeBytes(
              memoryLruGcSettings.sizeBytes,
            ),
            LocalSerializer(RemoteSerializer(databaseInfo.databaseId)),
          );
      gc = (memoryPersistence.referenceDelegate as MemoryLruReferenceDelegate)
          .garbageCollector;
      persistence = memoryPersistence;
    } else {
      persistence = MemoryPersistence.createEagerGcMemoryPersistence();
    }

    _persistenceStartAttempted = true;
    await persistence.start();
    _persistenceStarted = true;
    localStore = LocalStore(persistence, user)
      ..mergeUnsentWrites = mergeUnsentWrites;
    if (gc != null) {
      _lruScheduler =
          gc.newScheduler(scheduler, localStore) //
            ..start();
    }
    final Persistence started = persistence;
    if (started is SQLitePersistence ||
        started is IndexedDbPersistence ||
        started is KeyValuePersistence) {
      // A persistent cache from the deprecated `persistenceEnabled` setting has the default settings.
      final IndexedDbCacheSettings? indexedDbSettings = indexedDbCacheSettings;
      final KeyValueCacheSettings? keyValueSettings = keyValueCacheSettings;
      final PersistentCacheSettings cacheSettings =
          persistentCacheSettings ?? PersistentCacheSettings();
      final IndexBackfillSettings backfillSettings =
          indexedDbSettings?.indexBackfill ??
          keyValueSettings?.indexBackfill ??
          cacheSettings.indexBackfill;
      if (indexedDbSettings?.indexAutoCreation ??
          keyValueSettings?.indexAutoCreation ??
          cacheSettings.indexAutoCreation) {
        // The same switch as PersistentCacheIndexManager.enableIndexAutoCreation, before any query can run.
        localStore.indexAutoCreationEnabled = true;
      }
      final IndexBackfiller indexBackfiller = _indexBackfiller =
          IndexBackfiller(started, localStore)
            ..maxDocumentsToProcess = backfillSettings.documentsPerRun;
      _indexBackfillScheduler = IndexBackfillerScheduler(
        indexBackfiller,
        scheduler,
        // On the queue of the client, like every other operation of the local store.
        run: (Future<int> Function() backfill) => _enqueueInternal<int>(
          () async => _isShutdown ? 0 : await backfill(),
        ),
        initialDelay: backfillSettings.initialDelay,
        regularDelay: backfillSettings.interval,
      )..start();
    }
    if (started is SQLitePersistence) {
      // Another client that clears the cache while this one runs ends this one, as in the JS SDK.
      started.databaseClearedListener = () => shutdown();
      _clientMetadataRefresher = ClientMetadataRefresher(
        scheduler,
        run: () => _enqueueInternal<void>(() async {
          if (!_isShutdown) {
            await started.refreshClientMetadata();
            await syncEngine.handleClientMetadataRefresh();
          }
        }),
      )..start();
    } else if (started is IndexedDbPersistence) {
      // Another client that deletes the database while this one runs ends this one, as in the JS SDK; so does one that
      // took the primary lease over (this tab was in the background long enough for its lease to lapse). The listeners
      // get the error, and so does every later operation.
      started.databaseClearedListener = () {
        final FirestoreException? cause = started.terminationCause;
        if (cause != null && !_isShutdown) {
          _terminationCause = cause;
          if (_eventManagerCreated) {
            eventManager.failAll(cause);
          }
        }
        shutdown();
      };
      // The JS SDK refreshes the client row and the primary lease every 4 s: a JS tab finds the lease alive. In
      // multi-tab mode the refresh is also how a secondary takes the lease over, and the primary then fills its write
      // pipeline as with SQLite.
      _clientMetadataRefresher = ClientMetadataRefresher(
        scheduler,
        run: () => _enqueueInternal<void>(() async {
          if (!_isShutdown) {
            await started.refreshClientMetadata();
            await syncEngine.handleClientMetadataRefresh();
          }
        }),
      )..start();
    }

    final Datastore datastore = Datastore(
      scheduler,
      databaseInfo,
      credentialsProvider,
      appCheckProvider: appCheckProvider,
    );
    remoteStore = RemoteStore(
      this,
      localStore,
      datastore,
      onNetworkConnected,
      scheduler,
      queue: _queue,
      connectivityDetector: connectivityDetector,
    );
    _remoteStoreCreated = true;

    final String? sharedClientId = _multiClientId(persistence);
    final StorageSharedClientState? sharedClientState =
        sharedClientStateStorage != null && sharedClientId != null
        ? StorageSharedClientState(
            sharedClientStateStorage,
            // The changes of the other clients are applied on the queue of this client, and retried while the
            // persistence fails (the JS `enqueueRetryable`).
            (Future<void> Function() operation) =>
                remoteStore.enqueueRetryable(() async {
                  if (!_isShutdown) {
                    await operation();
                  }
                }),
            indexedDbStoragePrefix(
              databaseInfo.persistenceKey,
              databaseInfo.databaseId,
            ),
            sharedClientId,
            user,
          )
        : null;
    _sharedClientState = sharedClientState;
    final Persistence opened = persistence;
    if (sharedClientState != null && opened is IndexedDbPersistence) {
      // The tabs share the listen sequence numbers (`sequenceNumberSyncer` of the JS SDK), so that the sequence
      // numbers of the documents and targets keep the order of their use across tabs for the garbage collector.
      opened.sequenceNumberListener = sharedClientState.writeSequenceNumber;
      sharedClientState
        ..sequenceNumberHandler = opened.advanceListenSequenceNumber
        // A tab that closed (or terminated) marked itself as closed before it removed its state: a secondary can take
        // the lease at once instead of at its next refresh.
        ..clientRemovedHandler = () async {
          if (!_isShutdown && !isPrimaryClient) {
            await opened.refreshClientMetadata();
          }
        };
      // As a JS tab: a page hidden for good shuts the client down, which releases the lease and removes its state.
      opened.pageHideListener = () => unawaited(shutdown());
    }

    syncEngine =
        SyncEngine(
            localStore,
            remoteStore,
            user,
            sharedClientState: sharedClientState,
            // A client that shares its state is primary once the lease says so (as in the JS SDK).
            startAsPrimary: sharedClientState == null,
          )
          ..onPendingWritesChanged = _onPendingWritesChanged
          ..onQueuedWritesToMerge = _mergeQueuedWrites;
    eventManager = EventManager(syncEngine);
    _eventManagerCreated = true;
    sharedClientState
      ?..syncEngine = syncEngine
      ..onlineStateHandler = (OnlineState onlineState) => unawaited(
        syncEngine.applyOnlineStateChange(
          onlineState,
          OnlineStateSource.sharedClientState,
        ),
      );

    // NOTE: RemoteStore depends on LocalStore (for persisting stream tokens,
    // refilling mutation queue, etc.) so must be started after LocalStore.
    await localStore.start();
    // Before the remote store asks for the first batch to send: the local store holds the batches back while the
    // queue is merged.
    await syncEngine.startMergingQueuedWrites();
    if (sharedClientState != null) {
      await sharedClientState.start();
      // The primary state is known before the remote store starts, so that a secondary client never opens a stream
      // (the JS `remoteStoreApplyPrimaryState` before the network is enabled). The listener below is called again
      // with the same state, which changes nothing.
      await _applyPrimaryState(isPrimaryClient);
    }
    await remoteStore.start();

    // Called right away with the current state; a lone client is always primary, and nothing changes then.
    persistence.setPrimaryStateListener(({required bool isPrimary}) {
      // Called inside a transaction of the persistence: the work is queued behind the task that is running. A
      // retryable operation, as in JS: it is retried while the persistence fails.
      remoteStore
          .enqueueRetryable(() => _applyPrimaryState(isPrimary))
          .catchError((Object error) {
            Log.w(
              logTag,
              'Applying the primary state $isPrimary failed: $error',
            );
          });
    });
  }

  /// The state shared with the other clients of the cache, when the client was started with a
  /// [SharedClientStateStorage] and its persistence can have several clients; null otherwise.
  SharedClientState? _sharedClientState;

  /// Whether this client shares its state with the other clients of its cache (see [start]).
  @visibleForTesting
  bool get sharesClientState => _sharedClientState != null;

  /// The id of this client in a persistence that several clients can open at once, or null for one that only one
  /// client can use (memory, key-value).
  static String? _multiClientId(Persistence persistence) =>
      switch (persistence) {
        final SQLitePersistence sqlite => sqlite.clientMetadata.clientId,
        final IndexedDbPersistence indexedDb => indexedDb.clientId,
        _ => null,
      };

  /// Only the primary client of a cache uses the network, collects garbage and backfills indexes
  /// (`setPrimaryStateListener` in the `MultiTabOfflineComponentProvider` of the JS SDK).
  Future<void> _applyPrimaryState(bool isPrimary) async {
    if (_isShutdown) {
      return;
    }
    await syncEngine.applyPrimaryState(isPrimary: isPrimary);
    if (isPrimary) {
      _lruScheduler?.start();
      _indexBackfillScheduler?.start();
    } else {
      _lruScheduler?.stop();
      _indexBackfillScheduler?.stop();
    }
  }

  /// A client without network gives the primary lease to a client with network (as in the JS SDK).
  Future<void> _setPersistenceNetworkEnabled(bool enabled) async {
    final Persistence persistence = this.persistence;
    if (persistence is SQLitePersistence) {
      await persistence.setNetworkEnabled(enabled: enabled);
    } else if (persistence is IndexedDbPersistence) {
      await persistence.setNetworkEnabled(enabled: enabled);
    }
  }

  /// Throws the error of a terminated client, see [_verifyNotShutdown]. For the entry points of `Firestore` that
  /// check something else before they reach the client.
  void verifyNotTerminated() => _verifyNotShutdown();

  /// Throws the error every client call fails with once [shutdown] was called: a [FirestoreException] with
  /// [FirestoreErrorCode.failedPrecondition], as the JS SDK (Android throws an IllegalStateException with the same
  /// message). The methods that call it are `async`, so callers get it through the returned future.
  void _verifyNotShutdown() {
    if (_isShutdown) {
      final FirestoreException? cause = _terminationCause;
      if (cause != null) {
        throw cause;
      }
      throw FirestoreException(
        message: terminatedMessage,
        errorCode: FirestoreErrorCode.failedPrecondition,
      );
    }
  }

  /// The message of the error for a call on a terminated client.
  static const String terminatedMessage =
      'The client has already been terminated.';

  // The callbacks of the remote store run on the queue already (they are the JS `remoteSyncer`): they call the sync
  // engine directly.

  @override
  Future<void> handleRemoteEvent(RemoteEvent remoteEvent) =>
      syncEngine.handleRemoteEvent(remoteEvent);

  @override
  Future<void> handleRejectedListen(int targetId, GrpcError error) =>
      syncEngine.handleRejectedListen(targetId, error);

  @override
  Future<void> handleSuccessfulWrite(MutationBatchResult mutationBatchResult) =>
      syncEngine.handleSuccessfulWrite(mutationBatchResult);

  @override
  Future<void> handleRejectedWrite(int batchId, GrpcError error) =>
      syncEngine.handleRejectedWrite(batchId, error);

  @override
  Future<void> handleOnlineStateChange(OnlineState onlineState) =>
      syncEngine.handleOnlineStateChange(onlineState);

  @override
  ImmutableSortedSet<DocumentKey> Function(int targetId)
  get getRemoteKeysForTarget {
    return (int targetId) {
      return syncEngine.getRemoteKeysForTarget(targetId);
    };
  }
}

/// One stream of [FirestoreClient.pendingWriteCounts]. A change starts a timer of
/// [FirestoreClient.pendingWriteCountInterval] (unless one runs already) and the count is read once when it fires: a
/// trailing throttle, so the last change is always emitted.
class _PendingWriteCounts {
  _PendingWriteCounts(this._controller, this._count);

  final StreamController<int> _controller;
  final Future<int> Function() _count;
  Timer? _timer;
  int? _last;

  void changed() {
    _timer ??= Timer(FirestoreClient.pendingWriteCountInterval, () {
      _timer = null;
      read();
    });
  }

  /// Reads the count and emits it when it differs from the last one. The reads run on the client's queue, so they
  /// complete in order.
  void read() {
    _count().then(
      (int count) {
        if (!_controller.isClosed && count != _last) {
          _last = count;
          _controller.add(count);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!_controller.isClosed) {
          _controller.addError(error, stackTrace);
        }
      },
    );
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  void fail(Object error) {
    if (!_controller.isClosed) {
      _controller.addError(error);
    }
    close();
  }

  void close() {
    stop();
    unawaited(_controller.close());
  }
}
