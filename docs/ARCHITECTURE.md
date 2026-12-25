# Architecture of `cloud_firestore_dart`

For contributors. This is a map of the code, of the upstream code it was ported from, of the
tests, and of the places where the port deliberately differs from upstream. Paths without a
package are relative to `cloud_firestore/cloud_firestore_dart/`; `lib/...` below means
`lib/src/firebase/firestore/...`.

The port follows the Firebase Android SDK (`firebase-firestore/src/main/java/com/google/firebase/firestore/`,
"Android" below) class by class, and takes some later pieces from the JS SDK
(`packages/firestore/src/`, "JS" below). Behaviour is ported in Dart, not copied. It was
verified with unit tests and the Firestore emulator; against production Firestore only the
verification kit (`tool/verify_production`) was run, on a Standard edition database.

## Layers

A call goes down through these layers, and a server event comes back up through them.

The picture shows the main layers of one instance; look at how listens enter through the `EventManager`
and writes through the `SyncEngine`, and at the dashed path of transactions, which skips the cache.

![The layers of one Firestore instance: public API, FirestoreClient with its serial queue, EventManager
and SyncEngine, then the LocalStore (mutation queue, overlays, remote document cache, target cache, bundles,
cache indexes) on memory or SQLite persistence next to the RemoteStore (watch and write streams of the
Datastore, gRPC or WebChannel transport), and the backend at the bottom](images/arch/client_layers.svg)

| Layer | What it does | Dart | Upstream |
|---|---|---|---|
| Public API | `Firestore`, references, queries, snapshots, converters, value types. Parses user data into the model and converts results back. | `lib/firestore.dart`, `query.dart`, `document_reference.dart`, `document_snapshot.dart`, `user_data_converter.dart`, `snapshot_json.dart`; exported by `lib/cloud_firestore_dart.dart` | Android `FirebaseFirestore.java`, `Query.java`, `UserDataReader.java`, `UserDataWriter.java`; JS `api/snapshot.ts` for snapshot JSON |
| Client | Owns the components of one instance and the serial queue; every public operation enters here. | `lib/core/firestore_client.dart`, `core/serial_queue.dart` | Android `core/FirestoreClient.java`, `util/AsyncQueue.java` |
| Event manager and views | Fans query snapshots out to listeners; a `View` turns document changes into a `ViewSnapshot`. | `lib/core/event_manager.dart`, `core/view.dart`, `core/query_stream.dart` | Android `core/EventManager.java`, `core/View.java` |
| Sync engine | Glue between local store and remote store: listens, writes, limbo resolution, transactions, bundles. | `lib/core/sync_engine.dart`, `core/transaction_runner.dart` | Android `core/SyncEngine.java`, `core/TransactionRunner.java` |
| Local store | The cache: remote documents, mutation queue, targets, bundles, overlays. | `lib/local/local_store.dart`, `local/local_documents_view.dart` | Android `local/LocalStore.java`, `local/LocalDocumentsView.java` |
| Query engine | Runs a query against the cache, trying in this order: a persistent cache index that matches the query (merged with the documents the index does not cover yet), the previous results of the target plus the documents changed since (index-free), a collection scan. Decides when to create an index automatically. | `lib/local/default_query_engine.dart` (`QueryEngine` in `local/query_engine.dart`), `local/query_context.dart` | Android `local/QueryEngine.java` |
| Persistence | Memory and SQLite implementations of the caches; schema migrations; LRU garbage collection. | `lib/local/memory/`, `lib/local/sqlite/` (`sqlite_schema.dart`, `sqlite_persistence.dart`), `local/lru_garbage_collector.dart`; interfaces in `lib/local/persistance/` | Android `local/SQLitePersistence.java`, `local/SQLiteSchema.java`, `local/LruGarbageCollector.java` |
| Remote store | Keeps the listen and write streams in step with the local store; online state; watch change aggregation. | `lib/remote/remote_store.dart`, `remote/watch_change_aggregator.dart`, `remote/online_state_tracker.dart`, `remote/connectivity_monitor.dart` (platform connectivity hints) | Android `remote/RemoteStore.java`, `remote/WatchChangeAggregator.java`; JS `remote/remote_store.ts` for the remote target ids |
| Datastore and streams | The RPCs: the two streams with backoff and idle timeout, and the unary calls. | `lib/remote/datastore/datastore.dart`, `base_stream.dart`, `watch_stream.dart`, `write_stream.dart`, `call_release.dart` | Android `remote/Datastore.java`, `remote/AbstractStream.java`, `remote/WatchStream.java`, `remote/WriteStream.java` |
| Transport | How bytes reach the backend, behind `FirestoreTransport` (`firestore_transport.dart`). `transport_factory.dart` picks one with a conditional import. | `grpc_transport.dart` with `grpc_channel.dart` (VM, `dart:io`: gRPC on the channel of `_firebase_transport_grpc_dart`, with keepalive, the inbound message limit and the guard against reconnect loops); `web/web_channel_transport.dart` with `web/rest_client.dart`, `web/web_channel.dart` and `web/write_send_ahead.dart` (browsers, supported in Chrome: REST for unary calls, WebChannel for the streams); `web/rest_transport.dart` (Firestore Lite on the web: REST only) | Android `remote/FirestoreChannel.java`, `remote/GrpcCallProvider.java`; JS `remote/rest_connection.ts`, `platform/browser/webchannel_connection.ts` |
| Serializers | Model to proto and back, for the wire and for the cache; bundles as JSON. | `lib/remote/remote_serializer.dart`, `local/local_serializer.dart`, `bundle/bundle_serializer.dart`, `bundle/bundle_builder.dart` | Android `remote/RemoteSerializer.java`, `bundle/BundleSerializer.java`; JS `util/bundle_builder_impl.ts` |
| Model | Documents, keys, paths, mutations, field values and their ordering. | `lib/model/`, `lib/model/value/`, `lib/model/mutation/` | Android `model/` (`Values.kt` for ordering; see the deviation on the value model below) |

