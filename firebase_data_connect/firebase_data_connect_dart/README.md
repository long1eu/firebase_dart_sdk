# firebase_data_connect_dart

Unofficial pure-Dart client of Firebase Data Connect: run the queries and mutations of a connector, with typed
references, GraphQL errors that carry the partial data, Auth and App Check tokens, and the emulator, on the Dart
VM (macOS, Windows, Linux, servers, command-line tools) over gRPC and on the web (dart2js and dart2wasm) over
REST. A compatibility library lets the Dart code that `firebase dataconnect:sdk:generate` writes run on the VM
without Flutter.

Status: on pub.dev. The client was built against the emulator and the official SDKs'
source. The production verification kit (`tool/verify_production_data_connect/`) checks a real project, only after
the owner's approval; it ran against one on 2026-12-25 (what it measured:
[docs/data_connect_decisions.md](../../docs/data_connect_decisions.md)).

Not built: server-pushed (realtime) subscriptions. There is an optional cache of query results
([The cache](#the-cache)), which shares the values of a row between results when a response names it. See [Limits](#limits).

## Install

Add the package; pub.dev also supplies `firebase_app_dart` and the internal transport packages it builds on:

```yaml
dependencies:
  firebase_app_dart: ^0.2.4
  firebase_data_connect_dart: ^0.1.0
```

Inside this repository the package needs no overrides: it is a member of the root pub workspace, which resolves
the three internal packages (`_firebase_transport_dart`, `_firebase_transport_grpc_dart` and `firebase_app_dart`)
to the sibling directories (`dart pub get` at the repository root).

Dart 3.8 or later. No Flutter dependency.

## Use

A `DataConnect` is one connector of one `FirebaseApp`. The three parts of the connector are the ones in
`dataconnect.yaml` (`location`, `serviceId`) and `connector.yaml` (`connectorId`).

```dart
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';

Future<void> readAndWrite() async {
  final FirebaseApp app = FirebaseApp.withOptions(
    const FirebaseOptions(
      apiKey: 'AIzaSyDummyDummyDummyDummyDummyDummyDum', // placeholder: use your own key
      appId: '1:123456789012:web:0123456789abcdef',
      projectId: 'my-project',
    ),
  );
  final DataConnect dataConnect = DataConnect(
    app,
    connector: const ConnectorConfig(
      location: 'us-central1',
      serviceId: 'my-service',
      connector: 'my-connector',
    ),
  );

  final QueryRef<List<String>, void> listItems = dataConnect.query<List<String>, void>(
    'ListItems',
    decode: (Map<String, Object?> data) => <String>[
      for (final Object? item in data['items']! as List<Object?>)
        (item! as Map<String, Object?>)['name']! as String,
    ],
  );
  final QueryResult<List<String>, void> result = await listItems.execute();
  print(result.data);

  await dataConnect.executeMutation('CreateItem', variables: <String, Object?>{'name': 'first'});
  await dataConnect.close();
}
```

`executeQuery` and `executeMutation` take an operation name and a variables map and return the raw `data` map.
`query` and `mutation` return typed references: `decode` turns the data map into your type, and
`encodeVariables` turns your variables object into the map the server expects. `app` needs the `projectId`; the
app id is sent on every call and the API key on the web.

### Errors

Every failure of a call is a `DataConnectException` with an `errorCode`, a `DataConnectExceptionCode` (a bad argument
is an `ArgumentError` and a missing app id or API key a `StateError`, both before anything is sent): the gRPC status
names (`unauthenticated`, `notFound`, `unavailable`, ...), and `partialError`, `invalidResponse`, `codecFailed` and
`clientClosed`. `code` is the kebab-case text of the same value (`not-found`). New values may be added in any minor
release, so a `switch` needs a default branch. GraphQL errors in a successful response arrive as a
`DataConnectOperationException` with `partialError`, the `errors`, and the data the server returned:

```dart
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';

Future<void> handleErrors(DataConnect dataConnect) async {
  try {
    await dataConnect.executeQuery('ListItems');
  } on DataConnectOperationException<Object?> catch (e) {
    print('partial result: ${e.rawData}, first error: ${e.errors.first.message}');
  } on DataConnectException catch (e) {
    switch (e.errorCode) {
      case DataConnectExceptionCode.unauthenticated:
        print('sign in first');
      default:
        print('${e.code}: ${e.message}');
    }
  }
}
```

A mutation that reports GraphQL errors may still have written: read `rawData` before you retry it. No
`DataConnectException.message`, `toString` or log line holds a token, the API key, a URL with a query, variables or
result data; the server's own text on such an exception reaches you only as `serverMessage`, with control characters
removed. A `GraphqlError` in `errors`, and `rawData`, carry the server's own message and data, unsanitized: treat
them as untrusted and do not log them blindly.

## The cache

Without `CacheSettings` there is no cache and every query goes to the server. With them the client keeps the last
result of each query (per operation name and variables), in memory:

```dart
final DataConnect cached = DataConnect(
  app,
  connector: const ConnectorConfig(
    location: 'us-central1',
    serviceId: 'my-service',
    connector: 'my-connector',
  ),
  cache: const CacheSettings(maxAge: Duration(minutes: 5)),
);
final QueryRef<Map<String, Object?>, void> movies = cached.query<Map<String, Object?>, void>(
  'ListMovies',
  decode: (Map<String, Object?> data) => data,
);
// The default policy, preferCache: the cache when this instance fetched the result less than
// five minutes ago, else the server.
final QueryResult<Map<String, Object?>, void> result = await movies.execute();
print(result.source); // DataSource.server or DataSource.cache
// Never the server: a result of any age, or the error code cacheMiss.
await movies.execute(fetchPolicy: FetchPolicy.cacheOnly);
// Always the server.
await movies.execute(fetchPolicy: FetchPolicy.serverOnly);
```

What to know before relying on it (the [guide](https://github.com/long1eu/firebase_dart_sdk/blob/main/docs/guides/data_connect.md#the-cache) has the rest):

- `maxAge` is zero by default: `preferCache` then always asks the server, and the cache serves `cacheOnly` and the
  first event of `subscribe()`.
- A mutation of the instance, and a new token of the user, end the freshness of every cached result. A result of
  an earlier run of the program is never fresh. The official Android and iOS SDKs do neither.
- Each user has a cache of their own. It is deleted when the user signs out or another user signs in. A caller
  whose token does not say who the user is (a service account) has no cache.
- Never give an alias of a released query to another field; use a new alias. A result cached before can show the value
  of the other field: after an update of the app (a cache on disk), or, also with `preferCache`, when the
  connector is deployed again while the app runs. After such a change call `clearCache()` once at the first start of the updated app.
- A cached result is what the user was answered with the claims of its `fetchTime`. New claims do not delete it.
- To keep the cache across restarts on the Dart VM and in Flutter, add
  [`firebase_data_connect_dart_sqlite`](https://github.com/long1eu/firebase_dart_sdk/tree/main/firebase_data_connect/firebase_data_connect_dart_sqlite)
  and pass `store: sqliteCacheStore(directory)`. Its files are clear text. On the web the cache is in memory only.
- On a connector with `clientCache` under `generate:` in its `connector.yaml`, responses name their rows: the plain
  values of a row are kept once per user, and the other cached results that hold it show its newer value. Lists,
  counts and relations stay as each query received them. On any other connector results are cached whole. A mutation
  does not update a cached list.

## The emulator

`firebase emulators:start --only dataconnect` serves REST and gRPC (plaintext) on one port, 9399 by default.
Make the instance with `DataConnect.emulator(app, connector: ..., port: 9399)` (`host` is `localhost` unless you
pass one); the address is checked when the instance is made. No constructor reads the environment by itself, so a
program that wants the usual variable says so:

```dart
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';

const ConnectorConfig connector = ConnectorConfig(
  location: 'us-central1',
  serviceId: 'test-service',
  connector: 'test-connector',
);

DataConnect emulatorClient(FirebaseApp app) =>
    DataConnect.emulatorFromEnvironment(app, connector: connector) ??
    DataConnect.emulator(app, connector: connector, port: 9399);
```

`DataConnect.emulatorFromEnvironment` reads `FIREBASE_DATA_CONNECT_EMULATOR_HOST` (null on the web). The
emulator does not check token signatures: an ID token whose payload has `sub` or `user_id` is accepted, a token
without it is `unauthenticated`, and an operation with `@auth(level: PUBLIC)` is accepted with no token at all. A test can
therefore use an app with a test token provider. `DataConnect.emulator(..., secure: true)` uses TLS; a non-loopback host without it
sends tokens in clear text and the client logs one warning.

This repository ships a ready service for tests: `tool/start_data_connect_emulator.sh [port]` (default 9499) starts
the emulator on the fixture in `tool/data_connect_emulator/dataconnect/` and prints the variable to export. The
emulator binary downloads once with `firebase setup:emulators:dataconnect`.

## Transports

| Platform | Transport | Notes |
|---|---|---|
| Dart VM | gRPC (`ConnectorService/ExecuteQuery`, `/ExecuteMutation`) | one HTTP/2 connection per `DataConnect`, through `_firebase_transport_grpc_dart` |
| Web | REST (`POST .../connectors/{connector}:executeQuery`) | `package:http`'s `BrowserClient`; the API key goes in the `key` query parameter, as in the JS SDK |

The two are not interchangeable: the web build does not include `package:grpc`, `package:protobuf` or
`package:fixnum` (`tool/check_web_imports.dart` checks that in CI), and the VM does not use REST.

## Generated code

`firebase dataconnect:sdk:generate` writes Dart code for FlutterFire's `firebase_data_connect`. The generator has
no option for another runtime package, so the code imports `package:firebase_data_connect/firebase_data_connect.dart`
and `package:flutter/foundation.dart`. Two ways to run it with this package:

1. **Without Flutter** (VM programs, servers, command-line tools): run the rewrite command on the generated
   directory after every `firebase dataconnect:sdk:generate`:

       dart run firebase_data_connect_dart:rewrite_generated lib/generated

   It replaces the first import with `package:firebase_data_connect_dart/flutterfire.dart` and the second with
   `package:meta/meta.dart`, and refuses (exit 1, nothing written) when a file imports another `package:flutter/`
   library. It is idempotent; `--check` writes nothing and exits 1 when a file would change. The app depends on
   `firebase_data_connect_dart` and `meta`.
2. **In a Flutter app**: the override package named `firebase_data_connect`
   ([firebase_data_connect/firebase_data_connect](../firebase_data_connect/README.md)), added from git under
   `dependency_overrides`, lets the generated code compile unchanged and maps the FlutterFire `FirebaseApp`.

`package:firebase_data_connect_dart/flutterfire.dart` provides the symbols the generator uses with FlutterFire
0.4.2's names (`FirebaseDataConnect`, `ConnectorConfig`, `CallerSDKType`, `QueryRef`, `MutationRef`,
`OperationResult`, `Optional`, `Timestamp`, `AnyValue`, the serializers and `DataConnectError`). Both libraries
define `ConnectorConfig`, `OperationRef`, `QueryRef`, `MutationRef` and `QueryResult`: import one, or the other with
a prefix. Both also define `CacheSettings` and `DataSource`; `QueryFetchPolicy` and `CacheStorage` exist only in
`flutterfire.dart`. `FirebaseDataConnect.instanceFor` uses the default app of `firebase_app_dart`
(`Firebase.app()`), so initialise it first.

```dart
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/flutterfire.dart' as compat;

Future<void> useGeneratedCode() async {
  await Firebase.initializeApp(
    options: const FirebaseOptions(
      apiKey: 'AIzaSyDummyDummyDummyDummyDummyDummyDum', // placeholder: use your own key
      appId: '1:123456789012:web:0123456789abcdef',
      projectId: 'my-project',
    ),
  );
  final compat.FirebaseDataConnect dataConnect = compat.FirebaseDataConnect.instanceFor(
    connectorConfig: compat.ConnectorConfig('us-central1', 'my-connector', 'my-service'),
  );
  dataConnect.useDataConnectEmulator('127.0.0.1', 9399);
}
```

Differences from FlutterFire that matter to generated code:

- `QueryRef.subscribe()` exists, but in 0.1.0 it emits only the results this instance fetched (the first call
  fetches once, and every later `execute()` of the same query feeds the listeners). The first `subscribe()` of an
  instance logs that server push is not supported.
- `cacheSettings` turns on [the cache](#the-cache).
  `CacheStorage.persistent` (the default off the web) uses the store in `FirebaseDataConnect.persistentCacheStore`;
  while that is null the cache is in memory and one warning is logged. `cacheOnly` on a miss throws
  `DataConnectError` with the code `cacheMiss`.
- `DataConnectError` extends this repository's `FirebaseException` (from `firebase_app_dart`), not
  `firebase_core`'s: `on FirebaseException` with the FlutterFire class does not catch it.
- Not provided because they expose FlutterFire plugin types: `cachedInstances`, `auth`, `appCheck`, `transport`,
  `transportOptions`, `options`, `cacheManager`, `checkTransport()`, `checkAndInitializeCache()`.
- References made before `useDataConnectEmulator` use the emulator, and subscribe streams from before the switch
  end with `client-closed`.

## Tokens and retries

The Auth ID token and the App Check token are read from the `FirebaseApp` before each attempt, never cached by this
package. A failure of the Auth provider fails the call (`unauthenticated`); a missing or failed App Check token
never does. A call that the server refuses with `unauthenticated` after sending an ID token invalidates the Auth
token (at most once per 60 seconds) and is sent once more if a new token came back. This applies to mutations too:
the server refuses with `unauthenticated` before the operation runs (measured in production by the production kit,
item P14). Other errors are never retried, because a retried
mutation may run twice. Each attempt has a 60 second deadline (`requestTimeout`), including its token wait, so a
call retried after `unauthenticated` can take up to twice that.

## Limits

- One `DataConnect` is one connector; on the VM it holds one HTTP/2 connection. Two instances are two connections.
- Response bodies over 16 MiB fail with `invalid-response`. On the VM the check runs on the announced length before
  allocation, where the HTTP/2 library lets the wrapper see it. Results deeper than data depth 100 fail with
  `invalid-response`.
- Integers in variables must lie within ±(2^53 − 1); a larger one throws `ArgumentError`. On dart2js a JSON
  number beyond that bound cannot be told from a `double`, so it is sent as the finite `double` it is (only an
  infinite one is refused). GraphQL `Int64` travels as a decimal string through generated helpers, so it is not
  affected.
- Numbers in results arrive as `int` when integral and `double` otherwise. Read a `Float` as
  `(v as num).toDouble()`.
- Integers in results beyond ±(2^53 − 1) arrive rounded on both platforms (on the VM through gRPC, as a `Struct`
  holds doubles; on the web as a JavaScript number). Schemas carry such values as strings (`Int64` does).
- A call retried after `unauthenticated` can take up to twice `requestTimeout`.
- `QueryRef.subscribe()` emits only results this instance fetched, not changes made elsewhere.
- Generated code on the VM needs the rewrite command after every `firebase dataconnect:sdk:generate`.
- The cache holds query results per user, bounded at 16 MiB of JSON text per user in memory. It shares the
  values of a row only on a connector with `clientCache`, it is not persistent without
  `firebase_data_connect_dart_sqlite`, and it never sees a change made by another instance or device.
- No `Vector` values (the generator refuses them as well).
- The error extensions of a GraphQL error come from the copied protos on the VM and from the JSON body on the web,
  so a key newer than the protos appears on the web only.

## Documentation

- The guide: [docs/guides/data_connect.md](../../docs/guides/data_connect.md).
- How the client compares with the JS, Android and iOS SDKs and with FlutterFire:
  [docs/data_connect_parity.md](../../docs/data_connect_parity.md); why it differs and what was rejected:
  [docs/data_connect_decisions.md](../../docs/data_connect_decisions.md).
- Examples in [example/](example): `main.dart` (VM, against the emulator), `web/main.dart` (browser) and
  `generated_main.dart` (generated code on the VM; it needs a connector named `probe-connector` in a service named
  `probe-service`, which this repository does not ship, so against the fixture of `tool/data_connect_emulator/` it
  answers `not-found`).
- The production kit (how to run it, and what it costs): [tool/verify_production_data_connect](../../tool/verify_production_data_connect/README.md).

This package is not affiliated with, endorsed by or supported by Google LLC or Firebase. "Firebase" is a trademark
of Google LLC.
