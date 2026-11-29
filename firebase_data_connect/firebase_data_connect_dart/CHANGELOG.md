## 0.1.0

Unreleased.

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