Also in the tree:

- **Overlays**: the local view of a document with pending writes is one stored overlay per
  document (`local/persistance/document_overlay_cache.dart`, `local/sqlite/sqlite_overlay_migration_manager.dart`),
  as Android `local/DocumentOverlayCache.java` and `local/SQLiteOverlayMigrationManager.java`.
- **Pipelines** (preview, separate library `lib/pipelines.dart`): `lib/pipeline/`. Executed by the
  server. JS `lite-api/pipeline.ts`, `api/pipeline_impl.ts`, `core/pipeline-util.ts`. A local
  evaluator for expressions and aggregates and an executor for whole pipelines are in
  `lib/pipeline/evaluation/` (Android `pipeline/evaluation/`, JS `core/pipeline_run.ts`); they are
  internal and not yet used by the client (`test/unit/firebase/firestore/pipeline/evaluation/`,
  the port of Android's realtime pipeline tests in `test/unit/firebase/firestore/pipeline/realtime/`,
  and `test/integration_enterprise/pipeline_*_property_test.dart`).
- **Firestore Lite** (separate library `lib/lite.dart`): `lib/lite/`. No cache, no
  listeners: the API classes call `Datastore` directly (`remote/datastore/unary_client.dart`,
  `TransactionClient`), over gRPC or, on the web, over `remote/datastore/web/rest_transport.dart`
  (REST without WebChannel). Both `Query` classes build and validate their internal query with
  `lib/query_builder.dart`, which depends on neither client. JS `lite-api/`. Its pipelines
  (separate library `lib/lite_pipelines.dart`, `lib/lite/pipeline.dart`) subclass the shared
  `BasePipeline`, `BasePipelineSource`, `BasePipelineResult` and `BasePipelineSnapshot` of
  `lib/pipeline/`, so the stages and their encoding exist once; only the source, the result
  references and `execute` (one `ExecutePipeline` call through `Datastore`) are Lite's.
- **Persistent cache indexes** (the client-side index engine): the index value encoding in
  `lib/index/` (Android `index/FirestoreIndexValueWriter.java`), `lib/model/field_index.dart`
  and `lib/model/target_index_matcher.dart` (Android `model/FieldIndex.java`,
  `model/TargetIndexMatcher.java`), the index manager
  `lib/local/sqlite/sqlite_index_manager.dart` (Android `local/SQLiteIndexManager.java`), the
  backfiller `lib/local/index_backfiller.dart` (Android `local/IndexBackfiller.java`), and the
  public `lib/persistent_cache_index_manager.dart`. SQLite persistence only.
- **Connectivity**: `lib/remote/connectivity_monitor.dart` selects the platform part: the
  `online` / `offline` events of the browser, or on the VM
  `remote/connectivity_change_detector.dart`, which only gives hints while a stream is failing.
- **Releasing calls**: `remote/datastore/call_release.dart` (`CallReleaser`) half-closes a call
  that the client is done with and cancels it only after a grace period (see the deviations).
- **The app layer** is the other package, `firebase_core/firebase_app_dart` (`FirebaseApp`,
  `FirebaseOptions`, `PlatformDependencies`). Ready-made token providers (Firebase Auth users over
  REST, service accounts, Application Default Credentials) are in the optional package
  `firebase_auth/firebase_auth_providers_dart`; they plug into `FirebaseApp.authProvider`.

### The serial queue

Android runs every user operation, stream event and timer on one worker queue
(`AsyncQueue`), where a task finishes before the next one starts. Dart handlers are
asynchronous, so two of them could be in flight at once. `core/serial_queue.dart` restores the
guarantee: `FirestoreClient` enqueues every operation on a `SerialQueue` that it shares with
the `RemoteStore`, and a task that is already on the queue runs nested calls inline. Covered by
`test/unit/firebase/firestore/core/serial_queue_test.dart`.

### The path of a write and of a listen

A write is applied to the cache and shown to listeners before it is sent; its future completes only on the
acknowledgement. Follow the order of the calls in `SyncEngine.writeMutations` and
`RemoteStore._handleWriteStreamMutationResults`:

```mermaid
sequenceDiagram
    participant app as App
    participant sync as SyncEngine
    participant local as LocalStore
    participant events as EventManager
    participant remote as RemoteStore
    participant backend as Backend
    app->>sync: set() through FirestoreClient.write
    sync->>local: writeLocally, into the mutation queue and an overlay
    sync->>events: ViewSnapshots with hasPendingWrites true
    events-->>app: snapshot with the change, before the backend has it
    sync->>remote: fillWritePipeline
    remote->>backend: the batch on the write stream
    backend-->>remote: WriteResponse with the commit version
    remote->>sync: handleSuccessfulWrite
    sync->>local: acknowledgeBatch
    sync-->>app: the future of set() completes
```

A listen first answers from the cache and then from the watch stream. Look at where the first snapshot
comes from and when `isFromCache` turns false:

```mermaid
sequenceDiagram
    participant app as App
    participant events as EventManager
    participant sync as SyncEngine
    participant local as LocalStore
    participant remote as RemoteStore
    participant backend as Backend
    app->>events: snapshots() through FirestoreClient.listen
    events->>sync: listen(query)
    sync->>local: allocateTarget and executeQuery
    sync-->>app: first snapshot from the cache (if there is one to show)
    sync->>remote: listen(target)
    remote->>backend: ListenRequest on the watch stream
    backend-->>remote: document changes, then CURRENT and a snapshot version
    remote->>sync: RemoteEvent from the WatchChangeAggregator
    sync->>local: applyRemoteEvent
    sync->>events: the View applies the changes, new ViewSnapshot
    events-->>app: snapshot with isFromCache false
```

