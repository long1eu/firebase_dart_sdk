import 'package:cloud_firestore_dart/src/firebase/firestore/firestore_error.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/local_serializer.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/lru_garbage_collector.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/database_id.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/persistance/persistence.dart';

/// A persistence that stores the cache in IndexedDB in the format of the official Firebase JS SDK (schema version 18,
/// database `firestore/<app>/<project>[.<database>]/main`), selected with `IndexedDbCacheSettings`. Web only: the
/// implementation is in `web/indexeddb_persistence_web.dart`, and `createIndexedDbPersistence` of
/// `indexeddb_persistence_platform.dart` makes one.
///
/// Stored: the mutation queue, the remote documents, the overlays, the targets, the globals, the collection parents,
/// the field indexes (configuration, states and entries, in the JS SDK's index value encoding), bundles and named
/// queries; garbage collection runs on the JS SDK's sequence numbers and size accounting. One tab at a time: it takes
/// the JS SDK's primary lease as a JS tab without tab synchronization does, and refuses to start while another client
/// (a JS tab or another tab of this SDK) holds a valid lease.
///
/// NOT IN THE OFFICIAL SDKS: the official Android SDK has no IndexedDB engine; this one shares its format with the JS
/// SDK's `IndexedDbPersistence`, so that an app can switch between the two on the same browser profile.
/// Creates the IndexedDB persistence of the app [persistenceKey] (its name) and [databaseId]: the seam between the core
/// of the SDK and the engine, which only `package:cloud_firestore_dart/indexeddb_cache.dart` imports, so that an app
/// that does not use the engine does not carry its code.
typedef IndexedDbPersistenceFactory =
    IndexedDbPersistence Function({
      required String persistenceKey,
      required DatabaseId databaseId,
      required LocalSerializer serializer,
      required LruGarbageCollectorParams lruParams,
      bool multiTab,
    });

/// The persistence of a cache stored in the IndexedDB database of the JS SDK (same schema, so the two SDKs can share
/// it).
/// It is implemented in `web/`, where the IndexedDB calls are.
abstract class IndexedDbPersistence extends Persistence {
  /// The name of the IndexedDB database.
  String get databaseName;

  /// The id of this client in the `owner` and `clientMetadata` stores.
  String get clientId;

  /// Whether this client holds the primary lease of the database. A single tab holds it from [start] on, unless
  /// another client takes it over (a JS tab with `forceOwnership`).
  bool get isPrimary;

  /// Called (once) when this client can not go on with the database: another client deleted or upgraded it while this
  /// one had it open, or took the primary lease over. The client terminates, with [terminationCause] as the error of
  /// its listeners and of every later operation.
  void Function()? databaseClearedListener;

  /// Why this persistence stopped for good (the error of [databaseClearedListener]), or null while it runs.
  FirestoreException? get terminationCause;

  /// Refreshes the row of this client in `clientMetadata` and extends the primary lease, as the JS SDK does every 4 s.
  Future<void> refreshClientMetadata();

  /// Records whether the network of this client is enabled (`networkEnabled` of its client row).
  Future<void> setNetworkEnabled({required bool enabled});

  /// The LRU garbage collector of the cache, on the JS SDK's sequence numbers.
  LruGarbageCollector get garbageCollector;

  /// Deletes the database. Only after [shutdown].
  Future<void> clearPersistence();

  /// Called with each listen sequence number this client takes, so that the other tabs of a shared cache can be told
  /// (`writeSequenceNumber` of the JS `SharedClientState`, its `sequenceNumberSyncer`).
  void Function(int sequenceNumber)? sequenceNumberListener;

  /// Records that another tab of a shared cache took [sequenceNumber]: the next one this client takes is higher
  /// (`sequenceNumberHandler` of the JS `SharedClientState`).
  void advanceListenSequenceNumber(int sequenceNumber);

  /// Called when the page of this client is hidden for good (`pagehide`), after this client was marked as closed in
  /// LocalStorage. A multi-tab client then shuts down, as a JS tab does, so that another tab takes over at once.
  void Function()? pageHideListener;

  /// Marks this client as closed in LocalStorage (the JS SDK's zombie key), so that the other tabs no longer count on
  /// its lease or its row: the start of a shutdown. [shutdown] does it too.
  void markClosing();
}
