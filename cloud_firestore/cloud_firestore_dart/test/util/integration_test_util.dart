// File created by
// Lung Razvan <long1eu>
// on 08/10/2018

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:cloud_firestore_dart/src/firebase/firestore/auth/credentials_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/auth/user.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/database_info.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/firestore_client.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/document_reference.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/document_snapshot.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/firestore.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/firestore_settings.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/get_options.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/shared_client_state_storage.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/database_id.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/query.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/query_snapshot.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/connectivity_change_detector.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/channel_options_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/datastore.dart'
    show Datastore;
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/firestore_transport.dart'
    show FirestoreTransport;
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/transport_factory.dart'
    show createTransport;
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/web/web_channel_transport.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/source.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/database.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/timer_task.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/util.dart';
import 'package:firebase_app_dart/internal.dart';
import 'package:rxdart/subjects.dart';
import 'package:test/test.dart';

import '../unit/firebase/firestore/local/mock/database_mock.dart';
import 'io_web_http_client.dart';
import 'prod_provider/firestore_provider.dart';
import 'test_backend.dart';
import 'test_hygiene.dart';

// ignore: avoid_classes_with_only_static_members
/// A set of helper methods for tests
class IntegrationTestUtil {
  static int dbIndex = 0;

  /// Unique to this isolate: `dart test -j` runs several test files in isolates of one process (and several
  /// processes may share `build/test`), each with its own [dbIndex]. Without it two files that use the same database
  /// path open the same SQLite file, and the client that opened it last takes over the primary lease.
  static final String _isolateId =
      '${pid}_${Random.secure().nextInt(1 << 32).toRadixString(36)}';

  /// The database files created by [testFirestoreInstance] (without a fixed name), deleted by [tearDown].
  static final List<String> _createdDatabases = <String>[];

  /// A database name for a new test instance that no other test file, isolate or process uses: [dbPath], this
  /// isolate's id and a counter.
  static String newDatabaseName(String dbPath) =>
      '${dbPath}_${_isolateId}_${dbIndex++}.db';

  // Alternate project ID for creating 'bad' references. Doesn't actually need
  // to work.
  static const String badProjectId = 'test-project-2';

  /// Online status of all active Firestore clients.
  static final Map<FirebaseFirestore, bool> firestoreStatus =
      <FirebaseFirestore, bool>{};

  /// The credentials provider of each test instance, to be able to switch the user.
  static final Map<FirebaseFirestore, MockCredentialsProvider>
  credentialsProviders = <FirebaseFirestore, MockCredentialsProvider>{};

  /// Switches the user of the given test [firestore] instance.
  static void testChangeUserTo(FirebaseFirestore firestore, User user) {
    credentialsProviders[firestore]!.changeUserTo(user);
  }

  static final FirestoreProvider provider = FirestoreProvider();

  static bool sentFirstWrite = false;

  static String currentDatabasePath = 'test';

  /// The `host:port` of the Firestore emulator, taken from the
  /// `FIRESTORE_EMULATOR_HOST` environment variable, or null if it is not set.
  static String? get emulatorHost => TestBackend().emulatorHost;

  /// The `host:port` of the Enterprise edition emulator, taken from the
  /// `FIRESTORE_ENTERPRISE_EMULATOR_HOST` environment variable, or null if it
  /// is not set (see `tool/start_enterprise_emulator.sh`).
  static String? get enterpriseEmulatorHost =>
      TestBackend().enterpriseEmulatorHost;

  /// The reason to skip a test that needs an Enterprise edition backend, or
  /// null when the emulator or a real Enterprise edition database is
  /// configured: `test('...', skip: enterpriseEmulatorSkipReason, ...)`.
  static String? get enterpriseEmulatorSkipReason =>
      TestBackend().enterpriseEmulatorSkipReason;

  /// Whether the Enterprise edition tests run against a real Enterprise
  /// edition database (opt-in with `FIRESTORE_TEST_PROJECT_ID` and
  /// `FIRESTORE_ENTERPRISE_TEST_DATABASE_ID`, see `test/util/test_backend.dart`)
  /// instead of the emulator. Tests that pin a limitation of the emulator check
  /// the backend's real answer when it is true.
  static bool get enterpriseUsesRealProject =>
      TestBackend().enterpriseUsesRealProject;

