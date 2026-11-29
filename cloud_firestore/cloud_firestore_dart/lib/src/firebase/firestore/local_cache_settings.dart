// Copyright 2023 Google LLC (behaviour ported from the Android SDK)
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//      http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import 'package:cloud_firestore_dart/src/firebase/firestore/firestore_error.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/firestore_settings.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/indexeddb/indexeddb_persistence.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/keyvalue/cache_store.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/keyvalue/key_value_persistence.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/shared_client_state_storage.dart';

/// Configures the local cache of a Firestore instance, see
/// [Settings.cacheSettings]. The implementations are
/// [PersistentCacheSettings], [MemoryCacheSettings], [KeyValueCacheSettings] and, on the web,
/// [IndexedDbCacheSettings].
///
/// The cache holds the documents that listeners and reads received and the writes that the backend has not
/// acknowledged yet; reads and listeners use it while the client is offline. This is the `localCache` setting of
/// the JS SDK (`persistentLocalCache()` and `memoryLocalCache()`).
///
/// ```dart
/// final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
///   app: app,
///   openDatabase: openDatabase, // needed for a persistent cache
///   settings: Settings(cacheSettings: PersistentCacheSettings()),
/// );
/// ```
sealed class LocalCacheSettings {
  const LocalCacheSettings();
}

/// Configures a cache stored on disk (the default). The on disk cache is
/// garbage collected once it exceeds [sizeBytes].
///
/// The cache is stored in the SQLite database that the `openDatabase` function of `FirebaseFirestore.instanceFor` opens
/// (a file on the VM, IndexedDB or OPFS on the web). Without that function the instance falls back to a memory
/// cache. The data and the pending writes survive a restart of the program.
///
/// ```dart
/// final Settings settings = Settings(
///   cacheSettings: PersistentCacheSettings(
///     sizeBytes: Settings.cacheSizeUnlimited,
///   ),
/// );
/// ```
final class PersistentCacheSettings extends LocalCacheSettings {
  /// [sizeBytes] is an approximate cache size threshold: if the cache grows
  /// beyond it, Firestore starts removing data that has not been recently used.
  /// Use [Settings.cacheSizeUnlimited] to disable the collection. The
  /// minimum is 1 MB, an [ArgumentError] is thrown otherwise.
  ///
  /// [indexAutoCreation] and [indexBackfill] configure the persistent cache
  /// indexes; the defaults are the behaviour of the official SDKs.
  /// [mergeUnsentWrites] is an opt-in extension that differs from the official SDKs, off by default, see
  /// [mergeUnsentWrites].
  PersistentCacheSettings({
    this.sizeBytes = Settings.defaultCacheSizeBytes,
    this.indexAutoCreation = false,
    IndexBackfillSettings? indexBackfill,
    this.mergeUnsentWrites = false,
  }) : indexBackfill = indexBackfill ?? IndexBackfillSettings() {
    if (sizeBytes != Settings.cacheSizeUnlimited &&
        sizeBytes < Settings.minimumCacheBytes) {
      throw ArgumentError(
        'Cache size must be set to at least ${Settings.minimumCacheBytes} bytes',
      );
    }
  }

  /// The cache size threshold, in bytes.
  final int sizeBytes;

  /// Whether the automatic creation of persistent cache indexes is on from the
  /// start of the instance, as if `PersistentCacheIndexManager.enableIndexAutoCreation`
  /// had been called before the first query. Defaults to false.
  ///
  /// The official SDKs have no such setting (there automatic creation is off
  /// after every start until the app turns it on); this one is specific to
  /// this package. `PersistentCacheIndexManager.disableIndexAutoCreation` still
  /// turns it off until the next start.
  final bool indexAutoCreation;

  /// How fast the persistent cache indexes are filled in the background. The
  /// default is the fixed rate of the official SDKs.
  final IndexBackfillSettings indexBackfill;

