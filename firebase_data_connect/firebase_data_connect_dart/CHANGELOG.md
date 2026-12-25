## 0.3.0

- New: a normalised entity cache (design note `docs/data_connect_entity_cache.md`). When a query response names its
  entities in `extensions.dataConnect` (a connector with `clientCache` under `generate:`), the plain scalars of each
  are stored once per user and shared by the cached results that hold it; the other results' `subscribe()` streams get
  the newer value, marked `DataSource.cache`, when it changes what they show. A response without that metadata is
  stored whole, as before.
  - Lists, objects without an id (`_metadata`, aggregates, views) and the rows of a relation stay in the result that
    received them: they depend on the arguments of its query. A cached result equals what the query received, up to
    newer scalars. The first form of this cache, never released, shared them too and showed one query's count in the
    cached result of another; a run against a real project found it.
  - Fails closed: nothing of a response is stored when its metadata does not fit its data, when it carries one
    entity with two scalars in one field, when it started before a mutation, or when a later request already wrote
    one of its entities; in these last two cases the older result of the query stays for `cacheOnly`. A result whose entity lacks a scalar it received is a cache miss.
  - An entity carries the write id of its last writer: a result is fresh only on entities this instance wrote, and
    a write over another writer's entity replaces it. Entity ids are stored as SHA-256 digests and never logged.
  - The answer of a request during which the same user got a new token is stored, and is not fresh. A cached result is
    what the user was answered with the claims of that time; new claims do not delete it.
  - A `subscribe()` stream does not go back to an older value of a row: not to one another instance stored, and not
    with a late answer of its own query. It still gets newer values after a new token of the same user, and when its
    own answer was not stored because a mutation or a later request overtook it (screens that load in parallel). A
    listener that joins after a new token gets nothing until the query is run again.
  - The answer of a request sent again after an Auth refusal counts as newer than what arrived before it was sent again.
  - Known limit: an alias that an app update, or a connector deployed again, gives to another field is one value to the
    cache. A result cached before can show the value of the other field, and after a deployment while the app runs also
    with `preferCache`. Use a new alias, or call `clearCache()` once after such an update.
  - **Breaking for a `CacheStore` of your own** (apps that use the memory store or
    `firebase_data_connect_dart_sqlite` 0.2.0 change nothing): `CachePartition.readEntities`, the `entities:` and `ownWriteIds:` arguments of
    `CachePartition.write` and its `CacheWriteResult`, `CachePartition.delete` returning the removed entities,
    `CacheEntry.refsJson` and `StoredEntity` are new.
- New in the repository: `tool/verify_production.dart`, the production verification kit. It ran against a real project;
  what it measured is in `docs/data_connect_decisions.md`.

## 0.2.0

- Requires _firebase_transport_dart ^0.1.5.
- New: an optional cache of whole query results. `DataConnect(..., cache: CacheSettings(maxAge:, maxSizeBytes:,
  store:))` on every constructor; `QueryRef.execute({fetchPolicy})` and `executeQuery(..., fetchPolicy:)` with
  `FetchPolicy.preferCache` (the default), `cacheOnly` and `serverOnly`; `QueryResult.source` (`DataSource.server`
  or `DataSource.cache`); `DataConnect.clearCache()`; the error code `DataConnectExceptionCode.cacheMiss`. Without
  `CacheSettings` nothing changes: every query goes to the server, and `cacheOnly` throws `cacheMiss`.
  - Fresh means fetched by this instance at most `maxAge` ago (zero by default), with no mutation of the instance
    and no token event since. A result of an earlier run is never fresh; `cacheOnly` and the first event of
    `subscribe()` return it.
  - One cache per signed-in user and one for nobody. A response is stored only for the user its request started
    with and whose token it carried; the cache of a user is deleted at sign-out and when another user signs in. A
    caller with a token and no user id has no cache.
  - In memory by default (16 MiB per user, oldest results out first). `CacheStore`, `CachePartition`, `CacheEntry`
    and `CacheStoreException` are the interface of a store; `firebase_data_connect_dart_sqlite` has one in SQLite
    files.
  - With a cache, the first listener of `subscribe()` gets the cached result first, then the server's.
