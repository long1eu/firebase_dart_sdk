## Unreleased

- Security: while a persistent cache fails for a moment (a busy or full disk), what the app requests after a change
  of users no longer runs as the previous user. The client could not switch to the new user until the cache worked
  again, and went on meanwhile: a write, batch or delete was stored in the previous user's queue and sent later with
  that user's token, and a cached read, a listener, `waitForPendingWrites()` or a bundle ran on that user's view.
  Now the operation first tries the switch again, at once and without waiting for the retry, and runs as the new
  user when it works; when the cache still fails, the operation fails with `unavailable` ("The signed-in user
  changed, and the local cache is not available to switch to the new user yet...") and can be tried again. Nothing
  is held back, so nothing waits: the client keeps retrying the switch on its own (after 1 second, growing to 60),
  and `terminate()` ends it. What was requested before the change still belongs to the previous user, several
  changes are applied in the announced order, and a listener that was already attached shows the previous user's
  view until the switch, as before. Only a change of users counts: an event for the user announced last (a
  refreshed token) refuses nothing and restarts the streams as before. With a memory cache, or a cache that works,
  no change ever waits, and an operation only checks that. The JS SDK has the same gap (its `enqueueRetryable`);
  Android and iOS do not retry the change at all.
- Security: a user change that waits behind another operation the cache refused takes the network offline until it
  is applied. The streams could open with the new user's token while the client still held the previous user's
  queue.
- Fixed: a user change whose last read failed (the documents of the pending writes of both users, after the
  transactions) left the local store with the new user's write queue while the rest of the client stayed with the
  previous user, and its retry reported neither the previous user's documents nor their batches. The local store
  now switches only after that read.
- Fixed: an operation requested after a user change, in the same step as `terminate()`, fails with the usual
  "The client has already been terminated" instead of running as the previous user (the change itself is dropped
  by the termination).
- Fixed: a change of users in the synchronous step in which the instance is first used (the app writes, the auth
  provider announces another user, the app writes again, with nothing awaited in between) reached the client a
  microtask late. What the app requested after the event in that step was queued ahead of the change and stored in
  the previous user's queue, where it stayed unsent until that user came back. The credentials provider now
  delivers such a change inside the event like every other, with the first user right ahead of it.

## 0.4.5

- Security: `terminate()` then `clearPersistence()` no longer completes normally with the cache left in place when
  the cache had failed to open. The call returned without deleting anything, so the documents and pending writes of
  the previous user stayed on disk, while the guides recommend the call at sign-out and the errors of a cache that
  cannot be opened name it as the remedy. Now the cache of this app and database is gone when the future completes,
  and the future fails when it is not:
  - SQLite: the file of the database the opener handed to `onConfigure` is cleared as before; when it cannot be
    opened again it is deleted with its `-wal`, `-shm` and `-journal` files if SQLite refuses it as damaged
    (`SQLITE_NOTADB`, `SQLITE_CORRUPT`), it is a regular file and no other client of the isolate has it open. A busy
    file, a file without permissions and any other error fail the call with that error, and the file is left alone.
    When the opener failed before `onConfigure`, the file is not known: `unknown`. A `ClearableDatabase` clears its
    own storage as before.
  - A symbolic link at the path of a SQLite cache: the cache it points to (and its side files) is now deleted with
    the link; only the link was deleted before. A link to a file that cannot be opened as a database is not followed
    (`unknown`).
  - Key-value (`keyValueCacheSettings`): the store is emptied when it holds the cache of this database, also one of
    a newer schema version. `clearPersistence()` now always checks that first: a store with keys but no schema
    version of the cache, or with the cache of another database, is left alone and the call fails with
    `failedPrecondition`.
  - IndexedDB (`indexedDbCacheSettings`): the database is deleted by its name, as the JS SDK does, except when the
    instance could not open it because another tab uses it (`failedPrecondition`, nothing deleted). A deletion that
    another connection blocks now fails with `failedPrecondition` after 10 s instead of never completing; the
    browser still deletes the database when that connection closes.
  - An instance with a persistent cache that failed before it came to the cache: `unknown`.

  Behaviour change: code that called `clearPersistence()` on such an instance and relied on it doing nothing now
  gets the deletion or an error. An instance with a memory cache is unaffected.
- Security: a write, a batch, a listener or `waitForPendingWrites()` issued in an app's own auth listener, in the
  turn of the auth event, no longer runs as the previous user. The client queued the change of user one or two
  microtasks after the event, behind what a listener of `authStateChanges()`, `idTokenChanges()` or `userChanges()`
  had already requested: online the write went out with the previous user's token (from nobody to a user, the
  profile document of a first sign-in went out without one), or it stayed in the previous user's queue, to be sent
  when that user signed in again, with a future that never completed. The same held for a request made while the
  client was still initializing. The change is now queued inside the event of the auth provider
  (`AuthTokenProvider.onTokenChanged`), as the JS, Android and iOS SDKs do, and during the initialization directly
  behind it. What was requested before the event stays the earlier user's. Not covered: a listener of
  `onTokenChanged` that was registered before the Firestore instance was first used runs before Firestore's own, and
  what it requests inside the event is queued for the previous user (listen to `authStateChanges()` instead);
  with the official `firebase_auth` plugin behind `cloud_firestore_dart_flutterfire`, a listener the plugin's event
  reaches before the bridge (see that package); and, as before, a persistent cache that fails for a moment (a busy
  or full disk): until the client has retried and switched, a new write is still taken as the previous user's.

## 0.4.4

- Pipelines (breaking, preview): `WindowFunction.over` is removed, and `WindowFrame.range` takes `unit` as a
  `String` only (no `Expression`), as the JS SDK did when window functions went GA (firebase-js-sdk c892af168).
  No ranking function needs them: `rank()` and the others take the frame of the `WindowSpec`, and
  `AggregateFunction.over(frame)` stays for an aggregate with a frame of its own (its result has no second `over`).
  The documentation and the error of the offline evaluator no longer say that window functions are Beta or that the
  Enterprise emulator rejects them; it runs them since 1.23.0. Pipelines stay a preview.