  /// The reason to skip an Enterprise edition test that pins a limitation of
  /// the emulator, or null against a real database:
  /// `test('...', skip: skipOnEnterpriseEmulator('what the emulator does'), ...)`.
  static String? skipOnEnterpriseEmulator(String reason) =>
      TestBackend().skipOnEnterpriseEmulator(reason);

  /// The reason to skip an Enterprise edition test that cannot run against the
  /// shared real database, or null against the emulator.
  static String? skipOnRealEnterprise(String reason) =>
      TestBackend().skipOnRealEnterprise(reason);

  /// Whether the standard suite runs against an Enterprise edition emulator
  /// (`tool/test_integration.sh enterprise`).
  static bool get isEnterpriseEdition => TestBackend().isEnterpriseEdition;

  /// The reason to skip a test whose expectations only hold for the Standard
  /// edition, or null when the suite runs against a Standard edition
  /// backend: `test('...', skip: skipOnEnterprise('what differs'), ...)`.
  /// The differences are listed in the "Enterprise edition differences"
  /// section of docs/guides/emulator_and_testing.md and pinned by
  /// `test/integration_enterprise/edition_differences_test.dart`.
  static String? skipOnEnterprise(String reason) =>
      TestBackend().skipOnEnterprise(reason);

  /// The project of the Enterprise edition backend: the real project when [enterpriseUsesRealProject], else the
  /// project of the emulator.
  static String get enterpriseProjectId =>
      TestBackend().enterpriseUsesRealProject
      ? TestBackend().realProjectId!
      : FirestoreProvider.fallbackProjectId;

  /// The database that [testEnterpriseFirestore] uses. Against a real project it is the one named database of
  /// `FIRESTORE_ENTERPRISE_TEST_DATABASE_ID`, shared by every file (the tests write to collections with unique ids).
  ///
  /// On the emulator it is a new one for every test file (each file runs in an isolate of its own), so that the
  /// files that run at the same time do not share their data.
  ///
  /// The emulator (v1.22.0) keeps the locks of an atomic pipeline (`execute(atomic: true)`) that fails, for about a
  /// minute, and they block every write to the same database: one such test held up the writes of the files next
  /// to it until they timed out after 30 s. Its locks do not reach another database. A database of its own also
  /// keeps a collection group or `database()` pipeline from reading what the other files and earlier runs wrote.
  /// The emulator creates a database on its first use.
  static String get enterpriseDatabaseId =>
      TestBackend().realEnterpriseDatabaseId ?? _enterpriseEmulatorDatabaseId;

  static final String _enterpriseEmulatorDatabaseId =
      'it-$pid-${Random.secure().nextInt(1 << 32).toRadixString(36)}';

  /// Whether the suite runs against a real Firebase project (opt-in with
  /// `FIRESTORE_TEST_PROJECT_ID`, see `test/util/test_backend.dart`).
  static bool get usesRealProject => TestBackend().usesRealProject;

  /// Access tokens for the real project. Created lazily and shared, so that
  /// the credentials are resolved once per test process.
  static final ApplicationDefaultTokenSource _realProjectTokens =
      ApplicationDefaultTokenSource();

  /// With `FIRESTORE_TEST_TRANSPORT=webchannel` (or `webchannel-longpolling`) every client of the test run
  /// uses the web transport (REST and WebChannel, over `dart:io` HTTP) instead
  /// of gRPC. Returns whether it is in use.
  static bool useWebTransportIfRequested() {
    final String? transport = Platform.environment['FIRESTORE_TEST_TRANSPORT'];
    // `webchannel-longpolling` requests the streams in long polling mode.
    final bool longPolling = transport == 'webchannel-longpolling';
    final FirestoreTransport Function(FirestoreTransport, DatabaseInfo)?
    decorate = transportDecorator;
    if (transport != 'webchannel' && !longPolling) {
      if (decorate != null) {
        Datastore.transportOverride =
            (DatabaseInfo databaseInfo, ChannelOptionsProvider options) =>
                decorate(createTransport(databaseInfo, options), databaseInfo);
        _decorated = true;
      } else if (_decorated) {
        Datastore.transportOverride = null;
        _decorated = false;
      }
      return false;
    }
    Datastore.transportOverride =
        (DatabaseInfo databaseInfo, ChannelOptionsProvider options) {
          final FirestoreTransport web = WebChannelTransport(
            IoWebHttpClient(),
            DatabaseInfo(
              databaseInfo.databaseId,
              databaseInfo.persistenceKey,
              databaseInfo.host,
              port: databaseInfo.port,
              sslEnabled: databaseInfo.sslEnabled,
              forceLongPolling: longPolling,
              autoDetectLongPolling:
                  !longPolling && databaseInfo.autoDetectLongPolling,
              longPollingOptions: databaseInfo.longPollingOptions,
            ),
            options,
          );
          return decorate == null ? web : decorate(web, databaseInfo);
        };
    return true;
  }