  /// **Not in the official SDKs: a supported opt-in extension that differs from them in what the backend sees (see
  /// "What the app gives up" below).** Whether a write to a document whose previous write is still pending and was not
  /// sent yet replaces that write with one merged write, instead of queuing a second one. Off by default; when off
  /// nothing changes.
  ///
  /// This keeps the queue of pending writes short for an app that stays offline for a long time and edits the same
  /// documents again and again: about one pending write per document instead of one per edit, so a smaller cache, a
  /// shorter reconnect and fewer billed writes. The documents on the backend end up the same as when every write is
  /// sent, as long as the backend would have accepted each of them.
  ///
  /// A write is merged only when all of these hold:
  ///
  /// * It is a single write (`set`, `update` or `delete`, or a `WriteBatch` with one write), and the newest pending
  ///   write of its document is also a batch with one write. Batches with several writes are atomic and are never
  ///   merged into, nor merged.
  /// * That pending write was never handed to the network layer in this session (in particular it is not in flight,
  ///   and the up to 10 writes queued for the write stream are left alone). Writes queued while the network is enabled
  ///   but the device is offline are handed out ahead of time, so the first few writes of an offline period stay
  ///   separate.
  /// * No other client uses the cache: with a persistent cache, no other client refreshed its row in the cache within
  ///   the last 30 minutes (unless the database is an `ExclusiveDatabase`); clients that share their state are never
  ///   merged.
  /// * The two writes combine in one of these ways (other combinations stay queued as two writes):
  ///   * The new write is a `set` without merge (also one with `serverTimestamp`, but not one with `increment`,
  ///     `arrayUnion` or `arrayRemove`, which the local view computes from the value before the write) or a
  ///     `delete`: it replaces the pending write, whatever that was. The result of such a write does not depend on
  ///     the document before it.
  ///   * The new write is an `update` or a `set` with merge, and the pending write is:
  ///     * a `set` (with no transforms but `serverTimestamp`): one `set` of the pending value with the new fields
  ///       applied;
  ///     * an `update` or a `set` with merge: one write of the fields of both (the paths of both masks, with the values
  ///       after both), with the precondition of the pending write; only when the pending write has no precondition (a
  ///       `set` with merge) or both are `update`s (if the first one fails on a missing document, so does the second);
  ///     * a `delete`, and the new write is a `set` with merge: one `set` of the new fields.
  ///
  ///     Their transforms (`serverTimestamp`, `increment`, `arrayUnion`, `arrayRemove`) combine field by field:
  ///     * a transform of the pending write on a field that the new write writes, deletes or sets to `serverTimestamp`
  ///       is dropped (the later write wins); a `serverTimestamp` of the new write stays;
  ///     * two `arrayUnion`s of the same field become one `arrayUnion` of the elements of both, in order and without
  ///       repeating an element; two `arrayRemove`s become one `arrayRemove` of the elements of both;
  ///     * an `increment` of the new write on a field whose value before it is known (one the pending write set, or
  ///       any field when the pending write is a `set` or a `delete`) is written as its result, when both numbers are
  ///       integers (within +-2^53) or both are doubles;
  ///     * after an `update` or a `set` with merge, a transform on a field that overlaps nothing the other write
  ///       writes, deletes or transforms (no field equal to it, inside it or containing it) stays as it is, and so does
  ///       a transform of the new write on a field it writes itself.
  ///
  ///     Anything else stays queued as two writes, in particular an `increment` after an `increment` of the same
  ///     field: the backend adds the two numbers one at a time, and a field that holds a double can round differently
  ///     when the two are added first. Also an `arrayUnion` after an `arrayRemove` of the same field (or the reverse),
  ///     an `arrayUnion` or `arrayRemove` of the new write after a `set` or a `delete`, a pending `set` with
  ///     `increment` or array transforms, an `update` that deletes a nested field at or above a `serverTimestamp` of a
  ///     pending `set`, and any other overlap of a transform with a field of the other write. `minimum` and `maximum`
  ///     combine only as the first and last rules above say (overwritten, or on a field the other write leaves alone).
  ///
  ///   The local view of the merged write is the same as with two writes (the documents, their pending-writes flag,
  ///   query results, and the value under a pending `serverTimestamp` with `ServerTimestampBehavior.previous`),
  ///   except for a `serverTimestamp` of the pending write that stays: until the backend confirms it, its estimate is
  ///   the time of the newer write.
  ///
  /// The merged write takes the place of the newer write in the queue: writes to other documents queued in between
  /// now reach the backend before the earlier state of this document, which never reaches it at all. The future of
  /// every merged write completes, or fails, with the merged write, and `waitForPendingWrites` waits for it.
  ///
  /// Writes that are already queued when an instance starts with the setting on (queued in an earlier session, or
  /// with the setting off) are merged once, at start, by the same rules and on the same conditions: each write is
  /// merged into the pending write of its document as if it had just been made, in the order of the queue, so the
  /// queue becomes the one the setting would have built from the same writes. This runs in transactions of 500
  /// writes queued as operations of the instance, so reads and writes of the app run between them; no write is sent
  /// to the backend until it is done. A write made meanwhile is merged when the merge of the queue reaches it. The
  /// progress is saved with each transaction: a merge that is stopped (the app is closed, the process is killed)
  /// resumes where it was at the next start, and a queue that was merged is not read again. It does not run while
  /// another client uses the cache, and the queue of a user who signs in later is merged when they sign in. After the
  /// process was killed, the row of the killed client in a SQLite cache counts as another client for up to 30 minutes
  /// (not with an `ExclusiveDatabase`, such as the web openers): until then neither merge runs, and writes queue as
  /// with the setting off.
  ///
  /// What the app gives up:
  ///
  /// * Security rules and Cloud Functions triggers see one write instead of several, and never the intermediate
  ///   states. Rules that check a transition (`request.resource` against `resource`) see the transition from the
  ///   first state to the last.
  /// * A rejection rejects all the merged writes: the future of each of them fails with the same error.
  /// * Writes to other documents in between no longer see this document in its intermediate state, for example a
  ///   rule that reads it with `get()`. Do not enable this when rules or functions depend on the order of writes
  ///   across documents.
  /// * The precondition of a write that is replaced by a `set` or a `delete` is not checked: an `update` of a
  ///   missing document that is followed by a `set` succeeds instead of failing.
  final bool mergeUnsentWrites;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PersistentCacheSettings &&
          sizeBytes == other.sizeBytes &&
          indexAutoCreation == other.indexAutoCreation &&
          indexBackfill == other.indexBackfill &&
          mergeUnsentWrites == other.mergeUnsentWrites;