- Listen responses this version does not know (a response type or a target change type the backend added later) are
  skipped with a warning, as in the Android SDK (firebase-android-sdk #8760). An unknown response type was an uncaught
  error, and an unknown target change type was read as `NO_CHANGE`, so it could count as a consistent snapshot.

## 0.4.3

- Security: a queued write no longer goes out with the token of another user when the auth provider shows a new
  user before it announces it, or never announces it (a sign-in whose storage write failed). The request's user is
  the user last published to the client when the request asks for its token; `FirebaseAuthCredentialsProvider`
  compares the provider's `uid` and that user before and after every token fetch. When they differ it publishes the
  provider's user, so the client switches to it, and fails the request with `UNAVAILABLE` instead of giving it the
  token. The Listen and Write streams retry after the switch; a unary call (Lite, an aggregation, the reads of a
  transaction) gets `UNAVAILABLE` as its result. A stream started for the earlier user whose token is asked for after
  the new user was published opens as the new user, but only its handshake or listen goes on it, never the earlier
  user's queued writes. A user change announced during a fetch fails the request the same way; a refresh of the same
  user is fetched again as before. Not caught: a change from A to B and back to A inside one fetch with nothing
  announced (no claim of the token is read). A provider whose user changes in every fetch is published at once the
  first time and then after a delay growing from 1 second to 1 minute, with one warning; a delayed publication is
  dropped when the client shuts down. Each token fetch is now bounded (30 seconds by default); a fetch that runs over
  fails the request with `UNAVAILABLE`. Providers that name no user (a null `uid`) are not compared.
- Pipelines for Firestore Lite (preview, Enterprise edition only): the new library
  `package:cloud_firestore_dart/lite_pipelines.dart`, the counterpart of the JS SDK's
  `firebase/firestore/lite/pipelines`. Import it next to `lite.dart` for `firestore.pipeline()` on the Lite
  instance, with every stage and expression of `pipelines.dart`; `execute()` is one `ExecutePipeline` call, over
  gRPC natively and REST (`:executePipeline`) on the web. Results are `PipelineResult`s with Lite
  `DocumentReference`s; `createFrom` and `createFromAggregateQuery` take Lite queries, and `transaction.execute`
  runs a pipeline in a read-only Lite transaction. A program that imports only `lite.dart` does not grow:
  `tool/check_size.sh` checks that it has no pipeline code, and that a program with `lite_pipelines.dart` has no
  sync engine, cache or WebChannel. See docs/guides/lite.md#pipelines.
- Pipelines: `Pipeline`, `PipelineSource`, `PipelineResult` and `PipelineSnapshot` now extend `BasePipeline`,
  `BasePipelineSource`, `BasePipelineResult` and `BasePipelineSnapshot`, which hold the stages, sources and result
  accessors shared with Lite. The methods are unchanged; `pipelineResultEqual` takes the base type.

## 0.4.2

- Requires grpc 5.2.1 and http2 3 (through `_firebase_transport_grpc_dart`). http2 3.1 fixed the reset race that
  terminated a connection when a call was cancelled while its trailers were on their way; a test now pins the fix.
- Requires firebase_app_dart ^0.3.0.

## 0.4.1

- 0.4.0 left one case out of its list: an emulator behind TLS under a refused suffix (on Cloud Run, `*.run.app`)
  worked with `useFirestoreEmulator(host, port, sslEnabled: true)` and now throws. Pass `Settings(host:, port:)`
  instead (TLS is on by default), which does not apply the emulator host rule.
- The error of `useFirestoreEmulator(host, port, sslEnabled: true)` for a refused host or port (the main library and
  Lite) starts with `useFirestoreEmulator(sslEnabled: true) is only for an emulator (another host behind TLS:
  Settings(host:, port:)):`, not with `sslEnabled can be false only for an emulator:`, which named an argument the
  caller had set to true. It still does not repeat the host.

## 0.4.0

### Breaking changes

- Security: with `sslEnabled: false` the host and the port of `Settings` (the main library and Lite) must be those of
  an emulator. They are read by the one emulator host rule of these packages (`EmulatorHost` of
  `_firebase_transport_dart`, now a dependency, `^0.1.3`), which Auth, Storage, Realtime Database, Cloud Functions and
  Data Connect use already. The rule holds at every way to make such settings: `Settings(sslEnabled: false)`,
  `copyWith`, `withEmulator` and `useFirestoreEmulator`. Before, only the exact host `firestore.googleapis.com` was
  refused, so `withEmulator('nam5-firestore.googleapis.com', 443)` sent the ID token and the App Check token in
  clear text. What was accepted and now throws an `ArgumentError`, with what to change:
  - A production host of Google or Firebase, or a subdomain of one (`googleapis.com`, `google.com`, `run.app`,
    `web.app`, `firebaseapp.com`, `cloudfunctions.net`, `googleusercontent.com`, `goog`, ...): none is an emulator.
    Use TLS (`Settings(host: ..., port: ...)`); there is no way to opt out.
  - A Cloud Workstations host (`*.cloudworkstations.dev`, Firebase Studio): it is public and reached over TLS. Call
    `useFirestoreEmulator(host, 443, sslEnabled: true)`, or pass `Settings(host: host, port: 443)`. TLS is not chosen
    from the host, as the JS SDK does.
  - A name with `_` (`firestore_emulator`, a Docker Compose service name) or `%`: rename the service with `-`
    (`firestore-emulator`), or add a network alias.
  - An IPv6 zone id (`fe80::1%en0`): use an address without a zone, or a name.
  - A numeric spelling of an IPv4 address (`127.1`, `2130706433`, `0x7f.1`): write the four parts (`127.0.0.1`).
  - A trailing dot or an empty label (`localhost.`, `a..b`): remove the dot.
  - A port outside 1 to 65535: the error now comes from `Settings`, and names `port`.
- With TLS nothing changes: the host is not checked against that rule and is stored as given. The tokens then go,
  over TLS, to whatever host is configured.
- `Settings.host` of settings without TLS is the host the rule read: in lowercase, an IPv6 address in its canonical
  text without brackets (`withEmulator('[::1]', 8080).host` and `withEmulator('0:0:0:0:0:0:0:1', 8080).host` are
  `::1`; `LOCALHOST` is `localhost`). Two spellings of one emulator are now equal settings, and `[::1]` connects
  (before, the brackets reached the socket).
- `useFirestoreEmulator(host, port, sslEnabled: true)` (the main library and Lite) applies the same rule to the host
  and the port and then turns TLS on; the settings it gives have no `mockUserToken`.
- `Settings` (the main library and Lite) is a `final class`: it cannot be extended or implemented outside the
  package, so the host and `sslEnabled` an instance reads are always the checked ones. Code with
  `class X extends Settings` or `implements Settings` (a test double, mostly) no longer compiles: build real
  `Settings` instead.
- The errors of `Settings` about a host no longer repeat it (`ArgumentError.invalidValue` is null): a host may hold a
  password (`user:password@host`). The error of `withEmulator` for the production host has the name `host` and the
  text `The production host is not an emulator`.

### Other changes

- The gRPC channel of the VM transport is now the one of `_firebase_transport_grpc_dart` (a new dependency, imported
  only by the VM side) instead of Firestore's own copy of the same code: keepalive, connect timeout, flow-control
  window, the 17 MiB message limit and the untraced calls are unchanged. One difference: a `Settings.port` outside 1 to
  65535 now fails the instance's operations with an `ArgumentError` when the transport is created, instead of failing
  each connection attempt.

## 0.3.6

- App Check: the provider of the app (`app.appCheckProvider`) is read at each request, from the `FirebaseApp`
  object the instance was made with, instead of once when the instance was created. App Check set up after
  `FirebaseFirestore.instanceFor` (or after the first use of Lite) is now used from the next request, and a replaced
  or removed provider stops being asked. An open listen or write stream keeps the token it opened with until it
  reconnects; streams are not restarted. No header is sent, and no provider is called, for a deleted app or for a
  provider that outlived its host (`appCheckProviderOutlivedHost`). A token whose provider was replaced, removed or
  outlived its host, or whose app was deleted or instance terminated, before the request went out (also while the
  request still waited for the ID token) is not sent.
- App Check: the provider call is bounded at 10 s. After that the request goes out without the App Check header (the
  ID token is unaffected), with one warning per instance, and that provider is not asked again for 60 s or until it
  answers: requests meanwhile go out at once, without the header. Before, a provider that never answered held every
  request. `terminate()` releases the calls still waiting for the provider at once.
- App Check: a forced refresh owed while the app had no provider is no longer passed to a provider set later.
- App Check: the log lines about a failed or throwing provider name the runtime type of its error, never its text.
- App Check: the wrapper no longer subscribes to the provider's `onTokenChanged` (nothing used it).
- A warning, once per instance, when a request carries the ID token or the App Check token in clear text
  (`sslEnabled: false`) to a host that is not this machine, such as a remote emulator. The request is not refused.

## 0.3.5

- README: the status line names the current version. No code change.

## 0.3.4

- The app's `FirebaseOptions.apiKeyHeaders` (an API key limited to an Android or Apple app) are sent with the API key
  over gRPC, to `firestore.googleapis.com` only. Nothing is sent by a browser build.
- The gRPC channel limits each response message to 17 MiB, the limit of the Android and Node SDKs (the backend
  stores documents of up to 16 MiB). Before, there was no limit: `package:grpc` allocates the length a message
  announces, so a server could make the client allocate up to 4 GiB. A larger message ends its call with
  `resource-exhausted`; the channel serves the next call. The limit is the `InboundLimitStream` of
  `_firebase_transport_grpc_dart`, copied.
- The `mockUserToken` claims of the emulator: an `iat` must be a whole number of seconds; `1.0` is sent as `1` on
  the VM and the web alike (it was `1.0` on the VM), and `1.5` throws an `ArgumentError` instead of giving
  `exp: 3601.5`. A claim JSON cannot encode throws an `ArgumentError` that does not quote it, instead of a
  `JsonUnsupportedObjectError`.
- The constraint on `firebase_app_dart` is `^0.2.4` instead of `^0.2.0`, the version this package is developed and
  tested with.

## 0.3.3

- `Settings` also refuses a host with NUL or another control character (U+0000 to U+001F, U+007F to U+009F), with the
  same `ArgumentError` that does not repeat the host. Such a host was not the production host for the `sslEnabled`
  rule, so `Settings(host: 'firestore.googleapis.com\x00x', sslEnabled: false)` was accepted.
- Web: the text of a failed request (`unavailable`, "Request failed with error: ..." of a REST call and "The stream
  request failed: ..." of a stream) no longer repeats a token that the error of the browser quotes. It goes through
  the same redaction as the errors of the Auth and App Check providers.
- That redaction also removes a UUID standing by itself, which is what an App Check debug token looks like (36
  characters, below the length of the rule for opaque tokens). A UUID that is a segment of a path, such as a
  document id, is kept. The redaction is only applied to the errors of the token providers and of the HTTP layer of
  the web transport, never to the messages of the backend or to document data.
- The instance of an app and database is found by a key that no other pair of names can produce. Before, the app `a`
  with the database `b/c` and the app `a/b` with the database `c` shared one, and `instanceFor` for the second
  terminated the running instance of the first (also in `lite.dart`). No valid database id contains a `/`.
- Tests only: the browser tests pin `credentials: 'omit'` and `redirect: 'error'` of the web transport's `fetch`,
  on the request it builds and against a server that answers 307 and reads cookies.
- The web and Lite (REST) transports put an IPv6 host in brackets in the URL: the emulator at `::1` port 8080 is
  `http://[::1]:8080`, no longer `http://::1:8080`. The gRPC transport already did. They refuse a zone id
  (`fe80::1%en0`) with an `ArgumentError`: browsers cannot use one in a URL. The gRPC transport keeps it.
- `Settings` also refuses a host with a leading `+`, and its `ArgumentError` for a bad host no longer repeats the host,
  which may hold a password.
- Dart-style names, all additive: `FirebaseFirestore.pendingWriteCount()` (beside `getPendingWriteCount()`),
  `setIndexConfigurationFromJson` (`setIndexConfigurationFromJSON` stays as a deprecated alias),
  `SetOptions.merge()` and `SetOptions.mergeFields(...)`, and `FirestoreErrorCode.fromCode(String)` (`unknown` for a
  string that is no code). `QuerySnapshot.size` is deprecated; use `length`.
- `Filter.or`, `Filter.and`, `FieldValue.arrayUnion` and `FieldValue.arrayRemove` take any `Iterable` and copy it.
- `FirebaseFirestore` gains `pendingWriteCount()` and `setIndexConfigurationFromJson`: a class that implements
  `FirebaseFirestore` (a hand-written fake) must add them.
- Docs: `FirestoreException.errorCode` is the way to branch on a failure, a transaction past its timeout and a bundle
  that cannot be loaded are reached through it, `Filter` is the preferred typed form of `where`, and every public
  stream says whether it is broadcast or single-subscription and whether it replays.
- A client that cannot reach the backend at all logs the warning "Could not reach Cloud Firestore backend" once,
  as the JS and Android SDKs do. Before, the message was only written at debug level, so it was not shown by
  default.
- The gRPC channel no longer records calls on the Dart timeline. With `package:grpc`'s
  `isTimelineLoggingEnabled` set, the stock channel recorded each call's metadata (the Auth and App Check
  tokens), requests and responses there, where DevTools and saved traces can read them. `grpc` is held to
  5.2.x because the channel copies grpc 5.2.0's `createCall`.
- The `:authority` of an IPv6 host is put in brackets, without its zone id (`[::1]:8080`, not `::1:8080`;
  `[fe80::1]` for `fe80::1%en0`).
- The connect timeout (15 s, as in the Android SDK) bounds the whole connection attempt: the TCP connection, the
  TLS handshake and the HTTP/2 settings. Before, it bounded only the TCP connection, so a server that accepted
  the connection and never answered the handshake held the attempt open indefinitely. A handshake that times out
  closes its connection.
- Connections are closed when they are no longer needed. Closing a TLS connection whose peer stopped reading
  gives up after 5 s; a connection gRPC refreshes keeps its live streams and its keepalive pings until those
  streams end; terminating the client closes every connection, including ones gRPC already replaced, so the
  isolate can exit at once.

## 0.3.2

- Several tabs can share one IndexedDB cache: `indexedDbCacheSettings(multiTab: true)` (a **preview**, off by
  default; Chrome only, tested with dart2js and dart2wasm). One tab is primary and uses the network; the others
  get their listeners' results and the acknowledgement of their writes through it, and another tab takes over
  when it closes or its lease (5 s) lapses. It uses the lease, rows and `localStorage` keys of the JS SDK's
  `persistentMultipleTabManager` and needs `window.localStorage` (`unimplemented` without it). A one-tab and a
  multi-tab instance on one cache refuse each other. Differences from JS: a secondary takes the lease at once when
  it hears a closing tab remove its state, and a page restored from the back/forward cache comes back with a
  terminated client. Not tested: a JS SDK tab beside a tab of this SDK, different users in the tabs,
  other browsers, a tab hidden for more than a few minutes; the handover between a hidden and a visible tab was
  tried by hand in Chrome only. The SQLite caches stay at one tab. See `docs/guides/web.md`.
- The package has the pub.dev topic `server`.

## 0.3.1

- `WebExperimentalLongPollingOptions` and the long-polling settings are supported, not experimental: the word
  "Experimental" in their names comes from the JS SDK and stays for compatibility with it and with FlutterFire.
- `getPendingWriteCount()` and `pendingWriteCounts()` are a supported extension, no longer experimental (the official
  SDKs have no equivalent). New tests: the count per user and after a change of user, with writes of several users,
  with the memory and the SQLite cache; the 250 ms throttle of the stream; a second client on the same SQLite cache,
  whose writes the stream shows at its next emission.
- Firestore Lite (`package:cloud_firestore_dart/lite.dart`) is supported, no longer experimental, and covered by
  the support policy like the main library. Its public API was compared export by export with the JS SDK's
  `firebase/firestore/lite`; `docs/guides/lite.md` lists every difference (all deliberate; the JS SDK's
  `firebase/firestore/lite/pipelines` is not ported) and what was verified: the emulator over gRPC and REST, and
  Chrome (dart2js and dart2wasm), never a production backend. New tests: batches with several kinds of writes and
  all-or-nothing failure, cursors from document snapshots and on several fields, aggregations over cursors, and
  converters in batches, transactions and cursor queries.
- The cache in your own storage (`package:cloud_firestore_dart/cache_store.dart`,
  `keyValueCacheSettings` over a `CacheStore`) is no longer experimental. What it stores is now a
  commitment: the format is versioned, a newer SDK migrates the store of an older one in the
  transaction that opens it, and a store written by a newer SDK is refused with
  `failed-precondition` (no downgrade; `clearPersistence()` starts over). The format of 0.3.0 is
  kept as a test fixture, and a format change without a new version and a migration fails the
  tests. Limits, stated plainly: one Firestore instance and one client per store (no primary lease,
  no coordination of tabs, isolates or processes), and the writes of each SDK transaction are held
  in memory until it commits. New guide: `docs/guides/custom_cache_store.md`; the format is
  described in `docs/keyvalue_cache_format.md`.
- An error thrown by a `CacheStore` (`get`, `scan` or `write`) is now treated as a database that is
  not available right now (`TransientDatabaseException`, with the store's error as its `cause`):
  the listen or write that needed it fails with `unavailable`, acknowledgements and remote changes
  are stored again later, and the client goes offline and tries the store again with a backoff.
  Before, the error was fatal for the client.
- `getPendingWriteCount()` on the key-value cache reads the pending batches once and then keeps the
  count; it read every batch on each call (10,000 pending writes: about 4 ms per call before,
  under 0.1 ms after the first).
- The key-value cache no longer counts deleted documents it skips in a collection scan as read,
  as the SQLite cache does; the count feeds the choice of a cache index.
- `mergeUnsentWrites` is no longer experimental: it is a supported opt-in extension that differs
  from the official SDKs (off by default; the backend ends with the same documents, rules and
  functions see fewer writes). Each merge rule of the guide is tied to a test, and new property
  tests compare random offline sequences with and without the setting on a model backend, on the
  emulator (SQLite, memory and key-value caches, with what the app sees after every write and the
  outcome of every write), against security rules, and with the merge at start killed at random
  points. The guide also documents that after a process kill a SQLite cache that is not an
  `ExclusiveDatabase` merges nothing until the row of the killed client is 30 minutes old.
- `mergeUnsentWrites`: a `set` (or an earlier merged write that became one) with a
  `serverTimestamp` on a nested field (`n.t`) followed by an `update` that deletes that field or
  a map above it is no longer merged. The timestamp creates the map `n`, which the delete leaves
  empty on the backend; the merged write did not create it, so `n` was missing. Found by a new
  property test of random offline sequences.
- `mergeUnsentWrites`: a merged write no longer carries the fields that a `serverTimestamp` of the
  newer write overwrites (for example `n.t` of the older write and a timestamp on `n` in the
  newer one). The backend ends the same; until it confirms the write, the value that
  `ServerTimestampBehavior.previous` shows under the pending timestamp is now the one it shows
  without the setting (it showed the older write's fields, or an earlier map). Found by a new
  test that compares the cache views with and without the setting after every offline write.
- `importJsSdkCache` and `deleteJsSdkCache` are no longer experimental. They are now tested in
  Chrome (dart2wasm and dart2js) against databases the real JS SDK wrote: every kind of write and
  value type reaches the backend with the same result as when the JS SDK sends it, the writes of
  several users each under their user and in their order, every JS schema version from 5 to 18,
  an import stopped at every step and run again (each write sent once), a JS tab still running
  (refused), 5,000 pending writes with 20,000 documents, and every kind of cache as destination.
- Fixed, JS SDK cache import: a failure while the imported writes were removed from the JS
  database could leave some batches removed without their `documentMutations` rows, which the JS
  SDK asserts on; the removal is now all or nothing. A `-0` in a JS write is kept (it was read as
  `0`). The cached documents are read and imported 2,000 at a time instead of all at once.
- Fixed, all platforms: a write stream that failed while acknowledgements of earlier writes were
  still being processed could be restarted before its failure was handled. Writes then went to
  the new stream before its handshake, and the rejected write was retried instead of being
  rejected. Seen when many pending writes, one of them rejected, are sent at once.
- Fixed, web (dart2js): a timestamp less than half a millisecond before a whole second was sent
  one second late, and the last second of year 9999 as year 10000 (which the backend did not
  answer). The web transport now writes timestamps as the JS SDK does.
- Web: the IndexedDB cache (`indexedDbCacheSettings()` of
  `package:cloud_firestore_dart/indexeddb_cache.dart`) is no longer experimental. The persistence
  suites that the SQLite, memory and key-value caches run (mutation queue, remote documents,
  targets, overlays, bundles, globals, the index managers, the local store, garbage collection,
  the query engine, the index backfiller) and the upstream spec tests, restarts included, now run
  on it in Chrome with dart2js and dart2wasm (`test/browser/web_indexeddb_*_test.dart`), and CI runs
  the check against the official JS SDK in Chrome, both ways, when the engine changes.
- Fixed, IndexedDB cache: an equality (or `in`, range, cursor) query whose value holds a map of two
  or more keys could miss a document whose cache index entry the JS SDK wrote with the map's keys
  in another order (the JS SDK encodes a map in the order of its JS object's keys). Such queries
  are no longer served from a cache index, and this SDK writes maps in one canonical key order.
- Fixed, IndexedDB cache: when another client takes the primary lease over (this tab was in the
  background long enough for its lease to lapse), the query listeners now get the
  `failedPrecondition` error that says the lease was lost, and every later call throws it, instead
  of the listeners stopping without an error and later calls failing with "The client has already
  been terminated". The same when another client deletes the database.
- Fixed, IndexedDB cache: removing a cached document (a delete from the backend, garbage
  collection) now also removes its cache index entries, so a query served by an index no longer
  looks up a document that is gone. Writes that reach the caches outside a persistence
  transaction run in a transaction of their own instead of failing on a read-only one.
- Fixed, IndexedDB cache: the rows are written as the JS SDK writes them. An empty bytes value was
  stored as `{}` and could not be read back; compiled with dart2js, timestamps were rounded to
  milliseconds (a time less than half a millisecond before a whole second was stored one second
  late, and the last second of year 9999 became year 10000, which could not be read back); and
  -0.0 was stored as `0`. Timestamps now keep their nanoseconds, -0.0 is written as `"-0"` and a
  `"-0"` the JS SDK wrote is read as -0.0.
- IndexedDB cache: a database of a schema version other than 18 is refused as before, and the
  error now says the cache was left as it is; for a newer version it says that a new schema
  version of the JS SDK needs a new release of this package.
- Web transport: a WebChannel back channel that stops delivering without failing is now made again, as the
  WebChannel of the JS SDK does. When the server answers a message of the client with the number of the last
  message it sent, and the client has not received that one, the client waits 6 seconds for data on the back
  channel and then requests it again from the last message it has. When the server answers that it has no back
  channel request at all, one sent more than 3 seconds before is made again at once.
- An unexpected error inside the client's internal queue now fails the queue for good, as the
  `AsyncQueue` of the JS SDK does: it is logged once with its stack (`INTERNAL UNHANDLED ERROR`),
  operations that wait for their turn fail with it, and later ones fail with
  `AsyncQueue is already failed`. Before, the client went on in a state nobody had checked. The
  errors of your own operations (a rejected write, a busy cache) stay with their caller and do
  not fail the queue; `terminate()` and `clearPersistence()` still work on a failed queue.
- Persistent cache indexes: a query served by a field index could miss a document that watch sent in a later
  snapshot with the same version as an earlier one, when the index had already been brought up to date for that
  version and the document's id sorted before the documents indexed last. Such a snapshot now makes the index read
  its documents again. The JS and Android SDKs have the same gap.

## 0.3.0

- Faster reads from the cache, with no change in results (100,000 documents, an M5 laptop):
  `orderBy(...).limit(20)` without a cache index 2.7 s to 0.37 s (the documents within the limit
  are selected before the view is built, instead of all being sorted and then removed one by one),
  a whole collection 742 to 401 ms (the first result is built in one pass), a filtered scan about
  13% faster (the key of a document comes from its row). A filtered scan over documents that exist
  only as pending writes is about 45% faster (the pending writes are decoded with less copying and
  filtered while they are read, instead of all being held first), an ordered limit of them about
  25% and a whole collection about 15% faster. Method and numbers in
  `docs/spikes/cache_read_profile.md`.
- Experimental: bring your own cache storage. `keyValueCacheSettings(store: ...)` of the new library
  `package:cloud_firestore_dart/cache_store.dart` keeps the persistent cache in any `CacheStore`,
  an ordered key-value store of bytes that the app implements (`open`, `close`, `get`, a range
  `scan`, and `write`, which applies a list of puts and deletes atomically and durably). The store
  needs no transactions: the SDK keeps the writes of each of its transactions in memory, reads
  through them, and hands them to the store in one `write` at commit, so a store on IndexedDB,
  whose transactions cannot stay open across the SDK's awaits, works as well as one on SQLite. The
  SDK lays out the whole cache on it in a format of its own: documents, pending writes, overlays,
  targets, LRU garbage collection, cache indexes, bundles.
  `package:cloud_firestore_dart/cache_store_testing.dart` has conformance checks for a store, and
  `example/cache_store/` three example stores (plain Dart with a log file, SQLite as a key-value
  table, and IndexedDB for the web). One instance uses a store at a time. Only apps that import
  the library carry the code.
- **Breaking** for code that switches over `LocalCacheSettings` exhaustively: there is a new
  subclass, `KeyValueCacheSettings`.
- Experimental, web: `indexedDbCacheSettings()` of the new library
  `package:cloud_firestore_dart/indexeddb_cache.dart` (only apps that import it carry the engine)
  stores the cache in IndexedDB in the format of
  the official Firebase JS SDK (database `firestore/<app>/<project>[.<database>]/main`, schema
  version 18, the same stores, keys and proto3 JSON rows), without SQLite: no `sqlite3.wasm` to
  download and no `openDatabase` function. A new database is created as the JS SDK creates it, an
  existing one of version 18 (left by a JS SDK app) is opened as it is, any other version is
  refused. Stored: the pending writes, the cached documents, the overlays, the targets, the
  globals, the collection parents, cache indexes (configuration, states and entries, with the JS
  SDK's own index value encoding, so indexes built by either SDK serve the other), bundles and
  named queries. Garbage collection runs on the JS SDK's sequence numbers and size accounting
  (`sizeBytes`); `indexAutoCreation`, `indexBackfill` and `mergeUnsentWrites` as in
  `PersistentCacheSettings`. One tab at a time: it takes the JS SDK's primary lease as a single JS
  tab does, refuses to start while another client holds a valid lease, and terminates when
  another client took the lease over while it was in the background. Throws an
  `UnsupportedError` off the web. `importJsSdkCache` and `deleteJsSdkCache` do nothing on an
  instance whose cache is that database.
- Experimental, web: `importJsSdkCache(firestore)` imports the IndexedDB cache of the official
  Firebase JS SDK (or of FlutterFire on the web) once, so that a web app switching to this SDK
  keeps the writes its users left pending: the pending writes of every user, in order, and the
  cached documents (not the targets, resume tokens, indexes or bundles). Exactly once across
  crashes; refuses while a JS tab may be open, for unknown schema versions (5 to 18 are read),
  when the cache already has pending writes of the same user, and with a memory cache unless
  `allowMemoryCache: true` (a reload would lose the imported writes).
  `deleteJsSdkCache(firestore)` deletes the JS database. A no-op off the web. See "Switching from the official JS SDK" in
  `docs/guides/web.md`.

- Docs only, no code change: the web (browser) support is now described as supported in Chrome
  (tested against the emulator; other browsers untested) instead of experimental.
- Experimental, not in the official SDKs, off by default: `mergeUnsentWrites` on
  `PersistentCacheSettings` and `MemoryCacheSettings` merges a write into the pending write of its
  document when that one was not sent yet and the two have the same result on the backend, so a
  document edited many times offline keeps one pending write (see "Merging repeated offline
  writes" in `docs/guides/offline_persistence.md` for the conditions and what rules and triggers
  no longer see). The writes already queued when an instance starts with the setting on (from an
  earlier session, or queued with it off) are merged once at start by the same rules, in
  transactions of 500 writes between the app's operations and before any write is sent; an
  interrupted merge resumes at the next start.
- With many pending writes, a query of a collection reads only the pending writes of that
  collection instead of every pending write of the user (a collection of 10 among 1,000,000
  pending writes: 128 ms to 0.07 ms), and an index fill run reads only the next pending writes of
  its collection group (schema 20 adds an index on the overlays, built once on open: about 1 s for
  1,000,000 pending writes). The local store also forgets the keys of a batch once it is
  acknowledged or rejected.
- An index fill run of a collection group spread over many collections no longer reads every
  collection of the group when few cached documents changed since the last run: those are read
  in read time order and the ones of the group kept (one run of 50 documents with 100,000
  pending writes in 10,000 collections: about 1.1 s to 15 to 60 ms, now about the same as with
  10,000 pending writes).
- Experimental: `FirebaseFirestore.getPendingWriteCount()` and `pendingWriteCounts()` give the
  number of write batches the backend has not acknowledged yet, and a throttled stream of it, to
  show the progress of a sync after a long time offline. The official SDKs have no equivalent.
  See "Writes waiting for the backend" in `docs/guides/offline_persistence.md`.
- Cache indexes, not in the official SDKs: `PersistentCacheSettings(indexAutoCreation: true)` turns
  automatic index creation on from the start of every instance (no `enableIndexAutoCreation()`
  call needed), `PersistentCacheSettings(indexBackfill: IndexBackfillSettings(documentsPerRun:,
  interval:, initialDelay:))` sets the background fill rate (default 50 documents a minute, as
  before), and `persistentCacheIndexManager.fillIndexes({maxDocuments})` fills the indexes now, in
  runs of 100 documents between the other operations. `PersistentCacheSettings.toString()` lists
  the new fields.
- Acknowledging one of many pending updates of a document with a `serverTimestamp` or `increment`
  no longer applies all the remaining updates again: the overlay is recalculated from a summary
  of them that the previous acknowledgement kept (100,000 updates: 623 ms to 0.16 ms per
  acknowledgement in the local store). The local views stay the same.
- The copied SQLite openers are gone from `example/`: `sqlite_database.dart`,
  `sqlite_database_web.dart` and `sqlite_opfs_worker.dart`. Since 0.2.0 apps use
  [`cloud_firestore_dart_sqlite`](https://pub.dev/packages/cloud_firestore_dart_sqlite)
  (`sqliteOpener`, `openWithMemoryFallback`, `runOpfsWorker`), which holds the same code; the
  examples, the tests and the browser tests of this package now use it too.
- Development only: the `sqlite3` dev dependency allows 2.7.3 to 3.x, like
  `cloud_firestore_dart_sqlite`, and the tests no longer import `package:sqlite3/open.dart`
  (gone in 3.x). The lock file and the browser tests' `sqlite3.wasm` move to 3.9.1, now that
  `cloud_firestore_dart_sqlite` 0.1.1 waits for every queued IndexedDB write (the IndexedDB crash
  test lost acknowledged transactions on 3.9.1 before).
- A query with `limit` served by a cache index reads only the documents of its window when the
  last document of the window has pending writes that the index already holds, instead of every
  match (an `orderBy.limit(10)` on 100,000 pending documents: about 2 s before).

## 0.2.0

Breaking: the public API takes the names and shapes of FlutterFire's `cloud_firestore` and of
Dart, instead of those of the Android SDK. The implementation did not change. Every change, with
its FlutterFire equivalent, is in
[docs/api_migration_0_2.md](https://github.com/long1eu/firebase_dart_sdk/blob/main/docs/api_migration_0_2.md).

- `Firestore` is `FirebaseFirestore` and `FirestoreSettings` is `Settings` (the old names stay as
  deprecated aliases); `instanceFor(databaseId: ...)`; `FirebaseFirestore.instance` creates the
  default instance when there is none.
- `snapshots()`, `snapshotsInSync()` and `data()` are methods; `get([GetOptions])`;
  `snapshots({includeMetadataChanges, source})` replaces `getSnapshots` and
  `getSnapshotsWithOptions`.
- One `where`, `orderBy(field, descending: ...)`, `Filter(field, isEqualTo: ...)`,
  `update(Map<Object, Object?>)` with `String` or `FieldPath` keys, `SetOptions(merge: ...,
  mergeFields: ...)`, `withConverter(fromFirestore: ..., toFirestore: ...)` and
  `findNearest` with named arguments replace the Java-style overloads and options objects.
- `DocumentSnapshot.get(field)` takes a `String` or a `FieldPath`; the typed getters
  (`getString`, `getInt`, ...) are gone. `DocumentSnapshot.reference`, `DocumentChange.doc`,
  `QuerySnapshot.size`, `FieldPath(...)`, `FieldPath.fromString`, `FieldPath.documentId`.
- Errors are `FirestoreException`, which extends `FirebaseException` and implements
  `Exception`: `code` is FlutterFire's string (`'not-found'`), `errorCode` the
  `FirestoreErrorCode` enum.
- As in FlutterFire, `firestore.settings = ...` and `useFirestoreEmulator(host, port)` work until
  the first use of an instance: the instance starts at its first use, or at once when
  `instanceFor` got settings. After that they throw a `FirestoreException` with
  `failed-precondition`. `runTransaction` takes a `timeout` (30 seconds by default).
- A new instance of an app name and database waits for a terminated instance of the same ones to
  close its cache, also after `await app.delete()`.
- Fixes: `VectorQuery.get` applies the converter of its query; `QuerySnapshot.docChanges`
  includes metadata-only changes when the listen asked for them; the settings of an instance
  can be read back (`FirebaseFirestore.settings`); `LogLevel.info`, which logged like `warn`,
  is removed.
- Docs: the SQLite openers are in the new companion package `cloud_firestore_dart_sqlite`
  (`sqliteOpener`); the doc comment of `OpenDatabase` and `example/README.md` point there. The
  copies in `example/` stay for the tests of this package.

## 0.1.1

Documentation and examples only. The library behaves exactly as in 0.1.0; the only code
change is the version it reports (`Version.sdkVersion`).

- **API reference:** doc comments with compiling samples across the public API: `Firestore`,
  references, queries, snapshots, writes, transactions, batches, field values, error codes and
  the value types.
- **New examples** in `example/`: `cookbook/` (18 task-shaped programs), `performance/`
  (four programs on indexes, cache size and bundles), `error_handling.dart` and `logging.dart`.
- **README:** links to the new guides in the
  [repository](https://github.com/long1eu/firebase_dart_sdk/tree/main/docs/guides): Flutter,
  web, servers, cookbook, error handling, troubleshooting, performance and a guide for AI
  coding agents.
- **Corrections:** `example/sqlite_database.dart` says that it needs `sqlite3` 2.x (it does not
  compile with 3.x), and `example/lifecycle.dart` names the right default log level (`warn`).

## 0.1.0

First release under the new name. This package was published as `cloud_firestore_vm` (last
version 0.0.7, April 2020); it is the same code base, revived and brought forward to roughly
the behaviour of the current Android and JS SDKs. One entry covers the whole revival.

The published package contains `lib/` and `example/`. Tests, tooling and design notes (the
`test/`, `tool/` and `docs/` paths mentioned below) are in the
[repository](https://github.com/long1eu/firebase_dart_sdk).

How this was verified:

- Unit tests, the spec tests shared with the JS and Android SDKs, and integration tests against
  the local Firestore emulator. Against production Firestore only the verification kit
  (`tool/verify_production`) was run, on a Standard edition database: 13 of its 15 checks
  passed in one run and 2 were skipped (one needs an Enterprise edition database, the other a Web
  API key with anonymous sign-in). An earlier run found the -0.0 bug of the web transport that is
  fixed in this version.
- Features of the Enterprise edition (BSON value types, Pipelines) were run against the
  emulator in Enterprise edition only.
- Web support is experimental: it was run in Chrome only, against the emulator only, with a
  memory cache or the opt-in SQLite cache in IndexedDB (browser tests, and the standard
  integration suite on the VM over the web transport).
- On the VM: macOS, Ubuntu x64 (CI) and Debian arm64 (a container: unit tests, the standard
  integration suite, SQLite shared by two isolates and by two processes, the connectivity
  detector against a real interface change). Windows was not run. The SQLite opener of the
  example falls back to `libsqlite3.so.0` on Linux systems without `libsqlite3-dev`.

### Renamed packages

- **License:** Apache-2.0 (see `LICENSE` and `NOTICE`). `cloud_firestore_vm` and the two
  internal `_vm` packages were licensed under BSD-3-Clause.
- `cloud_firestore_vm` is now `cloud_firestore_dart`: import
  `package:cloud_firestore_dart/cloud_firestore_dart.dart`.
- `firebase_core_vm` is now `firebase_app_dart` (`FirebaseApp`, `FirebaseOptions`, ... keep
  their names).
- `_firebase_database_collection_vm` is folded into this package and `_firebase_internal_vm`
  into `firebase_app_dart`; neither is a separate dependency any more.
- The Flutter example app is replaced by command-line examples, one per topic, in `example/`
  (including a complete `package:sqlite3` opener for offline persistence); they run against the
  Firestore emulator.
- Migration guide with before/after code:
  [docs/migrating_from_vm_packages.md](https://github.com/long1eu/firebase_dart_sdk/blob/main/docs/migrating_from_vm_packages.md).

### Breaking changes

Requirements:

- Dart 3.8 (`sdk: ^3.8.0`, required by `grpc` 5) with sound null safety; dependencies updated
  to the current majors (`grpc` ^5.1.0, `protobuf` ^6.1.0, `rxdart`, ...). Values that can be
  missing are nullable: `DocumentSnapshot.data` is null for a missing document and field values
  are `Object?`.

API changes that need code changes:

- `DocumentReference`, `CollectionReference`, `Query`, `DocumentSnapshot`,
  `QueryDocumentSnapshot`, `QuerySnapshot` and `DocumentChange` are generic in the type of the
  document data (see typed data converters under Added). Code that uses the references returned
  by `Firestore` keeps compiling (they are `...<Map<String, Object?>>`); a bare type annotation
  such as `DocumentSnapshot` now means `dynamic` data.
- `Firestore.instanceFor` (new) and the deprecated `getInstance` return the `Firestore` instead of
  a `Future<Firestore>`, like Firestore Lite, the JS, Android and FlutterFire SDKs. The instance
  initializes in the background as the first task of its queue: it waits for the first user of
  the auth provider, opens and migrates the cache, and starts the local and remote stores, and
  every operation runs after that. A failed initialization (the opener throws, a migration fails)
  is reported by the operations of the instance instead of by `instanceFor`. A new `FirebaseApp`
  with the name of a deleted one gets its instance at once; it opens the cache once the instance
  of the deleted app has closed it. `await Firestore.instanceFor(...)` keeps compiling.
- `Firestore.databaseId` is the database name as a `String` (as FlutterFire's), no longer the
  `DatabaseId` model; the new `Firestore.projectId` gives the project. The same in Firestore
  Lite.
- `Database.file` (a `dart:io` `File`) is replaced by `Database.path` (a `String`), so the
  persistence interface no longer needs `dart:io`. Implementations of `Database` must rename
  the getter.
- `FirebaseApp.setDataCollectionDefaultEnabled` (`firebase_app_dart`) now takes a required
  named `enabled` parameter.
- Narrowed public API (internals that leaked through the barrel or as public members):
  - No longer exported: `ConflictAlgorithm`, `maxVectorQueryLimit`, `maxVectorQueryDimensions`.
    From `util/database.dart` only the SQLite opener contract stays public: `Database`,
    `OpenDatabase`, `OnConfigure`, `OnCreate`, `OnOpen`, `OnVersionChange` (now documented).
    `UnaryFilter` / `CompositeFilter` were already not exported; the API golden listed them by
    mistake.
  - No longer reachable from `package:cloud_firestore_dart/cloud_firestore_dart.dart` (they are
    library private; the SDK itself uses them through extensions that the public libraries do
    not export). None of the classes below has a public constructor any more, so they cannot be
    subclassed outside the SDK (`implements` for a test double still works): `Firestore(...)`
    constructor, `Firestore.newInstance`, `client`,
    `scheduler`, `dataConverter`, the `DatabaseId` model of `databaseId` (`Firestore.databaseId`
    is now the database name as a `String`, as in FlutterFire; with the new `Firestore.projectId`
    it replaces the model), `validateReference`; `Query.query`;
    `QuerySnapshot.snapshot`; `DocumentSnapshot.document`; `DocumentReference.key`;
    `SetOptions.fieldMask`; `FieldPath(...)` unnamed constructor, `internalPath`, `reserved`,
    `documentIdInstance` (use `FieldPath.documentIdField`); `FieldValue.elements`, `methodName`
    and the `isDelete` / `isServerTimestamp` / `isArrayUnion` / `isArrayRemove` /
    `isIncrement` / `isMinimum` / `isMaximum` getters; `AggregateField.alias`; the
    `AggregateQuery` and `AggregateQuerySnapshot` constructors; the `LoadBundleTask`
    constructor, `setResult`, `setException`, `updateProgress`;
    `LoadBundleTaskProgress.forInitial` / `forSuccess`; `FirestoreErrorCode.fromValue`;
    `Timestamp.validateRange`; and the constructors of `DocumentReference`,
    `CollectionReference`, `Query`, `DocumentSnapshot`, `QueryDocumentSnapshot`, `QuerySnapshot`,
    `DocumentChange` (with `changesFromSnapshot`), `Transaction`, `WriteBatch`, `VectorQuery`,
    `VectorQuerySnapshot` and `PersistentCacheIndexManager`. `package:cloud_firestore_dart/lite.dart`
    hides the same members of the classes it shares with the main library (`FieldPath`,
    `FieldValue`, `SetOptions`, `AggregateField`, `Timestamp`).

Behaviour changes without a compile error:

- Read-write transactions no longer fail with "Every document read in a transaction must also
  be written": documents that were read but not written are sent as `VerifyMutation`s at commit
  (upstream ef38ef7), so the transaction retries if they changed.
- Operations on a terminated instance fail with a `FirestoreError` with the code
  `failedPrecondition` and the message "The client has already been terminated." (as the JS SDK;
  it was an `ArgumentError` "The client has already been shutdown"). The error always arrives
  through the returned `Future`, as the first event of a `Stream` (which then closes;
  `snapshotsInSync` used to stay silent) or through the `LoadBundleTask`, never as a
  synchronous throw. Builders that do no I/O (`collection`, `doc`, `batch`, `where`, ...) and
  committing an empty `WriteBatch` keep working, as upstream.
- Default transaction attempts changed from 6 to 5 (now `TransactionOptions.defaultMaxAttempts`).
- Read-only transactions (`TransactionOptions(readOnly: true)`, new in this release) run on the
  backend: they read one snapshot, commit nothing and are not run again when documents change.
  Revisions of this package before the release verified the documents at commit and retried;
  code written against those sees the snapshot instead. See Added.
- Arguments are validated in every build mode, not only with asserts: a collection path with an
  even number of segments, a `cacheSizeBytes` below 1 MB with persistence, a `GeoPoint` or
  `Timestamp` outside its range when it is written or used in a query. `firestore.doc('')`,
  a document path that is only a slash and `collectionGroup('')` throw an `ArgumentError`
  (they were accepted). Details under Fixed.
- Settings and input are validated more strictly (from a security review):
  - `FirestoreSettings` throws an `ArgumentError` for `sslEnabled: false` with the production
    host in every build mode (it was an `assert`, which release builds drop, so the auth token
    could be sent without TLS), whatever the case of the host or a trailing dot.
  - `FirestoreSettings.host` must be a host name or IP address: an empty value or one with
    `/`, `@`, `?`, `#`, `\` or whitespace is an `ArgumentError` (a value such as
    `firestore.googleapis.com@other.example` made the web transport talk to the other host).
  - Bundles are treated as untrusted input: a length prefix has to be at most 10 plain decimal
    digits, an element is at most 64 MiB, values and filters
    may be nested at most 100 levels, and fields of the wrong JSON type are reported as an
    invalid bundle. A stream without a valid element is rejected at once instead of being
    buffered, and elements that arrive in small chunks are no longer re-copied per chunk.
  - Over REST (Firestore Lite on the web, and the single calls of the web transport) a document
    or collection path with a `.` or `..` segment fails with `invalid-argument` before anything
    is sent: the URL resolved such segments, so the request went to another path (or project)
    with the credentials of this one. The gRPC transport sends the path as data, and the
    backend rejects these ids.
  - The bundle inside a snapshot JSON (`DocumentSnapshot.fromJson`, `QuerySnapshot.fromJson`)
    needs the same plain decimal length prefix as `loadBundle` (a sign, white space or a hex
    prefix was accepted), and its errors quote at most 200 characters of the input.
  - Decimal128 values are parsed, compared and hashed in linear time: a value with a million
    digits (in a bundle or a snapshot JSON) took seconds to minutes and blocked the isolate.
    The accepted strings and the order are unchanged.
  - `clearPersistence()` that empties a cache other clients still use quotes the table names it
    reads from the file: a table named by another process could run SQL (for example attach and
    create another file with the permissions of this process).
- The local evaluation of queries and transforms follows the backend where 0.0.7 (and the JS
  and Android SDKs) did not; details under Fixed:
  - `whereIn`, `whereNotIn`, `arrayContains`, `arrayContainsAny`, `arrayUnion` and
    `arrayRemove` compare numbers by value (`1` is `1.0`), whatever their type.
  - `<`, `<=`, `>` and `>=` do not match `null` and `NaN`.
  - A cached document that the client matches for a query but the backend does not return is
    dropped from that query's view once the backend confirms that it exists, instead of
    keeping the listener in `isFromCache`.
  - A write that is acknowledged without changing the document on the backend (a re-sent
    write) is applied to the cached document.
- Idle stream timeout changed from 10 seconds to 1 minute (as Android).
- A clean close of a stream by the server is now reported as `UNAVAILABLE` and retried instead
  of being ignored (fixes a start hang).
- `TransformMutation` is removed: field transforms are folded into set/patch mutations
  (`update_transforms`). Stored legacy transform writes are squashed on load by the local
  serializer.
- Locally mutated documents carry `SnapshotVersion.none`, as upstream.
- The SQLite schema goes from version 8 to 17 (bundle tables, read times on remote documents,
  document overlays, the tables of the persistent cache indexes, two lookup indexes, and the
  client lease tables of version 15, the globals table of version 16, ported from the JS and
  Android SDKs, which keep a session token there; nothing uses it yet, as upstream; and the
  `document_type` column of version 17 (Android 26.0.1), with which queries skip deleted
  documents; rows from older versions get it the first time they are read; see index-free queries, document overlays and persistent
  cache indexes under Added, and the primary client under Fixed). The migration
  runs through the opener's `onUpgrade` callback on the first open; pending writes are
  converted to overlays the first time the client starts. A cache written by
  `cloud_firestore_vm` 0.0.7 (schema 8) is migrated with its documents, targets (reused: the
  canonical ids did not change), pending writes (legacy transform writes are folded into the
  preceding write) and collection parents. Covered by a test on a schema 8 database
  reconstructed from the 0.0.7 sources, and by a migration test from every intermediate schema
  version.
- With overlays, array transforms (`arrayUnion` / `arrayRemove`) keep their local result until
  the write is acknowledged instead of being re-applied on top of newer server data (as
  upstream).
- `Timestamp.fromDate` / `toDate` are microsecond-accurate (they truncated to milliseconds), also
  on the web up to the end of the `Timestamp` range; results for millisecond inputs are unchanged, and `DateTime` values written to documents keep
  their microseconds. `Timestamp.now()` still has millisecond precision.
- `Blob.bytes` returns a copy.
- `FirebaseApp.persistenceKey` (`firebase_app_dart`) now uses URL-safe base64 without padding;
  keys computed by older versions differ.

Deprecated, still working:

- `Firestore.getInstance` (use `instanceFor`), `Firestore.shutdown` (use `terminate`),
  `document` (use `doc`), `DocumentSnapshot.reference` (use `ref`), `QuerySnapshot.documents` /
  `documentChanges` (use `docs` / `docChanges`), `FieldPath.documentId()` (use
  `documentIdField`), `Source.defaultSource` (use `serverAndCache`). `FirebaseFirestore` and
  `Settings` are typedefs of `Firestore` and `FirestoreSettings`.

### Added

- `example/sqlite_database.dart`: `sqliteOpener(directory, pageCacheMb: ...)` sets SQLite's page cache size
  (`PRAGMA cache_size`). The client keeps SQLite's default, as the Android SDK does; the offline persistence guide
  has measurements and a recommendation.
- Recovery from a cache that is not available for a while, as in the JS SDK: a `Database` can throw the new
  `TransientDatabaseException` (the example openers do for SQLite's busy, locked, I/O and full-disk errors, and on the
  web when IndexedDB fails to store a transaction). A listen or write that can not be stored then fails with
  `unavailable`; an acknowledgement, watch update or user change that can not be stored takes the client offline and
  is retried with a backoff until the cache works again. Before, such an error failed the operation that ran into it
  and could leave the client stuck. Verified with the shared recovery spec tests (simulated failures); not run against
  a real failing disk.
  An operation that is retried and itself runs into the failing cache again (an acknowledgement that is stored, after
  which reading the next write fails) no longer runs twice or drops the operation it queued, and the retries back off
  instead of looping without delay.
  A cache that reads but does not write (a full disk) no longer makes the client reconnect, download the same changes
  and fail to store them in a loop: after a failure, the next one waits for the backoff until a remote event or an
  acknowledgement was stored again. A write that can not be read from the cache is probed with that read, so the
  network stays offline until it works.
  `TransientDatabaseException.toString()` names the type of its `cause` instead of repeating it: the string of a
  `SqliteException` holds the statement and its arguments (document contents, paths, user ids), and Firestore puts
  this exception into the `unavailable` error the app gets and into a warning in its log.
- Authentication with ready-made token providers from the new `firebase_auth_providers_dart`
  package of this repository (Firebase Auth user sign-in over REST, service accounts, Application
  Default Credentials); see the README section "Authentication". `test/integration_auth` shows a
  signed-in user's token reaching Firestore over gRPC, the web transport and Firestore Lite, the
  streams restarting on a user switch and access ending at sign-out. Emulators only.

Queries and aggregations:

- Queries: `!=` / `not-in`, composite `Filter.or` / `Filter.and` (OR queries), multiple
  inequality filters, `limitToLast`, arrays in `whereIn` values.
- `Query.where` also takes a field with FlutterFire-style named arguments:
  `where('age', isGreaterThanOrEqualTo: 18, isLessThan: 65)`, `where(FieldPath.documentIdField,
  whereIn: [...])`, `isNull: true/false`. `where(Filter)` keeps working (the parameter is now
  `Object`: a `Filter`, a `String` field or a `FieldPath`). Unlike FlutterFire, a call with a
  field and no non-null named argument throws an `ArgumentError` instead of returning the query
  unchanged.
- Aggregations: `count()`, `sum`, `average` through `RunAggregationQuery`.
  `Query.aggregateWithAliases({'total': AggregateField.sum('price')})` runs aggregations with
  user-chosen aliases, as JS `getAggregateFromServer`; `AggregateQuerySnapshot.data()` returns
  the results keyed by alias (also exposed as `AggregateQuery.aliases`).
- Vector values and `Query.findNearest` (server only).

Data types:

- Typed data converters: `FirestoreDataConverter<T>` (with `FirestoreDataConverter.from`),
  `SnapshotOptions`, and `withConverter<T>` / `withoutConverter()` on `DocumentReference`,
  `CollectionReference` and `Query`. `set` / `add` / `WriteBatch.set` / `Transaction.set` take
  `T`, `data` returns `T`; a converter of a nullable type may return null, and snapshot equality
  takes the converter into account. `runTransaction<T>` is generic in its result.
- BSON value types for Enterprise edition databases: `MinKey`, `MaxKey`, `Int32Value`,
  `Decimal128Value`, `BsonObjectId`, `BsonTimestamp`, `RegexValue`, and BSON binary data as a
  `Blob` with a subtype (`Blob.bsonBinary`, `Blob.subtype`). They can be written, read (with
  typed `DocumentSnapshot` getters such as `getInt32Value`), filtered and ordered, and the local
  cache sorts them like the backend. `Blob.fromJson` accepts a `subtype`. Until now a
  document with such a field was read as a map like `{'__int__': 5}`.
  `AggregateQuerySnapshot.getDouble` / `getInt` convert a `Decimal128Value` sum or average, and
  a plain map with a reserved key used as a query value or as an `arrayUnion` / `arrayRemove`
  element (for example `{'__int__': 5}`) is read as the BSON value, so that the local cache
  evaluates the query like the backend. Verified on the Enterprise edition emulator only.
  `Decimal128Value` throws a `FormatException` for a string that decimal128 can not hold
  exactly, as the backend rejects such a value: more than 34 significant digits (leading zeros
  and trailing zeros that carry no digit do not count), anything above `9.99...9e6144`, or a
  last digit below `1e-6176` (`1e6145`, `1e-6177` and `15e-6177` are rejected; `1e6144`,
  `1e-6176` and `1.` with 40 zeros are fine). A stored value is read as it is. The other SDKs
  accept any decimal string and round it to a 128-bit binary float.
- Value helpers from the JS SDK: `Timestamp.fromMillis` / `toMillis`, `Blob.fromBase64String` /
  `toBase64`, and `toJson` / `fromJson` on `Timestamp`, `GeoPoint`, `Blob` and `VectorValue` in
  the JS `toJSON()` shape (so `jsonEncode` works on them).
- `ServerTimestampBehavior` is exported.

Transactions and writes:

- Read-only transactions of the backend: `TransactionOptions(readOnly: true)` starts a read-only
  transaction on the server with its first read. Every read sees one snapshot of the database:
  documents with `Transaction.get`, and (new) queries and aggregations with
  `Transaction.getQuery` and `Transaction.getAggregate`. `TransactionOptions.readTime` reads
  the database as it was at a past time. Nothing is committed and the callback is not run again
  for conflicts. (Before, the documents read were verified at commit with `VerifyMutation`s and
  the transaction retried; the `verify` write is still used for documents that a read-write
  transaction reads without writing.) Over the web transport they use the REST verbs
  `beginTransaction` and `rollback`. Emulator-verified only.
- Transaction retry with exponential backoff and `TransactionOptions(maxAttempts)`.
- `FieldValue.maximum` / `FieldValue.minimum`.

Listeners, cache and lifecycle:

- `Firestore.waitForPendingWrites`, `terminate`, `snapshotsInSync`.
- Cache settings (`PersistentCacheSettings`, `MemoryCacheSettings`), `ListenSource.cache` and
  `SnapshotListenOptions`.
- Persistent cache indexes (the client-side index engine of the Android and JS SDKs):
  `Firestore.persistentCacheIndexManager` with `enableIndexAutoCreation()`,
  `disableIndexAutoCreation()` and `deleteAllIndexes()`, and the deprecated
  `Firestore.setIndexConfiguration(json)`. Queries against the SQLite cache are served from an
  index when one matches (all operators, `in` / `not-in`, array membership, OR queries, cursors,
  limits), merged with the documents that are not indexed yet; indexes are filled in the
  background. Schema versions 12 and 13 add the tables. Not available with a memory cache.
  The stored index entries differ from the Android SDK's in two places where its encoding
  returns wrong results (references of different depths, BSON timestamps past 2^31 seconds).
- `Firestore.clearPersistence()`: deletes the local SQLite database (and its `-journal`, `-wal`,
  `-shm` files) of a terminated instance. It fails with `failedPrecondition` while the instance,
  or a newer instance of the same app and database, is running, and is a no-op for memory
  persistence.
- Index-free queries (upstream 21.3.0): queries that were synced before are executed from their
  cached result plus the documents read since then, instead of a full collection scan (SQLite
  schema version 10: read time columns on `remote_documents`). Older versions of the port can
  still open the database, and a later upgrade discards the data they could not maintain.
- Document overlays (upstream 24.0.0): the local view of documents with pending writes is stored
  as one overlay per document instead of replaying the whole mutation queue on every read and
  query (SQLite schema version 11).
- Data bundles and named queries (`loadBundle`, `loadBundleStream`, `getNamedQuery`), including
  bundles with `OR` composite filters.
- Snapshot serialization (JS SDK `toJSON()` / `documentSnapshotFromJSON()` /
  `querySnapshotFromJSON()` / `onSnapshotResume()`): `DocumentSnapshot.toJson()`,
  `QuerySnapshot.toJson()`, `DocumentSnapshot.fromJson()`, `QuerySnapshot.fromJson()`,
  `Firestore.documentSnapshotsFromJson()` and `Firestore.querySnapshotsFromJson()`. The JSON
  holds the snapshot as a bundle string; resuming a query listen sends the snapshot's read time
  to the backend. Also `DocumentReference.toJson()` / `DocumentReference.fromJson()`. The JSON
  and bundle formats are checked against the JS SDK (13.3.0) and firebase-admin by
  `test/integration/.../js_interop_test.dart` (needs `tool/interop`). A serialized snapshot
  keeps empty blobs and `-0.0`.

Emulator and logging:

- `FirestoreSettings.withEmulator(host, port, mockUserToken: ...)` (and the `mockUserToken`
  setting): a token string or a map of claims, encoded as an unsigned JWT like
  `connectFirestoreEmulator` of the JS SDK, sent as the bearer token to the emulator. It can only be
  set through `withEmulator`; settings that have a token and are pointed at another host throw an
  `ArgumentError`, so the unsigned token is never sent to production. A token with an empty `sub`
  uses `user_id` for the user.
- `Firestore.setLogLevel(LogLevel)` with the six levels of the JS SDK: `verbose`, `debug`,
  `info`, `warn` (the default), `error` and `silent`; also in Firestore Lite.
  `setLoggingEnabled` still works.
- `Firestore.app`, an alias of `Firestore.firebaseApp` under the name the JS SDK and FlutterFire use.

Pipelines (preview):

- Firestore Pipelines as a **preview** in a separate library,
  `package:cloud_firestore_dart/pipelines.dart`: `firestore.pipeline()` with the sources
  `collection`, `collectionGroup`, `database`, `documents`, `literals` and `createFrom(query)`, the
  stages `where`, `select`, `addFields`, `removeFields`, `sort`, `limit`, `offset`, `aggregate`,
  `distinct`, `findNearest`, `sample`, `union`, `unnest`, `replaceWith` and `rawStage`, and
  expressions for comparisons, logic, math, strings, arrays, maps, timestamps and vectors.
  Pipelines need an Enterprise edition database and are always executed by the server (no
  cache, no offline support, no listeners). The API is experimental and may change. Tested
  with the unit suite and an Enterprise edition emulator only.
- The preview also has the write stages `update`, `delete`, `insert` and `upsert` with
  `execute(atomic: true)`, variables and subqueries (`define`, `variable`, `subcollection`,
  `toArrayExpression`, `toScalarExpression`), lambda functions (`arrayFilter`,
  `arrayTransform`), `switchOn`, `nor`, and `PipelineSnapshot.explainStats`.
  `createFrom(query)`, `createFromAggregateQuery` and `createFromVectorQuery` convert the
  classic queries; `example/pipelines.dart` shows the API. A converted query returns what the
  classic query returns in two cases where the pipeline functions behave differently (the JS and
  Android SDKs do not add these checks): `!=` and `not-in` do not match a null value, and
  `array-contains` / `array-contains-any` skip a field that is not an array instead of failing
  the pipeline. Known difference: a cursor on a field that holds values of several types only
  returns the documents whose value has the type of the cursor value.
  Pipeline results return BSON values as their value classes.
- `documents()` rejects a path given twice, as the JS SDK does.
- `rawStage` takes aggregate functions and orderings as arguments, also as values of a map
  argument, as Android's `RawStage` does.
- `literals` rejects, as the JS and Android SDKs do, an empty field name at any depth of a
  document, and names the field of a `FieldValue` sentinel in its error.
- Also in the preview: `Pipeline.search` with `documentMatches` and `score`; window functions
  with `Pipeline.addWindowFields`, `WindowSpec`, `WindowFrame`, `WindowFunction`, `rank()` and
  `AggregateFunction.over` (beta upstream; the emulator rejects search and window functions, so
  both are checked for their encoding only); `Transaction.execute(pipeline)` in read-only
  transactions; typed `PipelineExplainOptions` for `Pipeline.execute`; `Expression.arraySum`,
  `Expression.log10`, more key/value pairs for `Expression.mapSet`, and `pipelineResultEqual`.
  The surface has every symbol of the JS `firestore-pipelines` API, in Dart shape.

Firestore Lite (experimental):

- A second entry point, `package:cloud_firestore_dart/lite.dart`: the counterpart of
  `firebase/firestore/lite` of the JS SDK. A client without local cache, listeners and sync
  engine, where every call is one request and one response: `ref.get()`, `set` / `update` /
  `delete`, `collection.add`, write batches, `runTransaction` (also read-only, with queries),
  queries (`where`, `orderBy`, `limit`, `limitToLast`, cursors, collection groups), `count` /
  `sum` / `average` aggregations with aliases, converters and `terminate()`. Its classes have the names and the shape of the
  main library's (`Firestore`, `DocumentReference`, `Query`, ...), without streams, snapshot
  metadata, `Source` and cache settings; the value types are shared. It uses gRPC on native
  platforms and REST without WebChannel on the web, with the Auth and App Check tokens of the
  app and the emulator settings (`withEmulator`, `mockUserToken`). A program that only imports
  it does not contain the sync engine, the local store or the SQLite layer. The API is
  experimental and may change. See the README section and `example/lite.dart`.

Networking:

- A built-in connectivity detector on the VM. While a stream is failing, the client watches the
  addresses of the network interfaces (and the clock, for a wake-up from sleep) and restarts
  its streams at once when the connectivity may be back, instead of waiting for the backoff. It
  only speeds up recovery: it never declares the client offline, and it has no timer while the
  streams work. An app that feeds `PlatformDependencies.onNetworkConnected` itself replaces it.
  Tested on macOS only.
- App Check: the token of the app's App Check provider is sent in the `x-firebase-appcheck`
  header. When the provider throws, requests are sent without the header and a warning is
  logged, as the JS and Android SDKs behave (their App Check SDKs report failures with a
  placeholder token instead of failing). Tested on the wire over gRPC, WebChannel and REST (full
  SDK and Lite): the App Check and ID tokens on every request, their refresh after
  `UNAUTHENTICATED`, a new App Check token used from the next request on, and a failing
  provider. Enforcement by the backend is not testable on the emulator and remains untested.
- `FirestoreSettings.grpcFlowControlWindow` (also in the settings of Firestore Lite): the
  HTTP/2 flow-control window of the gRPC transport, 256 KiB by default
  (`FirestoreSettings.defaultGrpcFlowControlWindow`) as in the Android and JS SDKs, for the
  connection as a whole and for each request (0.0.7 used the HTTP/2 default of 64 KiB, which
  limited a large read to 64 KiB per round trip). package:http2 can only set the window of the
  streams, so the client grows the window of the connection itself and holds back data that
  package:http2 would refuse while a response is not read. With another window than 65535
  bytes a new connection waits for the backend to acknowledge it before its first request, and
  a server that answers with GOAWAY instead fails the connection attempt. Ignored by the web
  transport.
- Bloom-filter existence-filter handling, gRPC keepalive and connect timeout, backoff reset on
  connectivity change, instance cache per app and database, serial queue for remote store work.
- **Experimental web support.** The RPCs are behind a transport interface and the
  platform-specific code is behind conditional imports. Where `dart:io` is missing (browsers) the
  client uses a second network transport: REST/JSON for `Commit`, `BatchGetDocuments`,
  `RunQuery`, `RunAggregationQuery` and `ExecutePipeline`, and a WebChannel client for the
  `Listen` and `Write` streams, over `fetch` (`package:web`, a new dependency). This is what the
  JS SDK does; neither the backend nor the emulator accept gRPC-Web. The VM keeps using gRPC.
  Limits:
  - The cache is in memory on the web unless the application opts in to the SQLite cache in
    IndexedDB (below).
  - Verified against the emulator only: on the VM, where the whole standard integration suite
    runs over the web transport (`tool/test_integration.sh standard --transport=webchannel`, or
    `FIRESTORE_TEST_TRANSPORT=webchannel`), and in Chrome with 54 browser tests
    (`tool/test_browser.sh both`; 53 pass and 1 is skipped with each compiler: the IndexedDB
    crash harness under dart2wasm, the 64 bit integer test under dart2js). No other browser and no production backend was tried.
  - Compile with dart2wasm to keep 64 bit integers exact. Compiled with dart2js, integers
    above 2^53 lose precision.
- **Opt-in persistence on the web** (experimental): `example/sqlite_database_web.dart` is a
  complete `OpenDatabase` for browsers, to copy into an application like
  `example/sqlite_database.dart`. It runs SQLite as WebAssembly (`package:sqlite3`, which stays
  out of this package's dependencies) with the database in IndexedDB, guards it with a Web Lock
  so that a second tab is refused with `failedPrecondition`, and waits for IndexedDB at the end
  of every transaction. New public interface `ClearableDatabase`: a `Database` that implements
  it deletes its own storage for `clearPersistence()`, which is how the IndexedDB database is
  removed (by default `clearPersistence` deletes the file at `Database.path`). Verified in
  Chrome against the emulator: data and pending writes survive a new page load of a tab that
  was not closed properly, a cache held by another browsing context is refused, the schema
  migrations (up to version 14 when this was run) run one by one and at once, automatic cache indexes work, `clearPersistence`
  removes the database. The opener creates or upgrades a cache in one transaction and keeps
  SQLite from writing pages before their commit, and a worker that is killed at random moments
  (2700 times) always left a database that passed `PRAGMA integrity_check` with every
  acknowledged transaction in it. 10,000 cached documents of 1 KB are 17 MB and open in
  0.1 s, 100,000 are 160 MB and open in 1.2 s compiled with dart2wasm (0.6 s with dart2js).
  The opener wraps the file system of `sqlite3` 2.9.4 so that a read copies what it reads:
  compiled with dart2wasm every read used to convert the whole database file (26 ms per
  statement on a 1.2 MB database; opening a cache of 1,000 documents went from 0.7 s to 19 ms,
  scanning it from 2.4 s to 39 ms, a write from 0.7 s to 17 ms). Not verified: other browsers,
  a crash of the browser itself.
- **OPFS storage for the web cache** (experimental): `sqliteWebOpener(opfsWorker: ...)` in
  `example/sqlite_database_web.dart` keeps the database in the origin private file system,
  with SQLite in a dedicated worker (`example/sqlite_opfs_worker.dart`, compiled with
  `dart compile js`) on the synchronous access handles of `SimpleOpfsFileSystem`
  (`package:sqlite3`), instead of a copy of the whole database in memory. No cross-origin
  isolation is needed. IndexedDB stays the default, and the fallback in a browser without
  synchronous OPFS access in workers; the first OPFS open of a cache that is in IndexedDB
  moves it, pending writes included. Measured in Chrome with 100,000 documents of about 1 KB:
  3 to 7 MB once open instead of 133 to 138 MB, opens in 45 to 170 ms instead of 0.55 to
  1.2 s; reads by id and scans cost about the same (a scan of 100,000 documents needs about
  0.45 GB for its snapshot with either storage). A worker killed at random moments 1500 times
  always left an intact database with every acknowledged transaction. I/O errors in the worker
  (BUSY, LOCKED, IOERR, FULL) are reported as `TransientDatabaseException` (offline, then a
  retry) only when nothing can have been stored: inside a transaction, at a COMMIT that left
  the transaction open or after which the database file is unchanged (its change counter), and
  for reads; an error at a COMMIT that may have stored the transaction stays fatal, so that it is
  not applied twice (tested with a worker that fails reads, writes, syncs and the journal delete
  on command). Not verified: browsers other than Chrome.
- Web transport robustness (web only, the gRPC transport is unchanged):
  - `FirestoreSettings.experimentalForceLongPolling` and
    `experimentalAutoDetectLongPolling` (on by default), for networks where a proxy buffers
    streamed responses. Forced long polling was run against the emulator (the whole standard
    integration suite on the VM with `--transport=webchannel-longpolling`, and a test in
    Chrome). The automatic switch has the purpose of the JS option of the same name but its own
    detection (no data on the first stream response within 10 seconds), and was only tested
    with a simulated silent response, not behind a real buffering proxy.
  - Unary calls time out after 15 seconds with `DEADLINE_EXCEEDED`, as in the JS SDK.
  - The client listens to the `online` / `offline` events of the browser and restarts its
    streams when the network comes back.
  - A WebChannel session is now always terminated on the server: also when it is closed while
    its handshake is in flight, and the HTTP layer of a client that is terminated waits for
    those requests (up to 3 seconds) instead of cutting them off. Before, every terminated
    client left its sessions behind, and the emulator keeps a socket for each (see
    `tool/README.md`).
  - A stream request that is lost on the way is sent again with the same request id (the
    server applies an id once; checked on the emulator), and a listen or write response that
    is cut is asked for again from the last message that arrived, both after 100 ms and after
    1 s, before the stream fails with `UNAVAILABLE`. A WebChannel session therefore survives a
    cut connection without losing or repeating a message. The chaos tests (cuts, stalls,
    delays) run over the web transport as well.
  - Values are sent faithfully: an empty `Blob` was sent without its type (and rejected or
    misread), and the sign of `-0.0` was dropped before sending, also in a `GeoPoint`. They are
    now encoded like the JS SDK does (`"bytesValue": ""`, `"doubleValue": "-0"`). The JSON
    endpoints of the emulator (v1.22.0) still store `-0.0` as `0.0`, whatever its spelling, so
    the sign only round-trips there over gRPC.
  - Over WebChannel a failed write is reported as a message and the session goes on (seen on
    the emulator), so writes sent ahead of the failure are applied although the client closes
    the stream and sends them again: an `increment` behind a rejected write was counted twice.
    Over gRPC the backend ends the call instead. Writes are therefore only sent ahead of the
    answers to earlier writes when applying them twice is harmless: a write with an
    `increment` waits for all earlier answers, and so does a write that shares a document
    with a write in flight when one of the two has a precondition (`update`). Sets, merges,
    deletes and updates of distinct documents are sent ahead, up to the ten writes the client
    keeps in flight.
  - A WebChannel request that carries messages to the server and is not answered within 20
    seconds is aborted and sent again (with the same request id), instead of blocking every
    later message of the stream for ever on a connection that silently drops data.
  - WebChannel responses with a negative or non-decimal chunk length, or one above 256 Mi
    characters (enough for a 16 MiB document as JSON), end the stream with `unavailable`.
  - A WebChannel response of many megabytes (for example a query or a listener with many large
    documents) is parsed in one pass instead of being copied once per network chunk; reading 12
    documents of 1 MiB from the emulator takes about 0.2 s instead of 4 s.
  - Request headers with a line break are refused instead of being sent in the handshake, and
    `fetch` no longer follows redirects (a redirect would re-send the credentials elsewhere).
  - A clear `UnsupportedError` at start when the application was compiled with
    `-Dprotobuf.omit_field_names=true` or `-Dprotobuf.omit_enum_names=true`, which would
    make every request wrong.

Documentation and tests:

- Every exported class and member has a doc comment (members marked `@internal` say so), the
  library has an overview, and `dart doc` runs without warnings.
- Runnable examples in `example/`, README and migration guide snippets that are compiled by a
  test, and public API golden files for the three libraries (main, pipelines, lite).
- Test suite (in the repository, not in the published package): unit tests, the spec tests
  re-synced with JS SDK `main`, seeded property tests, an emulator integration suite (also run
  over the web transport and against the Enterprise edition emulator), chaos tests behind a
  TCP proxy that cuts and stalls connections, Enterprise-only tests in
  `test/integration_enterprise`, browser tests in Chrome, interop tests with the JS SDK, and size
  budgets for a small web app with Firestore Lite and with the main library (`tool/check_size.sh`). Protos regenerated from current googleapis
  (`tool/gen_protos.sh`).
- A production verification kit (`tool/verify_production`): 15 named checks that run against
  the emulator and, only with your own credentials and an explicit `--yes`, against a real
  project. It was run against a real Standard edition database; its README lists the results.

### Fixed

- On the VM a SQLite cache in the default rollback-journal mode is switched to write-ahead logging when it is
  opened (a journal mode the opener sets is kept). With several clients on one cache (isolates, processes), a
  client could wait out the 10-second busy timeout without ever getting the file and fail with `database is
  locked`, for example when several isolates opened a new cache at once.
- `Firestore.instance` before the default instance exists throws a `StateError` that says to call
  `Firestore.instanceFor(app: FirebaseApp.instance)` (0.0.7 named `Firestore.getInstance`).
- Two clients with the same SQLite cache open (the isolate before a Flutter hot restart, a background isolate, a
  second process) could give two listens the same target id or two writes the same batch id, and overwrite the
  cache metadata with what each had read at its start; a transaction could also fail with "database is locked"
  the moment the other client wrote. Transactions now take the write lock when they start and wait for it,
  the state kept in memory is read again after a commit of another connection, and two clients that open an old
  cache at the same time migrate it once. A client whose cache is moved to another schema version by a different
  version of the SDK while it runs fails with `failedPrecondition` instead of working on a schema it does not
  know. The clients are still not coordinated (there is no multi-tab support).
- Clients of one SQLite cache now elect a primary client with the lease of the JS SDK (valid for 5 s, refreshed
  every 4 s; a terminated client releases it at once, a dead one loses it when it expires). Only the primary uses
  the network, applies remote events and acknowledgements, collects garbage and backfills indexes. A client that
  opens a cache another live client holds takes the lease and logs a warning (as after a hot restart); the other
  client then reports offline, serves its listeners and gets from the cache and keeps its writes pending, until it
  becomes primary again (when the new client terminates or disables its network). (At first the primary
  sent the pending writes of the other client, whose futures then never completed; that is fixed, see "Changes
  made after the lists above were written".) A lone client is always primary.
- `clearPersistence()` with another live client on the cache empties the cache in place instead of deleting the
  file under that client; the other client fails with `failedPrecondition` at its next use and terminates.
- `clearPersistence()` deletes the `-journal`, `-wal` and `-shm` files before the database file, tries all of them,
  and keeps the database file when one of them can't be deleted (a journal left next to a new database of the same
  name would be applied to it); the error names every file that failed. A persistent cache whose start fails after
  the database was opened closes it again instead of leaving the handle open.
- A malformed primary lease or client row in a SQLite cache (a value of the wrong type) counts as no lease or no
  client instead of making every new client fail to start; a missing or malformed epoch row is repaired by a new
  client and makes running clients stop as after a clear. The warning about a lease or client row dated in the
  future is logged once a minute instead of at every refresh. Clearing a cache in place (another client is alive)
  overwrites the deleted rows with zeros (`PRAGMA secure_delete`) and checkpoints the write-ahead log, and a client
  row from the future no longer counts as a live client there.
- When the cache can't be opened, the operations that were queued while it was opening fail with the error of the
  open, like the later ones, instead of `LateInitializationError: Field 'localStore'`. `openWithMemoryFallback` in
  `example/sqlite_database_web.dart` waits for a first operation to see that error, since `Firestore.instanceFor`
  returns before the cache is open.
- Argument checks that were only `assert`s, and so did nothing in release builds, now throw an `ArgumentError`
  in every build: a collection path with an even number of segments (`firestore.collection('coll/doc')`,
  `doc.collection('')`), a `cacheSizeBytes` below the minimum of 1 MB with persistence enabled, and a `GeoPoint`
  outside its range when it is written or used in a query (the `GeoPoint` and `Timestamp` constructors are
  `const` and keep their asserts; both values are checked when they enter the SDK).
- `firestore.doc('')` returned a reference to nothing instead of failing, and `collectionGroup('')` was
  accepted. Both throw an `ArgumentError` (as the JS SDK; also for a document path that is only a slash).
- Two `AggregateQuerySnapshot`s made with `aggregateWithAliases` (or `aggregate`) were only equal when the
  aggregations were asked for in the same order. They are now equal when they aggregate the same query and hold
  the same results under the same names, as `aggregateQuerySnapshotEqual` of the JS SDK.
- Cache after a lost write acknowledgement: a write that is sent again and changes nothing on the backend is
  acknowledged with the unchanged update time of the document, and was then dropped from the cached document
  (as in the other SDKs), so `get(Source.cache)` returned the old value without a pending write until the document
  was read from the backend. It is now applied when the cached document is only the result of earlier
  acknowledgements. Emulator-verified only.
- The local evaluation of filters follows the backend in three places where the JS and Android
  SDKs do not: `whereIn`, `whereNotIn`, `arrayContains` and `arrayContainsAny` match numbers by
  value (`1` is `1.0`, `0.0` is `-0.0`); `<`, `<=`, `>` and `>=` do not order `null` and `NaN`
  (`a < 1` does not match a `NaN`, `a >= NaN` matches no number); `arrayUnion` and
  `arrayRemove` compare numbers by value. Before, a cached document that only the client
  matched stayed in limbo (the listener never left `isFromCache`, `get(Source.server)` did not
  complete), and after an array transform the cached document differed from the stored one.
  Found by the seeded property tests (`test/util/property.dart`).
- A cached document that the client matches for a query but the backend does not return no
  longer stays in limbo when the backend confirms that it exists (the JS and Android SDKs keep
  it there: the listener never leaves `isFromCache` and `get(Source.server)` does not
  complete). The view of that query drops the document once no pending write can explain the
  difference; it comes back when the backend returns it or when it is written locally. This
  covers the remaining known difference (`null` / `NaN` operands of `whereIn`, the array
  filters, `<=` and `>=` on a Standard edition database) and any other disagreement.
- A listener no longer keeps showing the local version of a document, with `hasPendingWrites`,
  after its writes were acknowledged or rejected, when the backend deleted the document (or
  stopped returning it) before watch sent it again. The view waits for watch after such a
  change (as the JS and Android SDKs do, which have the same gap), and watch never sends a
  document that left the query: the document now goes through limbo resolution once watch
  took it out of the target, or once a snapshot of watch at or after the commit of the write
  does not have it (also when the acknowledgement left the data unchanged, and for a document
  that watch never had). Found by the chaos soak test (a write rejected with `not-found` on top
  of the result of an earlier, acknowledged write; a document created by one client and
  deleted by another before watch sent it); emulator-verified only.
- A double and an integer beyond 2^53 are compared by their exact values (the order used to
  depend on the side of the operands).
- Fixes from the upstream sync (UTF-8 string ordering, limbo handling, limbo-resolution
  document removal, transaction precondition, listener lifecycle and others); see
  `docs/upstream_sync/UPSTREAM_PLAN.md`.
- Every listen is sent to the backend with a fresh remote target id (as the JS SDK), so a late
  removal or error for an earlier listen of a query no longer rejects a newer listen of it.
- A document in limbo whose limbo resolution finds it deleted is now removed even when another
  query's target sent and removed the same document in the same snapshot window (the JS fix for
  firebase-js-sdk#8474; Android does not have it). Before, the stale document stayed in the
  view of the other query.
- A pending `set(..., merge)` on a document that the cache knows as deleted no longer hides the other
  fields of the document when the backend creates it before the write is acknowledged.
- Web transport: a listen or write stream that the client closes ends its WebChannel session right away
  instead of keeping it open for 10 seconds.
- The client no longer resets a call that the backend may be finishing (aggregate queries,
  stopped or idle listen and write streams, transaction lookups): it closes its side and lets
  the call end, and cancels it only if it is still open after 10 seconds. A reset that raced
  the end of a call made `package:http2` terminate the whole connection and fail every call in
  flight. For a transaction that meant a commit that the backend had applied looked failed and
  was retried (a counter incremented twice).
- Transactions are no longer retried once the instance is terminated.
- The client no longer reconnects in a tight loop to a peer that accepts connections and then
  drops them before a call could start (it closes them at once, also after the TLS handshake or
  after the HTTP/2 preface, or it sends GOAWAY: a load balancer without a backend, a captive
  portal, a TLS-terminating middlebox). `package:grpc` kept the waiting calls and connected
  again immediately, about 43 times per second, without failing a call, so the backoff of the
  streams never applied. The attempt that follows such a connection now fails, the calls fail
  with `unavailable`, and the streams retry with their exponential backoff as they do when a
  connection is refused (about 15 connections in 30 seconds instead of 1300). The web transport
  was checked and did not have the problem.
- The SQLite persistence lock is per database instead of process-wide, so a long transaction in
  one `Firestore` instance no longer blocks the others.
- `Firestore.instanceFor` no longer returns an instance whose `terminate()` is still in
  progress. With a new `FirebaseApp` that has the name of a deleted one it no longer returns the
  instance of the deleted app (which was about to be terminated, since `FirebaseApp.delete()`
  terminates the instances of the app in the background): it returns a new instance at once,
  which opens the same cache after the old instance has closed it.
- The `x-goog-api-client` header carries only the Dart version (`gl-dart/3.12.2`); it carried
  the whole `Platform.version` string, with spaces, a date and a quoted platform name.
- `FirestoreSettings.copyWith(cacheSettings: ...)` on settings that set `persistenceEnabled` or
  `cacheSizeBytes` throws instead of dropping them.
- Firestore Lite: a transaction no longer holds off `terminate()` (awaiting `terminate()` inside
  a transaction used to hang). As in the JS SDK, once the instance is terminated the next read
  or the commit of a running transaction fails with `failedPrecondition`, and the transaction is
  not retried.
- Transactions (main library and Firestore Lite): a read after a write fails with the message of
  the JS and Android SDKs ("Firestore transactions require all reads to be executed before all
  writes.") and, as in the JS SDK, the transaction then fails to commit even if the update
  function caught the error.
- `FieldValue.arrayUnion` and `FieldValue.arrayRemove` are equal (`==`) when their elements are
  equal in the same order, as `isEqual` of the JS SDK.
- LRU garbage collection of the SQLite cache read every orphaned document in one query, so its memory grew with
  the cache (several hundred MB for a million cached documents). It now works in batches as the Android SDK does.
  Collection queries no longer read the documents of subcollections out of the cache.
- `terminate()` no longer hangs when the backend dropped the connection while a request was on its way out:
  `package:http2` waited for the socket to close, which never happened, and the open socket (and then the idle
  timer of `package:grpc`) kept the isolate or process alive. As in the Android SDK, the connection gets one second
  to close and the socket is then destroyed.
- A listen or unlisten made while the watch stream was opening was sent twice; the backend rejects a target that is
  already active and fails the whole stream, which then had to reconnect.
- A write stream that failed right after its handshake no longer crashes the client with "Writing mutations
  requires an opened stream": as in the Android SDK, the late report of a stream that already failed is dropped.

### Changes made after the lists above were written

Newest first. Several of these correct changes from the lists above before they were ever
published. A change in behaviour is marked in bold.

- Persistent cache indexes: a limit query served by a field index could show a document that had left its window.
  The query engine looked beyond the window only when the document at its edge had a version (update time) after the
  index offset; a document delivered late by a target that lagged behind has an older version. It now also refills
  the window when the document at its edge changed in the cache after the offset. The JS and Android SDKs only test
  the version.
- Persistent cache indexes: the query engine could return documents that do not match the query, among the
  documents that changed after the offset of a field index, when none of them had a pending write.
- Persistent cache indexes: a query served by a field index could miss a document for good after one of the
  client's own writes. The acknowledged document is stored with the commit version as read time, and the index
  backfill moved past it; a document that watch delivered afterwards in a snapshot at or before that version was
  never indexed. While such an acknowledged document has not been sent by watch, the backfill now stops at the last
  snapshot version of watch. The JS and Android SDKs have the same gap.
- Web transport: a listener could stop getting snapshots for good (it stayed on its last snapshot from the cache,
  with pending writes) when the server no longer had messages of a listen stream it had never delivered. Seen with
  the emulator after a connection was stalled and cut while the stream had a large backlog: the server answered a
  request for the messages after the last one the client had from a later message on. One of the lost messages
  confirmed a target, and the client ignores every change of a target that is not confirmed. Such an answer now
  fails the stream, and the client opens a new one.
- **Behaviour change:** `Firestore.instanceFor()` (and `getInstance`) throws a `StateError` when it is given settings
  that differ from those of the instance that already exists for the app and database, as the JS and Android SDKs
  do. Before, the new settings were silently ignored. Call it without settings to get the existing instance, or
  `terminate()` that instance first.
- A listener no longer gets an extra `modified` event, with pending writes and unchanged fields, when watch sends a
  document before the acknowledgement of a set with a server timestamp. A set overlay that comes from a real set is
  now applied as stored when the document arrives, as in the other SDKs; only one that stands for a merge or update
  of a document without a remote version is computed again.
- `FirestoreSettings.experimentalLongPollingOptions` (`timeoutSeconds`, 5 to 30) sets the long-polling timeout of
  the web transport, as in the JS SDK. The client reports online as soon as the watch stream connects rather than
  at its first message.
- Persistent cache indexes: after a write was rejected by the backend, a query served by a field index could miss
  the document, or return it as the rejected write had left it (for example a document that the user deleted, and
  whose delete was rejected, stayed out of the result). The index entries of the documents of a rejected write are
  now written when it is rejected. The Android SDK has the same gap.
- Web transport: writes that were in flight when the write stream was closed by the client (`disableNetwork()`, a
  credential change, an idle stream) could reach the backend later, after the same writes and newer ones had been
  sent on the next stream, and replace the newer values: the WebChannel session of the closed stream went on
  delivering what it had queued, sending a failed request again for up to its timeout. The session now ends when
  the stream is closed, as in the JS SDK: what was not sent is dropped (the client keeps unacknowledged writes and
  sends them again anyway), and a request in flight is not sent again.
- A listener could lose a document for good after an existence filter mismatch. The client then resets the target
  and listens to it again, and its documents go through limbo resolution. When a resolution confirmed a document
  before the backend had sent the target again, the view concluded that the backend does not return the document
  for the query and dropped it; it did not come back, and the snapshot was reported as in sync. That conclusion is
  now only drawn once watch marked the target CURRENT on the current stream.
- Web: a page sends the pending writes that the page before it left in a persistent cache as soon as it starts,
  and `waitForPendingWrites()` waits for them. Since the change below (writes belong to the client that made them)
  they were held back for 60 s after a reload, and `waitForPendingWrites()` returned without them. A `Database`
  whose opener holds an exclusive lock while it is open now says so with the new `ExclusiveDatabase` interface
  (the web openers of the example do, with their Web Lock): every other client of the cache is then known to be
  gone. If you copied `example/sqlite_database_web.dart` into your app, copy it again. On the VM the 60 s remain.
- `toString()` of the public classes is one line now, in the format of the Android SDK where it has one:
  `DocumentSnapshot{key=..., metadata=..., doc=...}`, `SnapshotMetadata{hasPendingWrites=..., isFromCache=...}`,
  `Blob { bytes=0102, subtype=0 }`, `FirestoreSettings{host=..., ...}`. A `QuerySnapshot` prints its query and the
  number of its documents, a `Query` its filters and orderings. `FirestoreErrorCode.cancelled` and
  `resourceExhausted` print their own names (they printed `canceled` and `resourcesExhausted`), and messages name
  the query operators as the JS SDK does (`array-contains`, `array-contains-any`, `not-in`).
- `Timestamp.toString()` is now `Timestamp(seconds=1, nanoseconds=2)`, as in the JS and Android SDKs. It used to
  print the two fields over four lines.
- The canonical ids of queries, which the SQLite cache stores to find the cached results of a query again, are now
  the ids of the JS SDK (`rooms|f:at<=time(60,3000)|ob:atasc,__name__asc`). They were built from the `toString()`
  of the values of a query, so they contained multi-line debug output and changed whenever such a `toString()`
  changed. An existing cache keeps its cached queries: the ids of its stored targets are computed again when it is
  opened (SQLite schema version 19).
- Error messages no longer contain multi-line debug output. `FirestoreError.toString()` is now
  `FirestoreError: [code=<code>]: <message>` (the JS format; it used to end in the cause and the stack trace, or
  `null null`), and messages that name a document print its path, for example
  `Failed to get document 'rooms/eros' from cache` (it printed `'DocumentKey {\n  path=rooms/eros,\n}'`).
- Two clients on one SQLite cache: the primary client now sends the pending writes of a client that is gone (it
  crashed or was killed, see below) at its next metadata refresh, every 4 s. It only looked for them when it wrote
  something itself, so with an idle primary they were never sent.
- Web transport: the double -0.0 read from production Firestore came back as 0.0. Production writes it as the
  JSON number `-0`, which `jsonDecode` reads as the int 0; the responses of REST and WebChannel are now decoded
  keeping the sign, as `JSON.parse` does in the JS SDK. (The emulator writes `-0.0`, so its tests did not show
  it.) Empty bytes were not affected.
- Two clients on one SQLite cache: the primary client no longer sends the pending writes of the other client. It
  sent them, but the other client was never told the result, so its `set()` and `waitForPendingWrites()` futures
  never completed. Each write now records the client that made it (SQLite schema version 18), and the primary sends
  only its own writes, the writes of a client that is gone (it terminated, or did not refresh its metadata, which a
  live client does every 4 s, for 60 s: it crashed or its app was killed) and the writes stored before this version.
  The other client sends its writes, and its futures complete, once it is primary itself. A client that stalls for
  more than 60 s (a paused isolate, an app in the background) can still have a write sent by the primary without
  being told the result.
- The switch of a SQLite cache to write-ahead logging is tried again a few times (within 1.5 s) when
  another connection opening the same file at that moment makes it fail with `database is locked`;
  if it still fails, that is logged at debug level instead of as a warning, and the next open
  switches the file.
- Web transport (and Firestore Lite on the web): the calls in flight when the instance is terminated fail with
  `unavailable`, as over gRPC. Their responses used to just end, so a transaction read failed with "Mismatch in
  docs returned from document lookup" and a commit with `unimplemented` ("No responses received").
- Web transport: a WebChannel stream (Listen, Write) sends the headers of the JS SDK's
  WebChannelConnection: the client, `Content-Type: text/plain`, the app id, the credentials and
  the API key. It no longer sends `google-cloud-resource-prefix` or `x-goog-request-params`, which
  JS sends only with unary calls; the stream is routed by its `database` URL parameter.
- The app id of the app (`FirebaseOptions.applicationId`) is sent with every request in the
  `x-firebase-gmpid` header, as the Android SDK (`x-firebase-gmpid`) and the JS SDK
  (`X-Firebase-GMPID`) do.
- Web transport: a REST call sends `x-goog-request-params` as the JS SDK's RestConnection does,
  `project_id=<project>` (with `&database_id=<database>` for a named database), instead of the
  database name the gRPC transport sends.
- Firestore Lite on the web sends the browser's cookies with its REST calls to a Cloud Workstations
  host (`*.cloudworkstations.dev`), as the JS SDK's FetchConnection does; other hosts get none.
- `FieldPath.fromServerFormat` (used for field paths from the backend, bundles and index configurations) rejects
  a path with an unterminated backtick, as the JS SDK does.
- A bundle whose document or document metadata names something other than a document (a collection, the
  `documents` root) or that holds a reference value that is not a document is now rejected as an invalid bundle
  (an `ArgumentError`), as in the iOS SDK. Before, the root name loaded a document with an empty key and the other
  names failed an internal assertion.
- The local view of a document is now right when its pending writes delete a nested field and later its
  parent (for example `a.b.c` set, then `a.b.c` and `a.b` deleted): the overlay kept for it handles the fields
  in order, as the JS and iOS SDKs do, and no longer drops the parent `a` left as an empty map.
- Argument validation errors are worded like the JS SDK's (the error types do not change).
  Invalid document data names the method, the field and the document, for example "Function
  WriteBatch.set() called with invalid data. Unsupported field value: a custom Foo object (found in
  field a in document c/d)", with "(via `toFirestore()`)" when a converter produced the data; this
  applies to where() and cursor values and to field path arguments too. An empty path passed to
  collection() or doc() fails with "Function Firestore.collection() cannot be called with an empty
  path." instead of a segment count. The messages of the pipelines are unchanged.
- A listen or write stream that the backend closes with UNAUTHENTICATED invalidates the token
  only if it has been open for less than 10 seconds, as in the Android and JS SDKs; a stream that
  was healthy keeps it. Before, every UNAUTHENTICATED of a stream invalidated the token (unary
  calls still do, as upstream).
- The API key of the app (`FirebaseOptions.apiKey`) is sent with every request, as the JS SDK
  does: the `x-goog-api-key` header over gRPC and WebChannel, and the `key` query parameter of a
  REST call (Firestore Lite on the web sends only the parameter). Requests used to carry no API key,
  so API key restrictions of the project did not apply to them. The Android SDK sends none.
- gRPC transport: a server that ignores HTTP/2 flow control can no longer make the client buffer without
  limit. More data than the flow-control window allows, more than 1 MiB of held frames without data, or a
  frame larger than 16 KiB ends the connection (package:http2 does the same, but only once a frame is
  complete); the call fails as for any lost connection. A padded frame with more padding than payload is no
  longer counted as negative.
- A query, vector query or commit whose response can not be used (a document that does not decode, a second
  commit response) no longer resets its HTTP/2 stream: the call is left to end and cancelled only if the
  backend keeps it open. A reset that races the end of the call made package:http2 terminate the connection
  and fail every other call on it. The same for a Listen or Write call that was started for a stream stopped
  in the meantime.
- Errors of auth and App Check providers are logged and passed on with anything that looks like a token
  (JWTs, bearer and `token=` values, long opaque strings) replaced by `<redacted>`; the stack trace of a
  failed auth token request is logged at debug level only.
- Web transport: a REST response or the answer to a WebChannel request is read up to 256 Mi characters
  (`WebHttpResponse.maxBodyLength`, the bound of one WebChannel chunk); a larger one fails the call with
  RESOURCE_EXHAUSTED and the request is aborted. An error body of the back channel is read up to 1 MiB.
- Web transport: an HTTP 400 without a status in its body maps to FAILED_PRECONDITION as in the JS SDK
  (was INVALID_ARGUMENT).
- A write whose mutation can not be stored because the cache is busy for a moment (a
  `TransientDatabaseException`) fails only its future with `unavailable`, as in the JS SDK. Before,
  the error was also raised as an uncaught error of the zone, which ends a command-line program.

### Not done

- Persistent cache indexes for queries with inequalities on several fields (they are scanned,
  as upstream), and indexes with a memory cache.
- Known gap of persistent cache indexes: a query served by a field index can miss a document
  that watch sends in a later snapshot with the same version as an earlier one, when the index
  was already brought up to date for that version, until the document changes again. We have
  not seen watch do this against the emulator or production. Queries that no index serves are
  not affected. The JS and Android SDKs have the same gap. See "Known limitations" in
  [docs/parity.md](https://github.com/long1eu/firebase_dart_sdk/blob/main/docs/parity.md#known-limitations).
- Coordinating running clients that share one persistent cache (the multi-tab support of the JS
  SDK). Two clients on one SQLite file keep it consistent and elect a primary client that alone
  uses the network (see Fixed), but they do not share listens or writes; in the browser the cache
  is refused to a second tab. Sharing them (stage 3 of the multi-client plan) is deferred until
  after 0.1.0.
- On the web: any browser other than Chrome.
- Pipelines beyond the preview: pipelines in a read-write `Transaction`, evaluation against the
  local cache (an internal evaluator exists but is not wired into the client) and real-time
  pipelines. Search and window functions are only checked for their encoding.
- A port of the Firebase Auth SDK. The app supplies tokens through `PlatformDependencies`, for
  example with the providers of `firebase_auth_providers_dart` (email/password, anonymous and
  custom-token sign-in, service accounts); there are no federated or phone sign-in providers.
- Any run against production Firestore beyond the verification kit: no Enterprise edition
  database, no Firebase Auth user sign-in, no long-running load.

## Versions published as `cloud_firestore_vm`

## [0.0.7] - April 22, 2020 
* make Firestore.newInstance register the new instance with the multi db component
* add warning in case of not initializing FirebaseAuth prior to calling Firestore.instance 

## [0.0.6] - April 21, 2020 
* fix auth provider picker logic
* fix exporting Source

## [0.0.5] - April 18, 2020 
* fix null bool

## [0.0.4] - April 18, 2020 
* disable verbose logging
* make sql connection not exclusive so we don't break hot reload

## [0.0.3] - April 18, 2020 
* fix return when garbage collection kicks in

## [0.0.2] - April 18, 2020 
* update export statements

## [0.0.1] - April 18, 2020 
* initial release