- Breaking, `flutterfire.dart`: `cacheSettings` is no longer ignored. It turns the cache on;
  `CacheStorage.persistent` uses `FirebaseDataConnect.persistentCacheStore` and caches in memory, with one warning,
  while that is null. `execute(fetchPolicy:)` follows the policy, a `cacheOnly` miss has the core exception as
  `cause`, and a negative `maxAge` is an `ArgumentError`.
- New dependency: `crypto` (the cache keys are SHA-256 digests).
- Security fix: a call made with no signed-in user could be sent with the Auth token of a user who signed in and
  out again while the call waited for its tokens (the App Check token was still awaited), and the answer could reach
  the `subscribe()` streams after the sign-out. In the same way a call made for one user could carry the token of
  another who was signed in and out in between. A call is now bound to the user its Auth token names (the `user_id`
  claim of a Firebase ID token, `RequestTokens.authUserId` of `_firebase_transport_dart`):
  - a call made for a user is sent only with a token that names that user; a token that names another user is
    thrown away and the tokens are fetched again (at most 3 times within `requestTimeout`), and then the call fails
    `aborted`;
  - a call made with no user is sent without the Auth token whenever the token names a user.
- A token that names nobody (an OAuth 2.0 access token, the ID token of a Google service account) cannot be bound
  that way. It is sent only when the Auth provider announced nothing on `onTokenChanged` while it was fetched and
  was not replaced; otherwise the tokens are fetched again as above, and then a call made for a user fails `aborted`
  and a call made with no user goes out without the Auth token. A call made with no user also never carries such a
  token of a provider that has shown a user id to the instance before.
- Still open: an Auth provider that has users, gives tokens that name nobody, and changes its user there and back
  inside one token wait without an event in that wait (for a call made with no user: and has not shown a user id to
  the instance before). Its token is sent. The providers of this repository for Firebase users give ID tokens,
  which name their user.
- The answer of a query that started before the Auth provider announced another user no longer reaches the
  `subscribe()` streams, also when the same user is signed in again by the time it arrives. The caller of
  `execute()` still gets it.
- A mutation now listens to `authProvider.onTokenChanged` as a query does; an Auth provider whose stream cannot be
  listened to fails the mutation with the error of the listen.
- Requires the `_firebase_transport_dart` release that has `RequestTokens.authUserId`.

## 0.1.1

- Requires grpc 5.2.1 and http2 3 (through `_firebase_transport_grpc_dart`).
- The warnings of `subscribe()` and of the cache settings name the package version in use; they always said 0.1.0.
- Requires firebase_app_dart ^0.3.0.

## 0.1.0

First version. A pure-Dart client of Firebase Data Connect; it has not run against a production service yet.

- `DataConnect` for a `FirebaseApp` and a `ConnectorConfig`: `executeQuery`, `executeMutation` and typed
  `QueryRef` and `MutationRef` (made with `DataConnect.query` and `mutation`; they have no public constructor),
  with GraphQL errors and partial data, Auth and App Check tokens, and `close()`.
- `DataConnect(...)` is production only. `DataConnect.emulator(app, connector: ..., host: 'localhost', port: ...,
  secure: false)` is the emulator, and
  `DataConnect.emulatorFromEnvironment(app, connector: ...)` returns the instance for the `host:port` of
  `FIREBASE_DATA_CONNECT_EMULATOR_HOST`, or null. The emulator address goes through rule E of
  `_firebase_transport_dart` (`EmulatorHost`; this package requires 0.1.3, whose list of refused production hosts
  is the full one), which refuses production hosts. `DataConnect.test(...)`
  takes the test seams (`elapsed`, `now`, `transportFactory`).
