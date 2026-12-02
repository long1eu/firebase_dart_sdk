## 0.1.0

Unreleased.

- The constraint on `firebase_app_dart` is `^0.2.4` instead of `^0.2.3`, the version this package is developed and
  tested with.
- `DataConnect` for a `FirebaseApp` and a `ConnectorConfig`: `executeQuery`, `executeMutation` and typed
  `QueryRef` and `MutationRef`, with GraphQL errors and partial data, Auth and App Check tokens, the emulator
  and `close()`.
- gRPC on the Dart VM and REST on the web.
- `QueryResult.fetchTime` and `MutationResult.fetchTime`: when the response arrived, in UTC.
- Identical queries in flight on one instance, for the same signed-in user, share one request; mutations are never
  shared.
- `QueryRef.subscribe()` emits only the results this instance fetched; server-pushed updates and the
  entity cache are not part of 0.1.0.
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
- Without a `logger`, warnings go to the `dart:developer` log under the name `firebase_data_connect_dart`, so the
  warning that tokens travel in clear text to an emulator on another machine is no longer dropped.
- The `ArgumentError` of variables that break the value rules names the path by the kind of each step
  (`variables.<key>[3].<key>`) and no longer repeats map keys, which may be user data.
- `package:firebase_data_connect_dart/flutterfire.dart`: the symbols code from `firebase dataconnect:sdk:generate`
  uses, and `dart run firebase_data_connect_dart:rewrite_generated <directory>`, which points generated code at it
  so that it runs on the VM without Flutter.

### Breaking (unreleased API)

0.1.0 is not on pub.dev, so these change the shape of the API before its first release. Each line ends with
what to write instead.

- `QueryFetchPolicy` and `DataSource` are gone from `firebase_data_connect_dart.dart`, with the `fetchPolicy`
  parameter of `QueryRef.execute` and `QueryResult.source`: there is no cache, so `cacheOnly`, `preferCache` and
  `DataSource.cache` offered what could not work. Call `execute()`. They stay in `flutterfire.dart`, which
  mirrors FlutterFire.
- The `cache-miss` error code is gone with them (the compat `execute(fetchPolicy: cacheOnly)` still throws
  `DataConnectError` of kind `cacheMiss`).
- `DataConnect.emulator(app, connector: ..., host: 'localhost', port: ..., secure: false)` replaces the `emulatorHost`
  and `emulatorSecure` parameters of `DataConnect(...)`, so a TLS flag without an address cannot be written, and the
  main constructor is production only. For `emulatorHost: '127.0.0.1:9399'` write
  `DataConnect.emulator(app, connector: c, host: '127.0.0.1', port: 9399)`; the host defaults to `localhost`.
- `DataConnect.emulatorHostFromEnvironment` is `DataConnect.emulatorFromEnvironment(app, connector: ...)`, which
  returns the instance for the variable's `host:port`, or null. Write
  `DataConnect.emulatorFromEnvironment(app, connector: c) ?? DataConnect(app, connector: c)`.
- `QueryRef.internal` and `MutationRef.internal` are gone: references have no public constructor. Make them with
  `DataConnect.query` and `DataConnect.mutation`, as before. `QueryRef.fetchForSubscription` and
  `QueryRef.resultOf` left the public class.
- `DataConnectException` takes a `DataConnectExceptionCode` instead of a code string, and has `errorCode`; `code`
  is still the kebab-case text. Compare `error.errorCode == DataConnectExceptionCode.notFound`, or `switch` over it
  with a default branch (new values may be added in any minor release). `GraphqlError.code`, a string, is
  `GraphqlError.errorCode`.
- `GraphqlError.path` is a `List<GraphqlPathSegment>` (`GraphqlFieldSegment`, `GraphqlIndexSegment`) instead of a
  `List<Object>` of strings and ints. Switch over the sealed type, or `join('.')` as before. The constructor takes
  `Iterable`s.
- The `elapsed`, `now` and `transportFactory` test parameters of `DataConnect(...)` moved to
  `DataConnect.test(...)`.
- `DataConnect.isClosed` is public and has no side effect: it is true after `close()` and once the app is deleted.
  The instance still closes itself when the app is deleted, and a call made between the deletion and its event
  finds it closed.
- A call made after `close()` (or once the app is deleted) throws a `StateError` instead of failing with
  `client-closed`, which now means only a call in flight when the instance closed. `QueryRef.subscribe()` is a call
  too: after `close()` it throws a `StateError` at once, where it returned a stream that ended with `client-closed`.
  A stream obtained before `close()` still ends with `client-closed`, whether it was listened to before or after.
  `DataConnect.query()` and `mutation()` throw a `StateError` at once after `close()` too; a reference made before
  still fails its `execute()` with one. Migration: catch `StateError` (or check `isClosed`) where code matched
  `client-closed` on a call made after `close()`, `query()`, `mutation()` and `subscribe()` included.
- `DataConnect.close()` now waits for the subscription streams to end, not only for the transport. It does not
  wait for its listeners on the app's streams (`onTokenChanged`, the deletion event) to be cancelled.
- `QueryRef.subscribe()` documents its stream (broadcast, first listener fetches, late listeners get the last
  data, errors and `close()`); behaviour is unchanged.
- `flutterfire.dart` and `firebase_data_connect_dart.dart` now share five names (`ConnectorConfig`, `OperationRef`,
  `QueryRef`, `MutationRef`, `QueryResult`) instead of seven: import one of them, or the other with a prefix.
