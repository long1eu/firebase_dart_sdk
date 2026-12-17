## (unreleased)

- `estimateSerializedNodeSize` estimates an unresolved server value (`{'.sv': ...}`) as 8 bytes, like a number,
  instead of throwing `ArgumentError`, as Android does (4ce359b19). Such a value reaches the server cache only from
  a faulty server or a damaged cache; the listen's compound-hash check and the SQLite cache's row split no longer
  fail on it. Estimates of other data are unchanged.
- A priority the server sends that the client cannot hold (an object, an array, a boolean, or a node with its own
  priority), at a path ending in `.priority` or inside the data, is read as no priority, and the rest of the update
  applies. Before, the whole update was dropped: the other children of a merge were missing, and a node the server
  sent again with such a priority never updated. Android 4ce359b19 keeps one at a `.priority` path and rejects one
  inside the data; JS fails the update.

## 0.3.1

- Requires _firebase_transport_dart ^0.1.5.
- Security: a token change event for another user no longer leaves the earlier user's credential on the open
  connection while the new token is fetched. The connection now keeps the uid of the user beside the credential it
  holds. On a non-empty change event it compares that uid with the provider's (`AuthTokenProvider.uid`; a uid and no
  uid differ) and, when they differ, sends `unauth` inside the event, before the fetch. Until the new token arrives
  the connection runs as nobody: a write is refused with `permission_denied` and a new listen on a protected path is
  cancelled by the server; neither is held back. Before, a write issued after the event and before the fetch
  returned left under the earlier user's credential, and when the fetch failed the connection stayed that user's.
  A refresh of the same user keeps the credential during the fetch, as before.
- Security: the uid is also compared before every request that is not a credential request, and before the state
  is sent on a new connection. When the provider shows another user than the one of the credential held, `unauth`
  goes first and the token is fetched, as for an event. This covers a request issued inside the event by a token
  listener that the provider calls before the connection's (one registered before the first database operation),
  and a provider that shows a new user before it announces it.
- The uid is read before and after every token fetch (for a change event and for a connection attempt). A token
  fetched while the provider's user changed is not sent: the credential is dropped and the token is fetched again,
  at once the first time and with the reconnect backoff from the second time in a row (one warning), so a provider
  whose `uid` changes in every fetch costs a delay.
- A failed fetch after a change event is tried again with the reconnect backoff while a connection is up or being
  set up, until it succeeds, another event comes or the database is closed. The fetch is bounded by the connect
  timeout (30 seconds) and counts as failed when it runs over. The first failure of a run is logged at
  warning (the type of the error only), the following ones at debug. Before, the failure was logged at debug and
  the token came only with the next event or connection.
- Not covered, as in the JavaScript SDK: a write of the earlier user that the server has not acknowledged when the
  connection drops is sent again after the reconnect, under the credential of whoever is signed in then. Sign-out
  does not empty the queue of unacknowledged writes.
- `RealtimeTokenSource` (in `src/`) has a new member `authUid`, and its `authChanges` must deliver an event in the
  step in which the provider emits it. The connection now reads `AuthTokenProvider.uid` for every request, so the
  getter must be cheap and must not throw.
- No change in the API or in behaviour: the WebSocket connector (the hand-made upgrade on the VM and the browser
  channel) moved to `_firebase_transport_dart`, so that other products share it. Requires the release of
  `_firebase_transport_dart` that carries it.

## 0.3.0

- Matching FlutterFire: `DatabaseReference.onDisconnect` is a method (`onDisconnect()`), `Query.startKeepingSynced()`
  and `stopKeepingSynced()` are one `keepSynced(bool value)`, and `goOnline()` and `goOffline()` return a `Future<void>`.
- Requires firebase_app_dart ^0.3.0.

## 0.2.3

- Security: a host the server names in its hello or a reset is refused when it holds a character outside ASCII,
  before it is lowercased: a letter such as U+212A KELVIN SIGN lowercases to an ASCII one and could pass as a
  `firebaseio.com` name. The accepted hosts stay those under `firebaseio.com` and `firebasedatabase.app`.