  /// Wraps the transport of every client created afterwards, whatever the transport of the run is: for tests that
  /// record what goes over the wire (see `WireRecorder` of the chaos tests). Set it back to null afterwards.
  static FirestoreTransport Function(
    FirestoreTransport transport,
    DatabaseInfo databaseInfo,
  )?
  transportDecorator;

  /// Whether [useWebTransportIfRequested] installed a decorated gRPC transport, to remove it again.
  static bool _decorated = false;

  /// The emulator the low-level tests talk to: the one of
  /// `FIRESTORE_EMULATOR_HOST`, or 127.0.0.1:8080 when it is not set.
  static DatabaseInfo testEnvDatabaseInfo() {
    useWebTransportIfRequested();
    final String? emulator = emulatorHost;
    final EmulatorAddress address = emulator == null
        ? const EmulatorAddress('127.0.0.1', 8080)
        : EmulatorAddress.parse(emulator);
    return DatabaseInfo(
      DatabaseId.forProject(provider.projectId),
      'test-persistenceKey',
      address.host,
      port: address.port,
      sslEnabled: false,
    );
  }

  static Settings newTestSettings() {
    useWebTransportIfRequested();
    final String? emulator = emulatorHost;
    if (emulator == null) {
      return Settings();
    }

    return _emulatorSettings(emulator);
  }

  static Settings _emulatorSettings(String emulator) {
    final EmulatorAddress address = EmulatorAddress.parse(emulator);
    return Settings(host: address.host, port: address.port, sslEnabled: false);
  }

  /// Initializes a new Firestore instance that talks to the Enterprise edition
  /// backend, on [enterpriseDatabaseId] unless [databaseId] names another
  /// database. The backend is the emulator of `FIRESTORE_ENTERPRISE_EMULATOR_HOST`,
  /// or, when [enterpriseUsesRealProject], the real project on the production
  /// host with Application Default Credentials (as [testFirestore] does for a
  /// real project). Guard the tests that use it with
  /// [enterpriseEmulatorSkipReason].
  static Future<FirebaseFirestore> testEnterpriseFirestore([
    String? dbPath,
    String? databaseId,
  ]) {
    final String? emulator = enterpriseEmulatorHost;
    final Settings settings;
    if (emulator != null) {
      settings = _emulatorSettings(emulator);
    } else if (enterpriseUsesRealProject) {
      useWebTransportIfRequested();
      settings = Settings();
    } else {
      throw StateError(enterpriseEmulatorSkipReason!);
    }
    return testFirestoreInstance(
      enterpriseProjectId,
      InternalLogLevel.w,
      settings,
      dbPath ?? currentDatabasePath,
      databaseName: databaseId ?? enterpriseDatabaseId,
    );
  }

  /// Deletes all the documents of [enterpriseDatabaseId] from the Enterprise edition emulator. Does nothing against
  /// a real project: its database is shared and never bulk-deleted.
  static Future<void> clearEnterpriseEmulatorData() async {
    if (enterpriseUsesRealProject) {
      return;
    }
    await _clearEmulatorData(
      enterpriseEmulatorHost,
      enterpriseProjectId,
      enterpriseDatabaseId,
    );
  }

  /// Deletes all the documents from the emulator for the test project.
  static Future<void> clearEmulatorData() =>
      _clearEmulatorData(emulatorHost, provider.projectId);