  @override
  int get hashCode => Object.hash(
    sizeBytes,
    indexAutoCreation,
    indexBackfill,
    mergeUnsentWrites,
  );

  @override
  String toString() =>
      'PersistentCacheSettings{sizeBytes=$sizeBytes, '
      'indexAutoCreation=$indexAutoCreation, indexBackfill=$indexBackfill'
      '${mergeUnsentWrites ? ', mergeUnsentWrites=true' : ''}}';
}

/// The rate at which the persistent cache indexes are filled in the
/// background, see [PersistentCacheSettings.indexBackfill].
///
/// The fill runs on the queue of the instance: while a run lasts, the other
/// operations of the instance wait. A run costs about 50 to 200 microseconds
/// per document on a cache without many pending writes (more with many
/// pending writes in the collection), so [documentsPerRun] sets how long the
/// instance can be blocked, and [documentsPerRun] / [interval] how fast a new
/// index is complete: with the defaults, an index on 10,000 cached documents
/// takes about 200 minutes of running time.
///
/// The official SDKs have a fixed rate (the defaults below); this setting is
/// specific to this package. To fill the indexes at once, for example while a
/// loading screen is shown, see `PersistentCacheIndexManager.fillIndexes`.
///
/// ```dart
/// final Settings settings = Settings(
///   cacheSettings: PersistentCacheSettings(
///     indexAutoCreation: true,
///     indexBackfill: IndexBackfillSettings(
///       documentsPerRun: 200,
///       interval: Duration(seconds: 10),
///     ),
///   ),
/// );
/// ```
final class IndexBackfillSettings {
  /// Throws an [ArgumentError] when [documentsPerRun] is not between 1 and
  /// [maxDocumentsPerRun], when [interval] is shorter than [minInterval] or
  /// longer than [maxDelay], or when [initialDelay] is negative or longer than
  /// [maxDelay].
  IndexBackfillSettings({
    this.documentsPerRun = defaultDocumentsPerRun,
    this.interval = defaultInterval,
    this.initialDelay = defaultInitialDelay,
  }) {
    if (documentsPerRun < 1 || documentsPerRun > maxDocumentsPerRun) {
      throw ArgumentError.value(
        documentsPerRun,
        'documentsPerRun',
        'must be between 1 and $maxDocumentsPerRun',
      );
    }
    if (interval < minInterval || interval > maxDelay) {
      throw ArgumentError.value(
        interval,
        'interval',
        'must be between $minInterval and $maxDelay',
      );
    }
    if (initialDelay < Duration.zero || initialDelay > maxDelay) {
      throw ArgumentError.value(
        initialDelay,
        'initialDelay',
        'must be between ${Duration.zero} and $maxDelay',
      );
    }
  }