- NOTICE: attribution of the ported Firebase SDK code.
- Security: the emulator host (`FirebaseDatabase.emulator`, `emulatorFromEnvironment` and
  `FIREBASE_DATABASE_EMULATOR_HOST`, `FirebaseDatabase.test(emulatorHost:)`, and the emulator key of
  `persistenceDatabaseUrl`) must also pass the one emulator host rule of these packages (`EmulatorHost` of
  `_firebase_transport_dart`), after the package's own check: a production host of Google or Firebase, or a
  subdomain of one (`firebaseio.com`, `firebasedatabase.app`, `googleapis.com`, `google.com`, `web.app`,
  `firebaseapp.com`, `appspot.com`, `firebasestorage.app`, `cloudfunctions.net`, `run.app`,
  `googleusercontent.com`, `hosted.app`, `firebase.com`, `goog`, `gstatic.com`, `googleapis.cn`, `recaptcha.net`,
  `crashlytics.com`, `app-measurement.com`, `google-analytics.com`), is not an emulator and throws the
  `ArgumentError` of the entry point (`Emulator address: a production host is not an emulator`). There is no way
  to opt out. `databaseUrl` is not affected: with an emulator it only names the namespace, so
  `FirebaseDatabase.emulator(app, host: 'localhost', port: 9000, databaseUrl:
  'https://my-proj-default-rtdb.firebaseio.com')` works as before.
- A host whose labels read as a number in another base (`0x10:9000`, `example.0x10:9000`), which passed the package's
  own check, is refused: the rule takes only IPv4 addresses written as four decimal parts. Write the address
  (`127.0.0.1:9000`) or a name.
- A name in brackets (`[localhost]:9000`) is refused as an emulator host: brackets are for an IPv6 address. Write
  `localhost:9000`.
- The `ArgumentError` for a refused `host` of `FirebaseDatabase.emulator` no longer contains the host (its
  `invalidValue` is null): the value may hold a secret.
- New dependency: `_firebase_transport_dart` `^0.1.3`.

## 0.2.2

- README: the status line no longer names a version; the CHANGELOG lists what each version changed.

## 0.2.1

- README: the status line and the install constraints name the current versions. No code change.

## 0.2.0

- **Breaking:** removed the members below; each replacement is new in this release:
  - the `emulatorHost` and `mockUserToken` parameters of `FirebaseDatabase(...)`: use `FirebaseDatabase.emulator`.
    Migrate `FirebaseDatabase(app, emulatorHost: '127.0.0.1:9000', mockUserToken: t)` to
    `FirebaseDatabase.emulator(app, host: '127.0.0.1', port: 9000, mockUserToken: t)`.
  - the `clock` and `random` parameters of `FirebaseDatabase(...)`: use `FirebaseDatabase.test` (`@visibleForTesting`).
  - the static `FirebaseDatabase.emulatorHostFromEnvironment`: use `FirebaseDatabase.emulatorFromEnvironment`.
    Migrate `FirebaseDatabase(app, emulatorHost: FirebaseDatabase.emulatorHostFromEnvironment)` to
    `FirebaseDatabase.emulatorFromEnvironment(app) ?? FirebaseDatabase(app)`.
  - `Query.keepSynced(bool)`: use `Query.startKeepingSynced()` for `keepSynced(true)` and `Query.stopKeepingSynced()`
    for `keepSynced(false)`. Its `.info` message, "keepSynced() can't be called on .info paths.", goes with it.
  - `firebaseDatabaseExceptionCodes`, an `@internal` list that no library of the package exported: use
    `DatabaseErrorCode` and `FirebaseDatabaseException.errorCode`.