- There is no cache: `QueryRef.execute()` takes no fetch policy and `QueryResult` has no data source.
  `QueryFetchPolicy` and `DataSource` exist only in `flutterfire.dart`, which mirrors FlutterFire.
- Errors: `DataConnectException.errorCode` is a `DataConnectExceptionCode` (`code` is its kebab-case text); `switch`
  over it with a default branch, as values may be added in any minor release. `GraphqlError.errorCode` is the same
  for GraphQL errors, and `GraphqlError.path` is a `List<GraphqlPathSegment>` (`GraphqlFieldSegment`,
  `GraphqlIndexSegment`).
- `DataConnect.isClosed` has no side effect: it is true after `close()` and once the app is deleted. A call made
  after that (`query()`, `mutation()`, `execute()` and `subscribe()` included) throws a `StateError`; `client-closed`
  is only for a call in flight when the instance closed, and a stream obtained before `close()` ends with it.
  `close()` waits for the subscription streams to end and for the transport.
- gRPC on the Dart VM and REST on the web.
- `QueryResult.fetchTime` and `MutationResult.fetchTime`: when the response arrived, in UTC.
- Identical queries in flight on one instance, for the same signed-in user, share one request; mutations are never
  shared.
- `QueryRef.subscribe()` is a broadcast stream: the first listener fetches, later listeners get the last data. It emits
  only the results this instance fetched; server-pushed updates and the entity cache are not part of 0.1.0.
- A `subscribe()` stream drops the response of a request that started before the one it last got, so
  a slow older request, for example one sent before a mutation, cannot replace newer data, live or on
  replay.
- A call is bound to the user it was made for. When the signed-in user changes or signs out, or the app's Auth
  provider is replaced, while a call waits for its tokens or before its one retry after an Auth refusal, the call
  fails with `aborted` and is not sent: a mutation or query made for one user is never sent with another user's
  token, or without one, and callers sharing that query get the same error. `aborted` rather than
  `unauthenticated`: nobody's token was refused, and code that signs the user out on `unauthenticated` would sign
  out the new user. A call made with no user is bound to "no user" and does not fail: when a user signs in while
  it waits for its tokens, it is sent without an Auth token, as it was made, with its App Check token, so a public
  query sent while Auth restores its user at startup still runs. Its data is not given to the new user's
  `subscribe()` listeners. A call made for a user also fails with `aborted` when its tokens came back without an
  Auth token although the same user is signed in again (a sign-out and sign-in while App Check was awaited).
  This `aborted` cannot be told from the service's own `ABORTED` status, so do not retry on the code
  automatically: the retry runs as whoever is signed in now.
- A `subscribe()` listener that joins later gets no data fetched before the Auth provider announced a new token
  (the same user with other claims) or before the app's Auth provider was replaced (two service accounts, which
  both have no user id); the response to a request of a replaced provider reaches no stream.
- An Auth provider whose `onTokenChanged` cannot be listened to fails every query and ends every `subscribe()`
  stream with its error, not only the first: no query runs without the token-change watch.
- Without a `logger`, warnings go to the `dart:developer` log under the name `firebase_data_connect_dart`, including
  the warning that tokens travel in clear text to an emulator on another machine.
- The `ArgumentError` of variables that break the value rules names the path by the kind of each step
  (`variables.<key>[3].<key>`) and does not repeat map keys, which may be user data.
- `package:firebase_data_connect_dart/flutterfire.dart`: the symbols code from `firebase dataconnect:sdk:generate`
  uses, and `dart run firebase_data_connect_dart:rewrite_generated <directory>`, which points generated code at it
  so that it runs on the VM without Flutter. Its `ConnectorConfig`, `OperationRef`, `QueryRef`, `MutationRef` and
  `QueryResult` share their names with `firebase_data_connect_dart.dart`: import one of the libraries with a prefix.