  static Future<void> _clearEmulatorData(
    String? emulator,
    String projectId, [
    String databaseId = DatabaseId.defaultDatabaseId,
  ]) async {
    if (emulator == null) {
      return;
    }

    final HttpClient client = HttpClient();
    try {
      final HttpClientRequest request = await client.deleteUrl(
        Uri.parse(
          'http://$emulator/emulator/v1/projects/$projectId/databases/$databaseId/documents',
        ),
      );
      final HttpClientResponse response = await request.close();
      await response.drain<void>();
    } finally {
      client.close();
    }
  }

  /// Initializes a new Firestore instance that uses the default project, customized with the provided settings if
  /// provided.
  static Future<FirebaseFirestore> testFirestore([
    Settings? settings,
    String? dbPath,
  ]) async {
    return testFirestoreInstance(
      provider.projectId,
      InternalLogLevel.w,
      settings ?? newTestSettings(),
      dbPath ?? currentDatabasePath,
      databaseName:
          TestBackend().realDatabaseId ?? DatabaseId.defaultDatabaseId,
    );
  }

  /// Initializes a new Firestore instance that uses a non-existing default project.
  static Future<FirebaseFirestore> testAlternateFirestore() async {
    return testFirestoreInstance(
      badProjectId,
      InternalLogLevel.w,
      newTestSettings(),
      'bad/projectId/path.db',
    );
  }

  static Future<FirebaseFirestore> forTests(
    DatabaseId databaseId,
    String persistenceKey,
    CredentialsProvider provider,
    TaskScheduler scheduler,
    OpenDatabase openDatabase,
    Settings settings, {
    ConnectivityChangeDetector? connectivityDetector,
    SharedClientStateStorage? sharedClientStateStorage,
  }) async {
    final DatabaseInfo databaseInfo = DatabaseInfo(
      databaseId,
      persistenceKey,
      settings.host,
      port: settings.port,
      sslEnabled: settings.sslEnabled,
      grpcFlowControlWindow: settings.grpcFlowControlWindow,
    );

    final BehaviorSubject<bool> onNetworkConnected =
        BehaviorSubject<bool>.seeded(true);
    useWebTransportIfRequested();
    final FirestoreClient client = await FirestoreClient.initialize(
      databaseInfo,
      settings,
      provider,
      openDatabase,
      onNetworkConnected,
      scheduler,
      connectivityDetector: connectivityDetector,
      sharedClientStateStorage: sharedClientStateStorage,
    );

    return FirestoreInternal.create(databaseId, null, client, scheduler);
  }

  /// Initializes a new Firestore instance that can be used in testing. It is guaranteed to not share state with other
  /// instances returned from this call.
  ///
  /// With [fixedDbName] the instance uses exactly that database file and does not delete it, so that a later instance
  /// created with the same name sees the persisted data (restart). Use [databaseName] to address a named database.
  ///
  /// [persistenceKey] replaces the generated one (clients that share their state need the same key), and
  /// [sharedClientStateStorage] makes the client share its state with the other clients of its cache (see
  /// `FirestoreClient.start`).
  static Future<FirebaseFirestore> testFirestoreInstance(
    String projectId,
    InternalLogLevel logLevel,
    Settings settings,
    String dbPath, {
    String? fixedDbName,
    String databaseName = DatabaseId.defaultDatabaseId,
    ConnectivityChangeDetector? connectivityDetector,
    String? persistenceKey,
    SharedClientStateStorage? sharedClientStateStorage,
  }) async {
    // This unfortunately is a global setting that affects existing Firestore clients.
    Log.level = logLevel;

    final DatabaseId databaseId = DatabaseId.forDatabase(
      projectId,
      databaseName,
    );
    persistenceKey ??= 'db${firestoreStatus.length}';

    print('index: $dbIndex');
    // A name relative to build/test: DatabaseMock resolves it to a path itself.
    final String dbName = fixedDbName ?? newDatabaseName(dbPath);

    if (fixedDbName == null) {
      DatabaseMock.deleteDatabaseFiles(dbName);
      _createdDatabases.add(dbName);
    }

    final TaskScheduler scheduler = TaskScheduler('');
    // Only requests to production Firestore of an opted-in real project carry
    // a token; the emulators get none.
    final bool authenticate =
        (usesRealProject || enterpriseUsesRealProject) &&
        settings.host == TestBackend.productionHost;
    final MockCredentialsProvider credentialsProvider = MockCredentialsProvider(
      tokenSource: authenticate ? _realProjectTokens : null,
    );
    final FirebaseFirestore firestore = await forTests(
      databaseId,
      persistenceKey,
      credentialsProvider,
      scheduler,
      (
        String path, {
        int? version,
        OnConfigure? onConfigure,
        OnCreate? onCreate,
        OnVersionChange? onUpgrade,
        OnVersionChange? onDowngrade,
        OnOpen? onOpen,
      }) async {
        final DatabaseMock db = await DatabaseMock.create(
          dbName,
          version: version,
          onConfigure: onConfigure,
          onCreate: onCreate,
          onUpgrade: onUpgrade,
          onDowngrade: onDowngrade,
          onOpen: onOpen,
        );
        db.renamePath = false;
        return db;
      },
      settings,
      connectivityDetector: connectivityDetector,
      sharedClientStateStorage: sharedClientStateStorage,
    );

    firestoreStatus[firestore] = true;
    credentialsProviders[firestore] = credentialsProvider;
    if (fixedDbName == null) {
      // Also for the test files that never call [tearDown]: the name is not used again, so without this every run
      // would leave its files in build/test. The instance is shut down first (its writes may still be in flight
      // after the test body), then the files are deleted. Outside a test [tearDown] does it.
      try {
        addTearDown(() async {
          await firestore.terminate();
          if (_createdDatabases.remove(dbName)) {
            DatabaseMock.deleteDatabaseFiles(dbName);
          }
        });
      } on StateError {
        // Not inside a test or a setUpAll.
      }
    }
    return firestore;
  }