- Raised the dev dependency on `firebase_database_dart_sqlite` to `^0.2.0`, the version on this release.
- Docs: the offline cache is keyed by app name and database URL, not by user, so pending writes of a user who signed out are sent with the next user's token; the official Android and iOS SDKs do the same (Android `AndroidPlatform.createPersistenceManager` cache id = database id + app name, `Repo.restoreWrites`; iOS `FLevelDBStorageEngine` directory `firebase/<host>_<namespace>`). Ways out: a directory per uid, or `clearSqlitePersistence`. Also: the worst-case wait of `openedAfter` is 5 s + 7.5 s.
- New: `DatabasePersistence.openedAfter(previous, {timeout})` returns the persistence with its store opened only after
  `previous` completes (at most `timeout`, 5 s, later; an error of `previous` is ignored). Pass the `close()` of a
  client that the new one replaces on the same app name and database URL: the new client then opens the store after
  the old one released it, instead of finding it in use (`sqlitePersistence` then waited about 7.5 s for the file, or
  kept the data in memory when the same persistence object had opened it).
- A token fetch that fails on every reconnect attempt is logged at warning once per run of failures; later failures
  in the run are logged at debug. A successful fetch starts a new run.
- Raised the floor of `firebase_app_dart` from `^0.2.0` to `^0.2.3` (the tests use `AppDeletedException`, added in 0.2.3).

- The `ArgumentError` for a `.info` path names the member called: `startKeepingSynced` and `stopKeepingSynced` say
  "startKeepingSynced() can't be called on .info paths." and the same with their own name.
- `errorCode` is a new member on `FirebaseDatabaseException`; a class that implements it must add it.
- New: `DatabaseErrorCode` is exported, and `FirebaseDatabaseException.errorCode` returns it: a typed view of `code` to
  `switch` on. A code this version does not know maps to `DatabaseErrorCode.unknown`; `code` is unchanged.
- New: `FirebaseDatabase.test(...)` (`@visibleForTesting`) takes the `clock` and `random` of the client, which
  the `FirebaseDatabase(...)` constructor no longer takes (see Breaking).
- Docs: the query streams (`onValue`, `onChildAdded`, ...) and `onConnected` say that each access returns a new
  multi-listener stream and what a new listener gets first. Implementation citations are out of the public doc comments.
- Lint: the libraries use `library;`, and the barrels no longer import files only for their doc references.
- New: `FirebaseDatabase.emulator(app, {host = 'localhost', required port, databaseUrl, mockUserToken, persistence,
  logger})` connects to the Database emulator, and `FirebaseDatabase.emulatorFromEnvironment(app, ...)` returns one for
  `FIREBASE_DATABASE_EMULATOR_HOST`, or null when the variable is not set. An IPv6 host is given without brackets (`::1`); `[::1]` is accepted too.
- New: `Query.startKeepingSynced()` and `Query.stopKeepingSynced()`, in place of `Query.keepSynced(bool)` (see
  Breaking).
- New: `FirebaseDatabase.isClosed`, true once `close()` was called or the app was deleted. Only an app that was in
  the `Firebase` registry when the database was created counts as deleted; an app outside it, such as a test double
  that implements `FirebaseApp`, works as before.
- A call made after `app.delete()` is called, before the close that the deletion starts has run, finds the instance
  closed: a Future fails with `database-closed` and sends nothing, a stream ends with done, and `goOnline` and
  `goOffline` do nothing. Before, such a call was sent and failed only at the close.
- New: `Transaction` is sealed, with the subtypes `TransactionSuccess` (`value`, `priority`) and `TransactionAbort`,
  so a test can `switch` over a handler's answer. `Transaction.success` and `Transaction.abort` are unchanged; no
  migration is needed.
- New: public const constructors `DatabaseEvent({type, snapshot, previousChildKey})` and
  `TransactionResult({committed, snapshot})`, for fakes and tests.
- The `ArgumentError` for a plain-text `http://` database URL now points to `FirebaseDatabase.emulator`.
- Docs: the doc of `DatabaseErrorCode` has the growth line of the conventions verbatim.