## Tests

| Kind | Where | What it needs | Command (from the package directory unless noted) |
|---|---|---|---|
| Unit | `test/unit` | nothing | `dart test test/unit` (or `./tool/test_all.sh` from the repository root: pub get, analyze, unit tests of the three packages, and analysis of `examples/`) |
| Spec tests | `test/res/json/*.json`, run by `test/unit/firebase/firestore/spec/` on memory and SQLite persistence | nothing; part of the unit run | `dart test test/unit/firebase/firestore/spec` |
| API goldens | `test/unit/api/` (`public_api.golden.txt`, `pipelines_api.golden.txt`, `lite_api.golden.txt`, `lite_pipelines_api.golden.txt`, README snippets) | nothing | `dart test test/unit/api`; regenerate with `UPDATE_GOLDEN=1` |
| Integration, standard | `test/integration` | emulator on 127.0.0.1:8080 (`tool/start_emulator.sh`) | `tool/test_integration.sh standard` (repository root), or `FIRESTORE_EMULATOR_HOST=127.0.0.1:8080 dart test test/integration` |
| Integration over the web transport | `test/integration`, on the VM | a private emulator on 127.0.0.1:8090 (`tool/start_private_emulator.sh`; the script starts it) | `tool/test_integration.sh standard --transport=webchannel` (also `--transport=webchannel-longpolling`), from the repository root |
| Enterprise | `test/integration_enterprise` (BSON types, Pipelines, edition differences) | Enterprise edition emulator on 127.0.0.1:8181 (`tool/start_enterprise_emulator.sh`) | `tool/test_integration.sh enterprise`, or `FIRESTORE_ENTERPRISE_EMULATOR_HOST=127.0.0.1:8181 dart test test/integration_enterprise` |
| Browser | `test/browser` (transport, features, Firestore Lite, web persistence and its crash harness) | the private emulator on 127.0.0.1:8090, Chrome | `tool/test_browser.sh [dart2wasm\|dart2js\|both]`, from the repository root |
| Property tests | `test/unit/property/` (value order, serializers, canonical ids), `test/integration/firebase/firestore/property_*_test.dart` and `test/integration_enterprise/property_*_test.dart` (queries and mutations against the backend) | nothing, or the emulators | run with the unit and integration suites; seeded, the seed is printed on failure |
| Chaos | `test/integration/firebase/firestore/chaos/` behind `test/util/chaos_proxy.dart`, a TCP proxy that cuts, stalls and delays connections | standard emulator | run with the standard integration suite |
| Production verification kit | `tool/verify_production` (`test/production/`) | an emulator, or a real project with your credentials and `--yes` (run on a Standard edition database; the results are in its README) | `tool/verify_production/run.sh --backend=emulator`, from the repository root |
| Size check | `tool/size`, `tool/check_size.sh` | nothing | `tool/check_size.sh`, from the repository root |
| Interop with the JS SDK | `test/integration/firebase/firestore/js_interop_test.dart` | standard emulator and the Node harness in `tool/interop` (`npm install` there) | runs with the standard integration suite; skipped without the harness |
| Examples | `example/*.dart`, run by `test/integration/firebase/firestore/examples_smoke_test.dart` and `test/integration_enterprise/examples_enterprise_smoke_test.dart` | the emulators | run with the integration suites |

The spec tests are the shared, data-driven tests of the official SDKs: the JSON is generated
from the JS SDK sources (`test/unit/specs/*.test.ts`) and describes sequences of user actions,
watch events and expected snapshots. `spec/spec_skip_list.dart` names every spec that does not
run and why (memory persistence skips the multi-client specs, as the JS SDK). The runner lets
the event loop settle after every step; its `TaskScheduler` is created with
`manualTasks: {TaskId.asyncQueueRetry}`, so that a retry with no delay, which the JS runner
would still see pending when it checks a step, only runs on `runTimer`. A multi-client spec runs
one client stack per `clientIndex` on one SQLite file, each with its own client id, a primary
lease with a fixed clock, and a `StorageSharedClientState` on an in-memory bus (the JS
`SharedFakeWebStorage`); the changes of the other clients are applied with retries on
`async_queue_retry`, as the JS `enqueueRetryable`. The mock watch stream
(`test/unit/firebase/firestore/remote/mock_datastore.dart`) goes through a backoff timer
(`TaskId.listenStreamConnectionBackoff`) after an error, as the JS mock connection does; the
runner fires it on `watchStreamClose` with `runBackoffTimer: true` and before a listen, and
otherwise leaves it pending. The `failDatabase` step makes the transactions of the persistence
fail by name through `local/persistence_fault_injector.dart` (the JS `injectFailures`).

Rules that the suite relies on: do not weaken or remove assertions; a skip needs a reason
string; tests that need a backend are skipped with a reason when its environment variable is
not set. `tool/README.md` lists the environment variables and the CI jobs.

## Deliberate deviations from upstream

Each row is a decision, not an omission. "Pinned by" is the test that fails if the behaviour
changes. `PORTING NOTE` comments in `lib/` mark these places in the code.

### Persistence