  static Future<void> tearDown() async {
    for (final FirebaseFirestore firestore in firestoreStatus.keys) {
      await firestore.terminate();
    }
    firestoreStatus.clear();
    credentialsProviders.clear();
    // The names are never used again: without this every run would leave its files in build/test.
    for (final String name in _createdDatabases) {
      DatabaseMock.deleteDatabaseFiles(name);
    }
    _createdDatabases.clear();
    // Instances that a test created through the public API are its own to terminate.
    await expectTestLeftNothingBehind();
  }

  static Future<DocumentReference> testDocument() async {
    return (await testCollection('test-collection')).doc();
  }

  static Future<DocumentReference> testDocumentWithData(
    Map<String, Object?> data,
  ) async {
    final DocumentReference docRef = await testDocument();
    await docRef.set(data);
    return docRef;
  }

  static Future<CollectionReference> testCollection([String? name]) async {
    return (await testFirestore()).collection(
      name == null ? autoId() : '$name${autoId()}',
    );
  }

  static Future<CollectionReference> testCollectionWithDocs(
    Map<String, Map<String, Object?>> docs,
  ) async {
    final CollectionReference collection = await testCollection();
    final CollectionReference writer = (await testFirestore()).collection(
      collection.id,
    );

    await writeAllDocs(writer, docs);
    return collection;
  }

  static Future<void> writeAllDocs(
    CollectionReference collection,
    Map<String, Map<String, Object?>> docs,
  ) async {
    for (final MapEntry<String, Map<String, Object?>> doc in docs.entries) {
      await collection.doc(doc.key).set(doc.value);
    }
  }

  /// Checks that the SDK's local results for [query] agree with the backend (port of the upstream
  /// `checkOnlineAndOfflineResultsMatch`). [collection] is read first to populate the cache; the order of the steps
  /// matters. When [expectedDocs] is not empty the server result must be exactly that list of ids.
  static Future<void> checkOnlineAndOfflineResultsMatch(
    Query collection,
    Query query,
    List<String> expectedDocs,
  ) async {
    // 1- Pre-populate the cache with the entire collection.
    await collection.get(GetOptions(source: Source.server));
    // 2- Query the cache with a full collection scan.
    final QuerySnapshot fromCacheFullScan = await query.get(
      GetOptions(source: Source.cache),
    );
    // 3- Query the backend.
    final QuerySnapshot fromServer = await query.get(
      GetOptions(source: Source.server),
    );
    // 4- Query the cache using the remote keys of the query.
    final QuerySnapshot fromCacheRemoteKeys = await query.get(
      GetOptions(source: Source.cache),
    );

    expect(
      querySnapshotToIds(fromCacheFullScan),
      querySnapshotToIds(fromServer),
    );
    expect(
      querySnapshotToIds(fromCacheRemoteKeys),
      querySnapshotToIds(fromServer),
    );
    if (expectedDocs.isNotEmpty) {
      expect(querySnapshotToIds(fromServer), expectedDocs);
    }
  }