## 0.1.1

- A node keeps its priority when its last child is removed and another is added: the client that made the writes
  shows the priority the server holds, where 0.1.0 showed it as null until the data was loaded again. `runTransaction`
  on a node that holds only a priority commits, also after a restart on the SQLite cache, where 0.1.0 failed with
  `max-retries` after 25 runs of the handler. Both were measured against production (the verification kit, 2026-11-28).
- How: one update is applied in two passes, independent of key order, as production does: every value entry first, then
  every priority entry, parents before children. A node whose last child goes keeps its priority as an emptied node,
  so `update` with `{'.priority': 2, 'x/v': null, 'x/.priority': null}` on `{x: {v: 1, .priority: 1}}` leaves
  `{'.priority': 2}` in either key order.
- Fixes a defect of 0.1.0: when the server patched only part of a cached node and the patched part contained none of
  that node's children, the client dropped the node's priority even though the server still held it, so listeners saw
  the priority as null until the data was loaded again.
- Also in 0.1.0, not fixed: a query window that holds an emptied node is sent again at each listen in 0.1.0, because
  that client holds no emptied node and the server counts it in the window's hash. This version holds emptied nodes,
  but a limit or range view can still hold one with a stale priority, and a limit view whose window holds emptied
  children only drops them; such a window is sent again too.
- Also in 0.1.0, not fixed: with the SQLite engine, an acknowledged update that removes a child, adds another and sets
  the node's priority (`update(x, {a: null, b: 5, '.priority': 7})` on `x = {a: 1}`) while a listen on the added child
  is waiting for its data stores the node without the priority, until the node is loaded from the server again.

## 0.1.0

- First version. A client of the Firebase Realtime Database in Dart, for the Dart VM and the web. It speaks the
  WebSocket protocol of the Firebase JS SDK, with Dart names (`DatabaseReference`, `onValue`, `runTransaction`) and
  Dart streams. It is not affiliated with or supported by Google or Firebase.
- It covers reads and writes, listeners, queries, transactions, `onDisconnect`, server values and the connection
  state. An optional disk cache is in `firebase_database_dart_sqlite`.
- Where it ran. Dart VM: macOS (2,645 tests of the client, 60 of them skipped; 29 tests against the Database emulator
  v4.11.2), Linux x64 in a Debian 13 container and Windows 11 x64 (both at an earlier commit). Web: Chrome on macOS, the
  whole test tree, 2,584 tests with dart2js and 2,588 with dart2wasm. Not run: a release build of a desktop app, Safari,
  Firefox and a real display.
- Verified against production. The verification kit has 41 checks. On 2026-11-27 all 41 ran as one run against a
  dedicated database instance of one Firebase project, on the final client of this version, and all 41 passed; the
  same day the kit ran on the emulator and all 41 passed there too. Earlier runs passed as well (2026-11-25 and 26,
  checks 1 to 39; checks 40 and 41 each alone). The 2026-11-27 run had no `--expect-emptied-node-fix`, so checks 22
  and 38 (c), (e) and (f) record that the client drops the priority of an emptied node, as the JS SDK does
  (`tool/verify_production_database/README.md`, "Known results"). "Run" here means one run, not repeated runs. Some
  checks are informational and record what the client does. The kit signs up a throwaway user, writes about 1.1 MB
  below a path of its own and removes it. It covers the connection and its TLS, the server's host, every value type,
  server values, listeners, queries, transactions, `onDisconnect`, offline writes, rules with and without a user, a
  token refresh on a live connection, a sign-out, timings, a 1 MB value, pipelined writes, and raw frames for the
  server's answers about priorities and limit queries.
- Never run against production: token expiry after an hour, a rules change during a connection, a 10 MiB string leaf
  and a 16 MB write, App Check with a real provider, the legacy `firebaseio.com` host and a custom domain, the re-send
  of an `increment` whose answer was lost, and the limit-view race of section 25. Section 23 of
  `docs/database_decisions.md` has the list.