  /// The number of documents of the official SDKs, 50.
  static const int defaultDocumentsPerRun = 50;

  /// The delay between two runs in the official SDKs, one minute.
  static const Duration defaultInterval = Duration(minutes: 1);

  /// The delay before the first run in the official SDKs, 15 seconds.
  static const Duration defaultInitialDelay = Duration(seconds: 15);

  /// The largest [documentsPerRun], 1,000: a run of that size blocks the
  /// instance for about 50 to 200 ms on a cache without many pending writes.
  static const int maxDocumentsPerRun = 1000;

  /// The shortest [interval], one second.
  static const Duration minInterval = Duration(seconds: 1);

  /// The longest [interval] and [initialDelay], one day.
  static const Duration maxDelay = Duration(days: 1);

  /// The maximum number of documents that one run indexes, over all
  /// collections. Defaults to 50.
  final int documentsPerRun;

  /// The delay between the end of a run and the start of the next one.
  /// Defaults to one minute.
  final Duration interval;

  /// The delay between the start of the instance and the first run. Defaults
  /// to 15 seconds.
  final Duration initialDelay;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is IndexBackfillSettings &&
          documentsPerRun == other.documentsPerRun &&
          interval == other.interval &&
          initialDelay == other.initialDelay;

  @override
  int get hashCode => Object.hash(documentsPerRun, interval, initialDelay);

  @override
  String toString() =>
      'IndexBackfillSettings{documentsPerRun=$documentsPerRun, '
      'interval=$interval, initialDelay=$initialDelay}';
}

/// Configures a cache stored in IndexedDB in the format of the official Firebase JS SDK, on the web, without SQLite
/// (no `sqlite3.wasm` to download, no `openDatabase` function).
///
/// The cache is the IndexedDB database the JS SDK's `persistentLocalCache()` uses for the same app and database,
/// `firestore/<app name>/<project id>[.<database id>]/main` (the app name is `[DEFAULT]` for the default app), at the
/// JS SDK's schema version 18, with its stores, keys and rows. A web app that used the JS SDK with a persistent cache
/// keeps its pending writes, cached documents, targets, cache indexes and loaded bundles when it switches to this SDK
/// on the same browser profile, and the JS SDK can open a cache this SDK wrote. A database of another schema version
/// is refused and left as it is: open the app once with a current JS SDK to migrate an older one. A new schema version
/// of the JS SDK needs a new release of this package.
///
/// Garbage collection runs as with [PersistentCacheSettings], on the JS SDK's sequence numbers and size accounting
/// ([sizeBytes]). Cache indexes ([indexAutoCreation], `PersistentCacheIndexManager`) are stored with the JS SDK's
/// encoding, so that indexes either SDK built serve the other.
///
/// One tab at a time, unless [multiTab] is set: the tab takes the JS SDK's primary lease as a JS tab with `persistentSingleTabManager` does, and
/// the instance fails to start (every operation fails with [FirestoreErrorCode.failedPrecondition]) while another
/// client (a tab of this SDK or of the JS SDK) holds a valid lease (refreshed less than 5 s ago, by a tab that did not
/// close). A JS tab that starts while this one holds the lease fails the same way. When the tab was in the background
/// long enough for its lease to lapse and another client took the cache over meanwhile, the instance terminates at its
/// next transaction or lease refresh, without writing: its query listeners get a
/// [FirestoreErrorCode.failedPrecondition] error that says it lost the primary lease, and every later call throws it.
/// The two SDKs can use the cache one after the other, not at the same time.
///
/// The engine is in its own library, so that apps that do not use it do not carry its code: create the settings with
/// `indexedDbCacheSettings()` of `package:cloud_firestore_dart/indexeddb_cache.dart` (it throws an [UnsupportedError]
/// on other platforms than the web).
///
/// ```dart
/// import 'package:cloud_firestore_dart/indexeddb_cache.dart';
///
/// final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
///   app: app,
///   settings: Settings(cacheSettings: indexedDbCacheSettings()),
/// );
/// ```
///
/// NOT IN THE OFFICIAL SDKS: the JS SDK always stores its persistent cache this way (`persistentLocalCache`); this SDK
/// stores it in SQLite by default ([PersistentCacheSettings]).
final class IndexedDbCacheSettings extends LocalCacheSettings {
  /// See `indexedDbCacheSettings` of `package:cloud_firestore_dart/indexeddb_cache.dart`, which creates these settings.
  IndexedDbCacheSettings._(
    this._createPersistence, {
    required this.sizeBytes,
    required this.indexAutoCreation,
    required this.indexBackfill,
    required this.mergeUnsentWrites,
    required this.multiTab,
    required SharedClientStateStorage? Function()
    createSharedClientStateStorage,
  }) : _createSharedClientStateStorage = createSharedClientStateStorage {
    if (!_isWeb) {
      throw UnsupportedError(
        'IndexedDbCacheSettings select a cache in IndexedDB, which only exists on the web. Use '
        'PersistentCacheSettings (SQLite) or MemoryCacheSettings on this platform.',
      );
    }
    if (sizeBytes != Settings.cacheSizeUnlimited &&
        sizeBytes < Settings.minimumCacheBytes) {
      throw ArgumentError(
        'Cache size must be set to at least ${Settings.minimumCacheBytes} bytes',
      );
    }
  }