  /// Port of the upstream `assertSDKQueryResultsConsistentWithBackend`: the cache round trip, then a listener must
  /// first raise the cached and then the server snapshot, both with [expectedDocIds] and the data of [allData].
  static Future<void> assertSDKQueryResultsConsistentWithBackend(
    Query collection,
    Query query,
    Map<String, Map<String, Object?>> allData,
    List<String> expectedDocIds,
  ) async {
    // Check the cache round trip first so that the listener below can not return partial results of a previous call.
    await checkOnlineAndOfflineResultsMatch(collection, query, expectedDocIds);

    final List<QuerySnapshot> snapshots = <QuerySnapshot>[];
    final Completer<void> done = Completer<void>();
    final StreamSubscription<QuerySnapshot> registration = query
        .snapshots(includeMetadataChanges: true)
        .listen((QuerySnapshot snapshot) {
          snapshots.add(snapshot);
          if (snapshots.length == 2 && !done.isCompleted) {
            done.complete();
          }
        }, onError: done.completeError);
    try {
      await done.future.timeout(const Duration(seconds: 20));
    } finally {
      await registration.cancel();
    }

    void verifySnapshot(QuerySnapshot snapshot) {
      expect(querySnapshotToIds(snapshot), expectedDocIds);
      for (final DocumentSnapshot doc in snapshot) {
        expect(doc.data(), allData[doc.id]);
      }
    }

    expect(snapshots[0].metadata.isFromCache, isTrue);
    verifySnapshot(snapshots[0]);
    expect(snapshots[1].metadata.isFromCache, isFalse);
    verifySnapshot(snapshots[1]);
  }

  static Future<void> waitForOnlineSnapshot(DocumentReference doc) {
    return doc
        .snapshots(includeMetadataChanges: true)
        .where((DocumentSnapshot value) => !value.metadata.isFromCache)
        .first;
  }

  /// The first snapshot of [doc] that is not from the cache, waited for at most [timeout]: the read that confirms
  /// what the backend holds after an offline phase, in a test whose subject is not that read.
  ///
  /// Instead of a `get(GetOptions(source: Source.server))`, which fails with `unavailable` if the client is offline
  /// when it is asked. The Firestore emulator (v1.22.0) sometimes answers a request of a new WebChannel session with
  /// HTTP 400 "Unknown SID"; seen on the web transports in CI (writes_chaos_test,
  /// merge_unsent_writes_sequences_test, property_mutation_test). After that one failure the client goes offline,
  /// as the JS SDK does, and reconnects on its own after a backoff. This helper waits for that reconnection; it does
  /// not retry. The chaos oracle has the same problem and retries its read instead (ChaosEnv.serverDocs).
  ///
  /// The bound is wide: on a busy emulator over long polling a listener took up to 20 s to be in sync, and a
  /// `Source.server` get, which this replaces, waits without a bound while the client is online. The listener is
  /// cancelled when the snapshot comes, on an error and on the timeout.
  static Future<DocumentSnapshot<T>> serverSnapshot<T>(
    DocumentReference<T> doc, {
    Duration timeout = const Duration(seconds: 60),
  }) async {
    final Completer<DocumentSnapshot<T>> found =
        Completer<DocumentSnapshot<T>>();
    final StreamSubscription<DocumentSnapshot<T>> subscription = doc
        .snapshots(includeMetadataChanges: true)
        .listen(
          (DocumentSnapshot<T> s) {
            if (!s.metadata.isFromCache && !found.isCompleted) {
              found.complete(s);
            }
          },
          onError: (Object e, StackTrace st) {
            if (!found.isCompleted) {
              found.completeError(e, st);
            }
          },
          onDone: () {
            if (!found.isCompleted) {
              found.completeError(StateError('No snapshot from the server'));
            }
          },
        );
    try {
      return await found.future.timeout(timeout);
    } finally {
      await subscription.cancel();
    }
  }