- Known limits:
  - Writes are delivered at least once. A re-sent `ServerValue.increment` can apply twice; use a transaction to count.
  - A hung TLS handshake cannot be closed on the Dart VM. The client gives up after its 30 s connect timeout and
    tries again.
  - A dead socket after a wake is noticed after about 46 s, and after about 75 s at worst, plus the connect (computed
    from the timing constants, not measured).
  - A `ServerValue.increment` whose sum leaves the range of a double is a local infinity until the server's value
    replaces it.
  - One process or isolate owns a cache file; a second one runs memory-only with one logged warning.
  - Transactions and `onDisconnect` registrations are not persisted.
  - Priorities and pending writes. As in the JS SDK, a node that is emptied and refilled loses its priority locally
    while the server keeps it, and a transaction on a node that holds only a priority fails with `max-retries`
    (reported upstream as firebase/firebase-js-sdk #10688; README, "Known limits", and section 25 of
    `docs/database_decisions.md`, table "Behaviours shared with the JS SDK that are kept", rows 2 and 8).
  - A write below a leaf that the server refuses shows a wrong value until the refusal arrives, 2 to 4 ms on the
    emulator; the JS SDK keeps the wrong value until a listener is attached again (firebase/firebase-js-sdk #10687; the
    offline form, #10686, is right in this client). Section 25 of `docs/database_decisions.md`, same table, row 1.
  - Not in this version: long polling, web disk persistence, a REST client, an instance cache, typed converters, the
    compat API and a proxy option in the API. On the Dart VM a secure connection honours `HTTPS_PROXY` and `NO_PROXY`.
- Differences from the JS SDK are in the README, "How it differs from the JS SDK", and in section 25 of
  `docs/database_decisions.md` (38 rows, each with the test that pins it).
- `FirebaseDatabase(app, databaseUrl:, emulatorHost:, mockUserToken:, persistence:, logger:)`: one instance is one
  connection; configuration is constructor-only and there is no instance cache. A new instance opens no connection:
  the first operation that needs the server (a read, a listener, a write, a transaction, an `onDisconnect` call,
  `keepSynced(true)`) or `goOnline()` does. Persistence still opens at construction.
- The constructor refuses, before any connection, a database URL with a path, a custom domain without `?ns=`, a port
  other than 443 off loopback, an invalid project id and plain `http://` outside the emulator; a start that fails fails
  every pending and later call. `refFromUrl` refuses user info, plain http, other ports and extra query keys. The
  disk cache key is the normalised database URL.
- Reads and writes: `get`, `once`, `set`, `update`, `push`, `setPriority`, `remove`, `refFromUrl`; `DataSnapshot.value`
  is plain, unmodifiable Dart data. A `get()` with a range or a limit on `orderByChild` or `orderByValue` needs
  `.indexOn` in the rules; an order-only one does not.
- `DataSnapshot.toJson()` (the export form) reads numbers as `value` and `priority` do: a value or priority the
  server stores as `1.0` exports as the `int` 1 on every compiler, as JS `exportVal()` gives `1`.
- Listening: `onValue`, `onChildAdded`, `onChildChanged`, `onChildMoved`, `onChildRemoved` and `onChildEvents`, one
  ordered stream of the four child events.
- Queries: `orderByChild`, `orderByKey`, `orderByValue`, `orderByPriority`, `startAt`, `startAfter`, `endAt`,
  `endBefore`, `equalTo`, `limitToFirst`, `limitToLast`, `keepSynced`.
- `runTransaction` with `Transaction.success` and `Transaction.abort`: the first run of the handler happens inside the
  call, its events are queued, and a sent transaction that loses its connection fails with `disconnected`;
  `onDisconnect` with `set`, `update`, `remove` and `cancel`; `ServerValue.timestamp` and `ServerValue.increment`.
- Connection state: `onConnected`, `isConnected`, `serverTimeOffset`, `estimatedServerTime`, `goOffline`, `goOnline`,
  `purgeOutstandingWrites` (cancels writes not yet acknowledged and `onDisconnect` operations still queued locally); a
  dead-link probe, and reconnect with a 30 s cap. A server message the client cannot accept closes the connection and
  reconnects with the delay at its cap; JSON deeper than 64 levels is refused before decoding.
- A secure connection on the Dart VM honours `HTTPS_PROXY` and `NO_PROXY` (and the lower-case forms); loopback and the
  emulator are always direct; there is no API option.
- ID and App Check tokens from the app's providers, sent only over TLS or to the emulator; a change event of the
  auth provider is a signal and the client fetches the token (an empty token means signed out); `mockUserTokenFor` for
  the emulator.
- `FirebaseDatabaseException` with the codes `permission-denied`, `disconnected`, `max-retries`, `overridden-by-set`,
  `unavailable`, `network-error`, `write-canceled`, `index-not-defined`, `operation-failed`, `too-big`,
  `database-closed`, `data-stale` and `unknown`. For a server status the client does not know, `unknown` carries the
  server's reason as its message and `status: reason` as `serverStatus`, as for the other codes; a `get()` fails the
  same way as a write. A `get()` whose answer the client cannot read fails with `unknown`, a fixed message, the
  original error as `cause` and no `serverStatus`.
- Closing the database or deleting its app ends every stream with done and no error; pending Futures fail with
  `database-closed`. A server refusal ends a stream with an error; losing the connection never does.
- Logging through a callback, off by default; credentials are never logged.
- Optional disk persistence through `firebase_database_dart_sqlite`; only data under a listener or `keepSynced` is
  written to the cache; an offline `get()` answers from the cache only when it holds the complete value for the query;
  `cacheServerData: false` keeps only the pending writes. `package:firebase_database_dart/storage_engine.dart` is the
  library for custom persistence engines.
  It names only types it exports: an engine stores a query as its path and `QuerySpec.toWireObject()` and rebuilds
  it with `QuerySpec.fromPathAndWireObject`; `Index`, `KeyIndex` and `NamedNode` are exported there; the
  `QuerySpec(path, params)` and `ImmutableTree(value, children)` constructors, `QuerySpec.params`,
  `QuerySpec.toListenSpec` and `ImmutableTree.children` are `@internal`.
- `package:firebase_database_dart/testing.dart`: a fake server for tests of your own code. Breaking for tests that
  acked the newest write first: `FakeDatabaseServer`'s `ackLastWrite`, `failLastWrite` and `ackLastOnDisconnect` now
  throw a `StateError` when the newest request is not the oldest unanswered one, because a test must answer writes and
  `onDisconnect` requests in the order they left (after a reconnect, puts and merges before `onDisconnect` requests
  made offline, as the client sends them). Pass `outOfOrder: true` to keep the old behaviour; the new `ackNextWrite`,
  `failNextWrite` and `ackNextOnDisconnect` answer the oldest.
- The event dispatcher yields to the event loop after 1,000 events with an unthrottled task in the browser, so a burst
  of events in a hidden tab is delivered in bounded time.
- A limit query under a listener at or above its path keeps the right window when one update by another client
  moves a child out of it: the child that enters holds the update's earlier changes, and the window ends as the
  server's. The JS SDK showed a stale or removed child there until every listener at the path was removed.
- `update` and `OnDisconnect.update` throw an `ArgumentError` at the call for an object, at any depth, with a non-null
  priority and no value once nulls and empty objects are dropped (`{'n': {'.priority': 5}}`,
  `{'n': {'.value': null, '.priority': 5}}`, `{'n': {'.priority': 5, 'a': {}}}`): the server answers such a merge
  with an error that names no request, so its Future would never complete. `update({'.priority': p})`, a
  `'n/.priority'` key, `{'.value': v, '.priority': p}` and empty objects (removals) are accepted as before; `set` and
  transactions are unchanged and leave such an object out.