  /// Creates the engine's persistence: given by the entry library of the engine, so that the core does not import it.
  final IndexedDbPersistenceFactory _createPersistence;

  static const bool _isWeb = bool.fromEnvironment('dart.library.js_interop');

  /// The cache size threshold, in bytes.
  final int sizeBytes;

  /// See [PersistentCacheSettings.indexAutoCreation].
  final bool indexAutoCreation;

  /// See [PersistentCacheSettings.indexBackfill].
  final IndexBackfillSettings indexBackfill;

  /// See [PersistentCacheSettings.mergeUnsentWrites]. The merged writes are stored as the JS SDK stores its writes: a
  /// JS SDK that opens the cache afterwards sends them as they are.
  final bool mergeUnsentWrites;

  /// Whether the tabs of the app share the cache (`persistentMultipleTabManager` of the JS SDK) instead of one tab
  /// using it alone (the default). With it, one tab (the primary) uses the network for all of them; the others get its
  /// results and their online state through `window.localStorage`, and one of them takes over when the primary closes.
  /// The instance fails to start where `localStorage` is not available (a worker, or storage blocked). A one-tab client
  /// and a multi-tab client refuse each other, as in the JS SDK.
  final bool multiTab;

  /// Creates the storage the tabs share their state through, or returns null where there is none.
  final SharedClientStateStorage? Function() _createSharedClientStateStorage;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is IndexedDbCacheSettings &&
          sizeBytes == other.sizeBytes &&
          indexAutoCreation == other.indexAutoCreation &&
          indexBackfill == other.indexBackfill &&
          mergeUnsentWrites == other.mergeUnsentWrites &&
          multiTab == other.multiTab;

  @override
  int get hashCode => Object.hash(
    IndexedDbCacheSettings,
    sizeBytes,
    indexAutoCreation,
    indexBackfill,
    mergeUnsentWrites,
    multiTab,
  );

  @override
  String toString() =>
      'IndexedDbCacheSettings{sizeBytes=$sizeBytes, '
      'indexAutoCreation=$indexAutoCreation, indexBackfill=$indexBackfill'
      '${mergeUnsentWrites ? ', mergeUnsentWrites=true' : ''}'
      '${multiTab ? ', multiTab=true' : ''}}';
}

/// Configures a persistent cache in a key-value store that the app brings ([CacheStore]): an ordered store of byte
/// keys and byte values, such as a file, an embedded database or a platform store.
///
/// The stored format is versioned: a newer SDK migrates a store written by an older one, and an older SDK refuses a
/// store written by a newer one (see docs/keyvalue_cache_format.md). Limits: one instance and one client per store (no
/// primary lease, no coordination of tabs or processes), and the writes of each transaction are held in memory until
/// it commits. See docs/guides/custom_cache_store.md.
///
/// The SDK lays the whole cache out in the store (documents, pending writes, targets, bundles, the garbage collector's
/// sequence numbers) in a format of its own, with a schema version. The data and the pending writes survive a restart
/// of the program as long as the store keeps them. The store is opened when the instance starts and closed when it is
/// terminated; it holds the cache of one instance (one database) at a time.
///
/// Garbage collection runs as with [PersistentCacheSettings] once the documents take more than [sizeBytes], and the
/// persistent cache indexes work as there ([indexAutoCreation], [indexBackfill], `PersistentCacheIndexManager`). Only
/// one client uses the cache: it is always the primary client.
///
/// The cache is in its own library, so that apps that do not use it do not carry its code: create the settings with
/// `keyValueCacheSettings()` of `package:cloud_firestore_dart/cache_store.dart`.
///
/// ```dart
/// import 'package:cloud_firestore_dart/cache_store.dart';
///
/// final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
///   app: app,
///   settings: Settings(cacheSettings: keyValueCacheSettings(store: myStore)),
/// );
/// ```
///
/// NOT IN THE OFFICIAL SDKS.
final class KeyValueCacheSettings extends LocalCacheSettings {
  /// See `keyValueCacheSettings` of `package:cloud_firestore_dart/cache_store.dart`, which creates these settings.
  KeyValueCacheSettings._(
    this.store,
    this._createPersistence, {
    required this.sizeBytes,
    required this.indexAutoCreation,
    required this.indexBackfill,
    required this.mergeUnsentWrites,
  }) {
    if (sizeBytes != Settings.cacheSizeUnlimited &&
        sizeBytes < Settings.minimumCacheBytes) {
      throw ArgumentError(
        'Cache size must be set to at least ${Settings.minimumCacheBytes} bytes',
      );
    }
  }