| Deviation | Why | Pinned by |
|---|---|---|
| The SQLite connection is never switched to `PRAGMA locking_mode = EXCLUSIVE` (Android does). | After a Flutter hot restart the old isolate still holds the file and the new one must open it. | `test/unit/firebase/firestore/local/sqlite_shared_file_test.dart` |
| On the VM a cache in the default rollback-journal mode is switched to write-ahead logging when it is opened (`SQLitePersistence._useWriteAheadLog`); a journal mode the opener set is kept, and the web keeps its rollback journal. Android leaves the mode to the platform. | With a rollback journal several clients of one file (isolates, processes) block each other's reads and writes, and SQLite's busy handler only polls: under load a client waited out the 10-second busy timeout and failed with `database is locked` (4 of 40 rounds of 32 isolates opening a new cache at once; none in 160 rounds with WAL). | `test/unit/firebase/firestore/local/sqlite_concurrent_open_test.dart` (`OPEN_STRESS_ISOLATES`, `OPEN_STRESS_ROUNDS` for load runs), `sqlite_shared_clients_test.dart` |
| Every transaction is `BEGIN IMMEDIATE` and starts by comparing `PRAGMA data_version`; when another connection committed, the target globals, the listen sequence, the batch id and stream token of the mutation queues and the memoized field indexes are read again, and a changed `user_version` fails the client. Schema migrations run in an exclusive transaction that reads the stored version itself. (Android caches all of this for the life of the process and migrates without a lock.) | Android owns the file exclusively; the port does not, so two clients on one file are possible and must not hand out the same ids or overwrite each other's metadata. | `test/unit/firebase/firestore/local/sqlite_shared_clients_test.dart`, `sqlite_shared_file_test.dart` |
| The package does not open SQLite itself: the application passes an `OpenDatabase` function, and `clearPersistence` deletes the file that the opener opened (Android derives the path itself). | No native dependency in the package; any SQLite binding can be used. | `test/unit/firebase/firestore/clear_persistence_test.dart`; a complete opener is the companion package `cloud_firestore_dart_sqlite` (the copy in `example/sqlite_database.dart` is kept for the tests) |
| `clearPersistence` after a cache that failed to open deletes the cache or fails; Android, iOS and JS delete it by its name. Here the name alone does not say where the cache is or whose it is: a SQLite file is the one the opener handed to `onConfigure` (none: `unknown`), and when it cannot be opened again it is deleted only if SQLite refuses it as damaged, it is a regular file (no symbolic link) and no other client of the isolate has it open; a key-value store is emptied only when it holds the cache of this database; an IndexedDB database is not deleted when the instance could not open it because another tab uses it, and a blocked deletion fails after 10 s. | The call is the documented step at sign-out on a shared machine, so it must not report success with the cache left in place, and must not delete what may be someone else's or in use. | `test/unit/firebase/firestore/clear_persistence_after_failed_start_test.dart`, `test/browser/web_indexeddb_clear_after_failed_start_test.dart`, `cloud_firestore_dart_sqlite/test/clear_after_failed_open_test.dart` |
| The schema has its own numbering (version 20); Android's migrations are mapped onto it (`sqlite_schema.dart` says which). | The port branched off at schema 8 and took the later Android migrations in a different order. | `test/unit/firebase/firestore/local/sqlite_schema_test.dart`, `sqlite_schema_read_time_test.dart`, `legacy_cache_upgrade_test.dart` |
| The overlay migration rebuilds all overlays from the mutation queues (Android keeps existing rows). | Rows can be stale when an older version of the port, without overlays, changed the queue in between. | `test/unit/firebase/firestore/local/sqlite_overlay_migration_manager_test.dart` (`testRebuildsStaleOverlaysAfterDowngrade`) |
| Recalculating overlays removes the overlay of a document whose mutations no longer apply (Android keeps it). | The kept overlay would still be applied on the next read. | no dedicated test was found; the code is in `local/local_documents_view.dart` |
| When a remote event changes whether a document exists, the set overlay of a merge or update on a document without remote version is recalculated from the mutation queue; upstream recalculates only a missing or patch overlay. A set or delete overlay that comes from a set or delete among the pending writes of the document is applied as stored, as upstream. | Once the document arrives from the backend, upstream's stored set would hide the remote fields the merge does not touch. A real set determines the whole document; recalculating it would only rebase its server timestamps on the remote document and raise an extra `modified` event. | `test/unit/firebase/firestore/local/cases/local_store_test_case.dart` (memory and SQLite runners): `testDeviationSetOverlayOfMergeIsRecalculatedWhenDocumentArrives`, `testSetOverlayWithServerTimestampIsKeptWhenDocumentArrives`, `testViewSeesTwoEventsForSetWithServerTimestamp` |
| A patch that creates a document, and a patch of no fields, are treated as mutating the whole document when the overlay mask is computed. | Android's mask loses the document for a merge of no fields on a deleted document. | no test that names this case was found; the overlay mask cases are in `test/unit/firebase/firestore/model/mutation/overlay_mutation_test.dart` |
| A persistence transaction that fails with a `TransientDatabaseException` is recovered from as in JS (its `IndexedDbTransactionError`), not as in Android, which has no recovery: a listen or a write that can not be stored fails with `unavailable`, a failed release or view update is ignored, and an acknowledgement, a rejection, a watch snapshot or a credential change that can not be stored takes the network offline and is retried with a backoff (`RemoteStore.enqueueRetryable` and `_disableNetworkUntilRecovery`, `util/retryable_operation_queue.dart`). The `Database` of the application decides what is transient; the example openers report SQLite's busy, locked, I/O and full-disk errors, and on the web a failed copy to IndexedDB (reported at the next transaction, since SQLite has committed in memory). Differences to JS: the in-memory resume tokens of the `RemoteStore` and the target data of the `LocalStore` change only once a remote event is stored (JS updates the tokens first); a retried operation that fails with another error is dropped (JS fails the client); a failed refresh of the primary lease keeps the current state (as JS; `SQLitePersistence.refreshClientMetadata`) and a change of the primary state is applied as a retryable operation. | Another connection holding the database (two isolates, a hot restart), a full disk or a closed IndexedDB must not fail the client for good; the backend resends what was not stored. | 17 of the 18 single-client recovery specs (`recovery_spec_test.json`; 15 on memory, which skips the durable ones), `test/unit/firebase/firestore/util/retryable_operation_queue_test.dart`, `local/example_sqlite_opener_errors_test.dart` |
| While a user change waits for a failing cache (it is retried, as in JS), an operation the app requests afterwards first runs the waiting change in its own turn on the queue, and fails with `unavailable` when the cache still refuses; a change that waits behind another retryable operation takes the network offline from its turn on. JS completes its `enqueueRetryable` after the failed attempt and runs the following operations as the previous user; Android and iOS apply the change in one task without retry. An operation requested after a change that `terminate()` dropped fails as terminated. Only a change of users counts, compared with the user announced last: an event for the same user (a refreshed token) restarts the streams and gates nothing. Internal work (stopping a listener, the network switch, snapshots-in-sync, the index backfill) is not gated. | A write must never land in another user's mutation queue. Failing keeps the one queue order (nothing requested before the event is overtaken, nothing is held past a shutdown) and cannot hang an app; a write to a failing cache fails with `unavailable` already. | `test/unit/firebase/firestore/auth/user_change_waits_for_cache_cases.dart` (part of `firebase_auth_listener_user_switch_test.dart`), `test/unit/firebase/firestore/util/retryable_operation_queue_test.dart` (`runPendingOnQueue`) |
| The canonical id of a target writes cursor positions without a separator (upstream uses a comma). | Canonical ids are persisted with the targets; changing the format would orphan cached targets. | `test/unit/firebase/firestore/core/bound_order_by_test.dart`, `legacy_cache_upgrade_test.dart` |
| Opt-in (`mergeUnsentWrites`, off by default): a single write whose document's newest pending write was never handed to the remote store replaces that write with one merged write, added at the end of the queue (`LocalStore.writeLocally`, `mergeUnsentMutations`); a queue that exists at start is merged the same way in resumable transactions of 500 batches (`LocalStore.startMergingQueuedWrites`). Upstream queues every write. | An app that stays offline for months and edits the same documents keeps one pending write per document instead of one per edit: a smaller cache, a reconnect in seconds instead of minutes, fewer billed writes. The backend ends with the same documents; rules and functions see fewer writes, documented in the guide. | `test/unit/firebase/firestore/local/unsent_write_merge_test.dart` (one test per rule of the guide), `merge_unsent_writes_model_test.dart`, `merge_unsent_writes_local_view_test.dart`, `merge_queued_writes_crash_test.dart`, `test/unit/firebase/firestore/core/merge_unsent_writes_sync_engine_test.dart`, `test/integration/firebase/firestore/merge_unsent_writes_sequences_test.dart`, `merge_unsent_writes_rules_test.dart` |