  static List<Map<String, Object?>> querySnapshotToValues(
    QuerySnapshot querySnapshot,
  ) {
    final List<Map<String, Object?>> res = <Map<String, Object?>>[];
    for (final DocumentSnapshot doc in querySnapshot) {
      res.add(doc.data()!);
    }
    return res;
  }

  static List<String> querySnapshotToIds(QuerySnapshot querySnapshot) {
    final List<String> res = <String>[];
    for (final DocumentSnapshot doc in querySnapshot) {
      res.add(doc.id);
    }
    return res;
  }

  static Future<void> disableNetwork(FirebaseFirestore firestore) async {
    if (firestoreStatus[firestore] ?? false) {
      await firestore.disableNetwork();
      firestoreStatus[firestore] = false;
    }
  }

  static Future<void> enableNetwork(FirebaseFirestore firestore) async {
    if (!(firestoreStatus[firestore] ?? false)) {
      await firestore.enableNetwork();
      // Wait for the client to connect.
      await firestore.collection('unknown').doc().delete();
      firestoreStatus[firestore] = true;
    }
  }

  static bool isNetworkEnabled(FirebaseFirestore firestore) {
    return firestoreStatus[firestore] ?? false;
  }

  static Map<String, Object?> toDataMap(QuerySnapshot qrySnap) {
    final Map<String, Object?> result = <String, Object>{};
    for (final DocumentSnapshot docSnap in qrySnap.docs) {
      result[docSnap.id] = docSnap.data();
    }
    return result;
  }
}

const double precisionErrorTolerance = 1e-10;

/// Asserts that two [double]s are equal, within some tolerated error.
///
/// {@template flutter.flutter_test.moreOrLessEquals.epsilon}
/// Two values are considered equal if the difference between them is within
/// [precisionErrorTolerance] of the larger one. This is an arbitrary value
/// which can be adjusted using the `epsilon` argument. This matcher is intended
/// to compare floating point numbers that are the result of different sequences
/// of operations, such that they may have accumulated slightly different
/// errors.
/// {@endtemplate}
///
/// See also:
///
///  * [closeTo], which is identical except that the epsilon argument is
///    required and not named.
///  * [inInclusiveRange], which matches if the argument is in a specified
///    range.
///  * `rectMoreOrLessEquals` and `offsetMoreOrLessEquals`, which do something
///    similar but for `Rect`s and `Offset`s respectively.
Matcher moreOrLessEquals(
  double value, {
  double epsilon = precisionErrorTolerance,
}) {
  return _MoreOrLessEquals(value, epsilon);
}

class _MoreOrLessEquals extends Matcher {
  const _MoreOrLessEquals(this.value, this.epsilon) : assert(epsilon >= 0);

  final double value;
  final double epsilon;

  @override
  bool matches(dynamic object, Map<dynamic, dynamic> matchState) {
    if (object is! double) {
      return false;
    }
    if (object == value) {
      return true;
    }
    final double test = object;
    return (test - value).abs() <= epsilon;
  }

  @override
  Description describe(Description description) =>
      description.add('$value (±$epsilon)');

  @override
  Description describeMismatch(
    dynamic item,
    Description mismatchDescription,
    Map<dynamic, dynamic> matchState,
    bool verbose,
  ) {
    return super.describeMismatch(
      item,
      mismatchDescription,
      matchState,
      verbose,
    )..add('$item is not in the range of $value (±$epsilon).');
  }
}

/// A credentials provider that lets a test change the current user.
class MockCredentialsProvider extends CredentialsProvider {
  // ignore: close_sinks
  final BehaviorSubject<User> _onChange = BehaviorSubject<User>.seeded(
    User.unauthenticated,
  );

  MockCredentialsProvider({this.tokenSource});

  /// Where the tokens come from, or null for unauthenticated requests (the
  /// emulators).
  final ApplicationDefaultTokenSource? tokenSource;

  @override
  Future<String?> get token =>
      tokenSource?.token ?? Future<String?>.value(null);

  @override
  void invalidateToken() => tokenSource?.invalidate();

  @override
  Stream<User> get onChange => _onChange;

  void changeUserTo(User user) => _onChange.add(user);
}