  /// The store that holds the cache.
  final CacheStore store;

  /// Creates the persistence over [store]: given by the entry library, so that the core does not import it.
  final KeyValuePersistenceFactory _createPersistence;

  /// The cache size threshold, in bytes: the size of the cached documents as the SDK writes them to the store.
  final int sizeBytes;

  /// See [PersistentCacheSettings.indexAutoCreation].
  final bool indexAutoCreation;

  /// See [PersistentCacheSettings.indexBackfill].
  final IndexBackfillSettings indexBackfill;

  /// See [PersistentCacheSettings.mergeUnsentWrites].
  final bool mergeUnsentWrites;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is KeyValueCacheSettings &&
          identical(store, other.store) &&
          sizeBytes == other.sizeBytes &&
          indexAutoCreation == other.indexAutoCreation &&
          indexBackfill == other.indexBackfill &&
          mergeUnsentWrites == other.mergeUnsentWrites;

  @override
  int get hashCode => Object.hash(
    KeyValueCacheSettings,
    identityHashCode(store),
    sizeBytes,
    indexAutoCreation,
    indexBackfill,
    mergeUnsentWrites,
  );

  @override
  String toString() =>
      'KeyValueCacheSettings{store=${store.runtimeType}, sizeBytes=$sizeBytes, '
      'indexAutoCreation=$indexAutoCreation, indexBackfill=$indexBackfill'
      '${mergeUnsentWrites ? ', mergeUnsentWrites=true' : ''}}';
}

/// Configures an in memory cache, which is lost when the instance is shut
/// down. The memory cache is garbage collected as configured by [gcSettings].
///
/// Writes that the backend has not acknowledged when the instance is terminated are lost with it.
///
/// ```dart
/// final Settings settings = Settings(
///   cacheSettings: const MemoryCacheSettings(),
/// );
/// ```
final class MemoryCacheSettings extends LocalCacheSettings {
  /// Creates the settings, by default with eager garbage collection and without merging writes.
  const MemoryCacheSettings({
    this.gcSettings = const MemoryEagerGcSettings(),
    this.mergeUnsentWrites = false,
  });

  /// The garbage collector of the memory cache.
  final MemoryGarbageCollectorSettings gcSettings;

  /// **Not in the official SDKs: a supported opt-in extension that differs from them.** Whether a write to a document
  /// whose previous write is still pending and was not sent yet replaces that write with one merged write. Off by
  /// default. The conditions and what the app gives up are those of [PersistentCacheSettings.mergeUnsentWrites].
  final bool mergeUnsentWrites;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MemoryCacheSettings &&
          gcSettings == other.gcSettings &&
          mergeUnsentWrites == other.mergeUnsentWrites;

  @override
  int get hashCode => Object.hash(gcSettings, mergeUnsentWrites);

  @override
  String toString() =>
      'MemoryCacheSettings{gcSettings=$gcSettings'
      '${mergeUnsentWrites ? ', mergeUnsentWrites=true' : ''}}';
}

/// Configures the garbage collector of a [MemoryCacheSettings]: [MemoryEagerGcSettings] (the default) or
/// [MemoryLruGcSettings].
sealed class MemoryGarbageCollectorSettings {
  const MemoryGarbageCollectorSettings();
}