### Persistent cache indexes

| Deviation | Why | Pinned by |
|---|---|---|
| A reference ends with a truncation marker in the index encoding (Android writes no terminator). | Without it `a/b` sorts after `a/b/c/d` and the lowest reference after every reference: index scans for `<`, `<=`, `>`, `>=`, cursors and limits on a reference field return other documents than a collection scan. The entries are local only and never exchanged. | `test/unit/firebase/firestore/index/firestore_index_value_writer_test.dart`, `local/sqlite_field_index_manager_extra_test.dart` ("references") |
| A BSON timestamp is encoded as two numbers, seconds and increment (Android packs them into one signed 64-bit long). | The packed long is negative for seconds >= 2^31 (the year 2038), so those timestamps sort first and range scans on them are wrong. | the same two files ("BSON timestamps"), and `test/integration_enterprise/index_engine_bson_test.dart` |
| With an index offset, the remote documents read after the offset are read unfiltered and their overlays are looked up by key, and the documents without an overlay are then filtered by the query (Android reads only the overlays of later batches and filters the documents by the query). | A document that was read after the last backfill and has a pending patch from an earlier batch is otherwise returned without the patch, or wrongly in or out of the result, until the next backfill. | `test/unit/firebase/firestore/local/sqlite_query_engine_test.dart` ("documents read after the index offset"), `core/view_listeners_property_test.dart` ("the query engine served by a field index only returns matching documents that changed after the index offset") |
| A limit query served by a field index also refills its window when the document at its edge changed in the cache after the index offset (`DefaultQueryEngine._edgeChangedSince`); JS and Android only compare its version with the read time of the offset. | A target that lags behind delivers a document after the offset with an older version; when it moved out of the window, the window kept it. | `test/unit/firebase/firestore/core/view_listeners_property_test.dart` ("a limit query served by a field index refills its window when a document at its edge changed after the index offset with an older version") |
| A remote event at the same snapshot version as the one before moves the offset of the field indexes of its collection groups back to (that version, empty key) where the offset is at or after one of its documents, for every user (`LocalStore.applyRemoteEvent`, `IndexManager.moveOffsetsBefore`). JS and Android leave the offset where it is. | A document of the second event whose key sorts before the offset's key would be behind the offset and never indexed. Together with the row below (the offset never passes the last snapshot version of watch), no document of watch lands behind the offset. | `test/unit/firebase/firestore/local/sqlite_local_store_test.dart`, `keyvalue_local_store_test.dart` and `test/browser/web_indexeddb_local_store_test.dart` (`testMovesIndexOffsetBackForASecondEventAtTheSameVersion`, `testDoesNotMoveIndexOffsetForAnEventAtANewerVersion`), `core/view_listeners_property_test.dart` ("the index backfill indexes a document that watch delivers in a later event at the snapshot version of the offset") |
| The index backfill does not move its offset past the last snapshot version of watch while it reads an acknowledged document that watch has not sent yet (`IndexBackfiller._getNewOffset`; JS and Android move it to the read time of that document, the commit version). A run that only reads such documents again reports no progress. | Watch can deliver other documents later in a snapshot at or before the commit version; they would be behind the offset and never indexed. | `test/unit/firebase/firestore/core/view_listeners_property_test.dart` ("the index backfill indexes a document that watch delivers at or before the commit version of an acknowledged write") |
| Rejecting a write batch writes the index entries of its documents (`LocalStore.rejectBatch`; Android leaves them to the backfill). | The documents change back without anything the backfill looks for (same remote version, the remaining overlays keep their batch ids), so a query served by an index kept the rejected state. Found by the property tests. | `test/unit/firebase/firestore/core/view_listeners_property_test.dart` ("a query served by a field index sees a document after one of its pending writes was rejected") |
| `Persistence.indexManager` is a shared collection parent index next to the user scoped `Persistence.getIndexManager(user)` (Android only has the latter). | The remote document cache and the mutation queues of the port maintain the collection parents without knowing the user; the field index methods of the shared one assert. | `test/unit/firebase/firestore/local/sqlite_field_index_manager_extra_test.dart` ("the shared index manager of the persistence") |
| Read times are returned next to the documents (`ReadDocument`, `LocalDocumentsResult.readTimes`) instead of being a property of the document. | The immutable documents of the port have no read time. | `test/unit/firebase/firestore/local/sqlite_next_documents_test.dart` |
| The lowest timestamp used as an index bound is year 1 (Android: `Long.MIN_VALUE` seconds). | The earliest value a `Timestamp` of the port can hold; no stored timestamp is lower. | `test/unit/firebase/firestore/model/value_bounds_test.dart` |
| An index definition is parsed the way Android does: a field that is neither `CONTAINS` nor `ASCENDING` is descending (the JS SDK drops such a field). | One rule had to be picked; Android's keeps the field. | `test/unit/firebase/firestore/index/index_configuration_test.dart` |
| `PersistentCacheIndexManager` methods return a `Future` that completes when the change is applied (void in Android and JS). | So that a caller, and a test, can wait for it and see a failure on a terminated instance. | `test/unit/firebase/firestore/persistent_cache_index_manager_test.dart` |