/// Eager garbage collection: documents that are no longer needed by any
/// listener or pending write are removed from the memory cache immediately.
final class MemoryEagerGcSettings extends MemoryGarbageCollectorSettings {
  /// Creates the settings; eager collection has no options.
  const MemoryEagerGcSettings();

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is MemoryEagerGcSettings;

  @override
  int get hashCode => (MemoryEagerGcSettings).hashCode;

  @override
  String toString() => 'MemoryEagerGcSettings{}';
}

/// Least recently used garbage collection: the memory cache is collected once
/// it exceeds [sizeBytes], starting with the least recently used data.
///
/// Unlike eager collection, documents stay in the cache after their last listener stopped, so a later read or
/// listener can be answered from the cache while offline.
///
/// ```dart
/// final Settings settings = Settings(
///   cacheSettings: MemoryCacheSettings(
///     gcSettings: MemoryLruGcSettings(sizeBytes: 10 * 1024 * 1024),
///   ),
/// );
/// ```
final class MemoryLruGcSettings extends MemoryGarbageCollectorSettings {
  /// [sizeBytes] is an approximate threshold, see
  /// [PersistentCacheSettings.sizeBytes] for the accepted values.
  MemoryLruGcSettings({this.sizeBytes = Settings.defaultCacheSizeBytes}) {
    if (sizeBytes != Settings.cacheSizeUnlimited &&
        sizeBytes < Settings.minimumCacheBytes) {
      throw ArgumentError(
        'Cache size must be set to at least ${Settings.minimumCacheBytes} bytes',
      );
    }
  }

  /// The cache size threshold, in bytes.
  final int sizeBytes;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MemoryLruGcSettings && sizeBytes == other.sizeBytes;

  @override
  int get hashCode => sizeBytes.hashCode;

  @override
  String toString() => 'MemoryLruGcSettings{sizeBytes=$sizeBytes}';
}

/// Creates [IndexedDbCacheSettings] for the entry library of the engine, and gives the client its persistence factory.
/// Not exported by the public libraries.
extension IndexedDbCacheSettingsInternal on IndexedDbCacheSettings {
  /// Called by `indexedDbCacheSettings` with the web factory; a null [indexBackfill] becomes the default
  /// [IndexBackfillSettings].
  static IndexedDbCacheSettings create(
    IndexedDbPersistenceFactory createPersistence, {
    required int sizeBytes,
    required bool indexAutoCreation,
    required IndexBackfillSettings? indexBackfill,
    required bool mergeUnsentWrites,
    required bool multiTab,
    required SharedClientStateStorage? Function()
    createSharedClientStateStorage,
  }) => IndexedDbCacheSettings._(
    createPersistence,
    sizeBytes: sizeBytes,
    indexAutoCreation: indexAutoCreation,
    indexBackfill: indexBackfill ?? IndexBackfillSettings(),
    mergeUnsentWrites: mergeUnsentWrites,
    multiTab: multiTab,
    createSharedClientStateStorage: createSharedClientStateStorage,
  );

  /// The factory the client calls when it starts, with the instance's persistence key, database id, serializer,
  /// cache size and [multiTab].
  IndexedDbPersistenceFactory get createPersistence => _createPersistence;

  /// The storage of the tabs of this origin ([multiTab]), or null where there is none.
  SharedClientStateStorage? createSharedClientStateStorage() =>
      _createSharedClientStateStorage();
}

/// Creates [KeyValueCacheSettings] for the entry library of the key-value cache, and gives the client its persistence
/// factory. Not exported by the public libraries.
extension KeyValueCacheSettingsInternal on KeyValueCacheSettings {
  /// Called by `keyValueCacheSettings` with the [store] it was given; a null [indexBackfill] becomes the default
  /// [IndexBackfillSettings].
  static KeyValueCacheSettings create(
    CacheStore store,
    KeyValuePersistenceFactory createPersistence, {
    required int sizeBytes,
    required bool indexAutoCreation,
    required IndexBackfillSettings? indexBackfill,
    required bool mergeUnsentWrites,
  }) => KeyValueCacheSettings._(
    store,
    createPersistence,
    sizeBytes: sizeBytes,
    indexAutoCreation: indexAutoCreation,
    indexBackfill: indexBackfill ?? IndexBackfillSettings(),
    mergeUnsentWrites: mergeUnsentWrites,
  );

  /// The factory the client calls when it starts, with the instance's database id, serializer and cache size.
  KeyValuePersistenceFactory get createPersistence => _createPersistence;
}