### Networking

| Deviation | Why | Pinned by |
|---|---|---|
| A clean close of a stream by the server is reported as `UNAVAILABLE`, not `OK`. | The stream owner would mistake `OK` for a requested stop; the stream must back off and restart. | `test/unit/firebase/firestore/remote/stream_connection_failure_test.dart` |
| The client does not reset a call that the backend may be finishing: it half-closes, and cancels only after a grace period (`CallReleaser`). | A reset that races the server's trailers makes `package:http2` terminate the whole connection; a commit that had been applied then looked failed and was retried. | `test/unit/firebase/firestore/remote/call_release_test.dart`, `http2_reset_race_test.dart` |
| The transport connector fails the connection attempt that follows a connection that was lost before any call was started on it (`lib/src/keep_alive_transport.dart` of `_firebase_transport_grpc_dart`, which Firestore's channel is built on). | `package:grpc` reconnects at once, forever, when a peer accepts connections and drops them or sends GOAWAY; failing the attempt fails the waiting calls, so the backoff of the streams applies. | `test/unit/firebase/firestore/remote/reconnect_backoff_test.dart`, `test/integration/firebase/firestore/chaos/connectivity_chaos_test.dart` |
| Every listen is sent with a fresh remote target id (the JS behaviour, not Android's). | A late removal or error for an earlier listen of a query must not hit a newer listen of it. | `test/unit/firebase/firestore/remote/remote_store_test.dart`, and the spec tests |
| The existence-filter `expected_count` is only sent with a resume token (upstream also sends it with a read time). | The count is relative to the documents the client had when the token was handed out. | `test/unit/firebase/firestore/remote/remote_serializer_test.dart` |
| Connectivity changes are not events from the system (Android registers a network callback): on the VM `remote/connectivity_change_detector.dart` polls the network interfaces, only while a stream is failing, and its hints only make the client retry sooner. They never set the offline state. An app that feeds `FirebaseApp.onNetworkConnected` replaces it. | `dart:io` has no connectivity events, and an interface being up does not mean that Firestore is reachable. | `test/unit/firebase/firestore/remote/connectivity_change_detector_test.dart`, `remote_store_connectivity_test.dart`, `test/integration/firebase/firestore/chaos/connectivity_chaos_test.dart` |
| On the web the transport is REST for unary calls and a WebChannel client over `fetch` for the streams. The cache is in memory unless the application passes the SQLite-on-IndexedDB (or OPFS) opener of `cloud_firestore_dart_sqlite`. | Browsers have no sockets, and neither the backend nor the emulator accept gRPC-Web. Supported in Chrome only; other browsers are untested. | `test/browser/`, and `test/integration` with `--transport=webchannel` |
| Over WebChannel a write is only sent ahead of the answers to earlier writes when applying it twice is harmless: a write with an `increment`, or one that shares a document with a write in flight when either has a precondition, waits (`web/write_send_ahead.dart`). gRPC needs no such gate. | Over WebChannel the backend reports a failed write as a message and keeps the session, so writes sent ahead of the failure are applied although the client sends them again. | `test/unit/firebase/firestore/remote/web/write_send_ahead_test.dart` |

### Values, queries and API

| Deviation | Why | Pinned by |
|---|---|---|
| The model keeps the typed `FieldValue` classes of the 2019 port (`lib/model/value/`) instead of proto `Value`s; the BSON types are classes too, detected by shape only when decoding. | Rewriting the model on protos was out of scope. | `test/unit/firebase/firestore/model/field_value_test.dart`, `model/bson_values_test.dart`, `bson_serialization_test.dart` |
| `==` on numbers of different types is false while `compareTo` compares by value (as JS; Android's `Values.equals` compares by value). Filters do not use `==`: see the next row. | `==` drives document equality and change detection. | `test/unit/firebase/firestore/model/bson_values_test.dart` |
| The local evaluation of filters and transforms follows the backend where the JS and Android SDKs do not: `in`, `not-in`, the array filters, `arrayUnion` and `arrayRemove` compare numbers by value whatever their type, and range filters do not order `null` and `NaN` (`<` and `>` never match them; `<=` and `>=` match only `null` with `null` and `NaN` with `NaN`). | Otherwise a cached document that only the client matches stays in limbo, and the cache differs from the stored document after an array transform. Found by the property tests. | `test/unit/property/`, `test/integration/firebase/firestore/property_query_test.dart`, `property_mutation_test.dart`, `test/unit/firebase/firestore/model/bson_values_test.dart` ("membership filters match numbers by value") |
| A cached document that the client matches for a query but the backend does not return is dropped from that query's view once limbo resolution shows that it exists, the target is current without it on the current watch stream (not while it is resumed after a reconnect or filled again after an existence filter mismatch) and no pending write explains the difference (`core/view.dart`, `core/sync_engine.dart`). JS and Android keep it in limbo. | The listener would never leave `isFromCache` and `get(const GetOptions(source: Source.server))` would not complete whenever local filter semantics disagree with the backend. The backend is trusted. | `test/unit/firebase/firestore/spec/limbo_mismatch_spec_test.dart`, `core/view_limbo_cache_test.dart`, `core/view_limbo_from_cache_test.dart`, `core/held_back_view_property_test.dart` |
| A write that is acknowledged with the version the cached document already has (a re-sent write that changed nothing on the backend) is applied when the cached document is only the result of earlier acknowledgements. Upstream drops it. | After a lost acknowledgement `get(const GetOptions(source: Source.cache))` returned the old value without a pending write. | `test/unit/firebase/firestore/local/local_store_ack_same_version_test.dart` |
| `Decimal128Value` accepts only strings that decimal128 holds exactly (at most 34 significant digits, last digit not below `1e-6176`, not above `9.99...9e6144`) and throws a `FormatException` for the others; values are compared exactly (`util/exact_number.dart`, digits kept as a string). Upstream accepts any decimal string and converts it to a `Quadruple` (a binary float with a 128-bit mantissa from at most 59 significant digits). A stored value read from the backend, a bundle or the cache is not checked. | The backend rejects such values with `invalid-argument` (probed on the Enterprise emulator), so the client fails at once instead of at the write; for every value it accepts, the order is the same as upstream's. | `test/unit/firebase/firestore/bson_types_test.dart` ("a Decimal128Value is a value decimal128 holds exactly"), `bson_serialization_test.dart`, `model/value_util_ios_test.dart`, `test/integration_enterprise/bson_types_test.dart` |
| A plain map with a reserved key (`{'__int__': 5}`) is rejected in document data, and read as the BSON value in a query value or an array transform element. | The backend does not tell the map from the BSON value; the cache must evaluate the query the same way. | `test/unit/firebase/firestore/bson_shaped_maps_test.dart` |
| Bundles may contain `OR` composite filters (Android only reads `AND`). | The bundle inside `QuerySnapshot.toJson()` of an OR query must be readable. | `test/unit/firebase/firestore/bundle/bundle_serializer_test.dart`, `snapshot_json_test.dart` |
| `fromJson` of a missing document accepts the empty bundle that `toJson` writes (the JS SDK fails to parse it). | A round trip of a missing document should work. | `test/unit/firebase/firestore/snapshot_json_test.dart` |
| A query converted to a pipeline adds checks that JS and Android do not: `!=` / `not-in` exclude null, array filters skip non-array fields. | So that `createFrom(query)` returns what the query returns. | `test/unit/firebase/firestore/pipeline/query_to_pipeline_test.dart`, `test/integration_enterprise/pipeline_create_from_test.dart` |
| `readOnly: true` runs a read-only transaction of the backend (`BeginTransaction`, reads with its id, `Rollback`), with `Transaction.getQuery` / `getAggregate` and an optional `readTime`. Android and JS have no read-only transactions. | A consistent snapshot across documents and queries, as the server SDKs offer. | `test/integration/firebase/firestore/read_only_transaction_test.dart`, `test/unit/firebase/firestore/core/read_only_transaction_test.dart` |
| Calls on a terminated instance fail with `FirestoreException` `failedPrecondition` through the returned `Future` or `Stream`, never synchronously (the JS behaviour). | One way to handle the error, whatever the call. | `test/integration/firebase/firestore/terminated_instance_test.dart` |
| `Query.where('field')` with no non-null named argument throws an `ArgumentError` (FlutterFire returns the query unchanged). | A filter that silently does nothing hides mistakes. | `test/unit/firebase/firestore/query_where_test.dart` |
| The public API is classes and methods with Java-style names plus Dart aliases, not the modular functions of the JS SDK. Internal members are library-private and reached through extensions that the public libraries do not export. | Dart tree-shakes methods. | `test/unit/api/public_api.golden.txt` is the exact surface |
| Multi-client coordination (the JS SDK's primary lease, `SharedClientState` and `applyPrimaryState`) exists in the library and runs the multi-client specs on SQLite, and `FirestoreClient` shares state between tabs of the web IndexedDB cache with `indexedDbCacheSettings(multiTab: true)` (preview, Chrome only): the shared state is in `window.localStorage` (`WebStorageSharedClientStateStorage`), with the lease, rows and keys of the JS SDK's `persistentMultipleTabManager`. On SQLite, a `FirestoreClient` does not share state: it lives on an in-process bus that only the spec runner uses (stage 3 of the plan, the SQLite-backed shared state for isolates and processes, is deferred until after 0.1.0). Two clients on one SQLite file elect a primary and keep the file consistent (see Persistence) but do not share listeners or pending writes. Each reads the other's documents and pending writes from the file, but only the client that made a write sends it, and only while it is primary: each batch records its client (schema 18), and the primary skips the batches of other live clients, because without shared state it could not tell them the result (the JS primary sends every batch and tells the client that made it through `SharedClientState`). A batch of a client that is gone (terminated, or no metadata refresh for 60 s, `SQLiteClientMetadata.maxBatchOwnerAgeMs`, separate from the 30-minute age after which the row of a client is removed) or one stored before schema 18 is sent by the primary, so on the VM a crashed or killed app's writes go out about a minute after it is relaunched (there is no cheap exact signal that a client of another isolate or process is gone: file locks are per process, not per isolate); a client stalled for more than 60 s can have a write sent by the primary without being told the result. A database whose opener holds an exclusive lock for as long as it is open (`ExclusiveDatabase`: the Web Lock of the web openers) proves that every other client is gone, so there the batches of the previous page are sent at once, as the JS SDK does after a reload. `waitForPendingWrites` waits for the highest batch this client sends, which includes the batches of clients that are gone. The spec runner, whose clients do share state, sends every batch as JS does. So a listener of the primary stays `isFromCache` while a pending write of the other client moves a document into its limit window. And when the isolate stalls for longer than the lease (5 s, refreshed every 4 s) while both clients have network, the lease can move to the other client and stay there; the writes of the client that lost it are then not sent until it is primary again. On the web a second tab on a SQLite cache is refused by a Web Lock. Android and iOS have no multi-client support. | A VM client usually has one process per cache. | `test/unit/firebase/firestore/local/sqlite_shared_clients_test.dart`, `local/sqlite_primary_lease_test.dart`, `local/storage_shared_client_state_test.dart`; the multi-client specs in `spec/sqlite_spec_test.dart`; `test/integration/firebase/firestore/property_query_cache_test.dart` (two clients on one cache) |
| One multi-client recovery spec stays skipped although nothing is known to be missing: "Persistence Recovery Query is listened to by primary (with recovery)". With the "Release target" transaction failing, the primary releases the target that another client stopped listening to and unlistens at once, because `LocalStore.releaseTarget` ignores a recoverable failure. The JS SDK's `localStoreReleaseTarget` does the same as read in its source, and neither `syncEngineApplyActiveTargetsChange`, `removeAndCleanupTarget`, `syncEngineUnlisten` nor `enqueueRetryable` gives a retry there; the spec nevertheless expects the primary to keep the target until the database recovers. The JS test was not run to settle it. | Not understood: the port follows the JS source rather than adjust the behaviour to the spec. | the `knownSpecDivergences` entry of `spec/spec_skip_list.dart` |

### Performance

| Deviation | Why | Pinned by |
|---|---|---|
| `LocalStore.executeQuery` does not advance the read time of the collection group with the documents it returns (JS `localStoreExecuteQuery` calls `setMaxReadTime`), so the first `getNewDocumentChanges` of a collection group on a secondary client returns all of its cached documents instead of those read after the last query. The views filter them: the results are the same, the work is larger. | The documents of the port have no read time and the query engine returns plain documents; carrying read times through the remote document cache, `LocalDocumentsView` and the query engine, or reading them after every query, was not worth it for a multi-client-only optimisation. | `test/unit/firebase/firestore/local/sqlite_local_store_multi_client_test.dart` ("executeQuery does not advance the read time") |

### Not deviations, but worth knowing

- 64-bit arithmetic in the bloom filter and the index encoding goes through `Int64`, so that the
  code also works compiled to JavaScript (`remote/bloom_filter.dart`, `index/ordered_code_writer.dart`).
- LRU garbage collection removes orphaned documents with one query, where Android batches; on a
  very large cache this loads all orphan paths at once (see `docs/upstream_sync/UPSTREAM_PLAN.md`).
- The emulator differs between the Standard and the Enterprise edition in a few places; they are
  listed in `docs/guides/emulator_and_testing.md` and pinned by `test/integration_enterprise/edition_differences_test.dart`.
- **Writes are delivered at least once, as upstream.** Writes go over the streaming `Write` RPC.
  A batch stays in the write pipeline (`RemoteStore._writePipeline`) and in the mutation queue
  until its `WriteResponse` is processed. When the stream ends before that (a cut connection,
  `disableNetwork()`, `terminate()`, a lost primary lease), the next stream sends every batch of
  the pipeline again after the handshake (`_handleWriteStreamHandshakeComplete`). The protocol has
  no write id, and the handshake does not resume the stream: like Android (`WriteStream.java`) and
  JS (`persistent_stream.ts`, "TODO: Support stream resumption"), the client deliberately sends no
  stream token in the handshake. So a batch that the backend applied but whose acknowledgement
  never reached the client is applied again. Idempotent writes (set, update of fixed values,
  delete, `arrayUnion`, `arrayRemove`, batches, which are atomic) end in the same state;
  `FieldValue.increment` is counted again. The emulator does not deduplicate, and neither did
  production Firestore in the two runs of the verification kit: after a lost acknowledgement the re-sent
  increment was applied a second time (check 2), and a transaction whose commit answer was lost was
  applied and then applied again by its retry (check 3). A write that was acknowledged to the caller is never sent again,
  and a request lost before it reached the backend (the acknowledgement was never sent) is applied
  exactly once. Tests: `test/integration/firebase/firestore/chaos/writes_chaos_test.dart` asserts
  exactly once when only requests are lost (and checks, through the proxy, that no answer was
  lost), and at least once, with the excess bounded by the writes in flight per cut, when
  acknowledgements are lost.

## Where to read more

- `docs/upstream_sync/UPSTREAM_PLAN.md`: what was ported from which upstream commits, and the
  current status.
- `docs/update_transforms_design.md`: field transforms inside set and patch mutations.
- `cloud_firestore/cloud_firestore_dart/docs/api_modernization_plan.md`: the state of the
  Dart-idiom API work.
- `cloud_firestore/cloud_firestore_dart/docs/app_check_design.md`: App Check token plumbing.
- `docs/migrating_from_vm_packages.md`: what changed for users of the old packages.
- `tool/README.md`: scripts, emulators, environment variables, CI.
