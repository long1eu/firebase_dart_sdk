# Getting started

This guide takes you from an empty Dart project to a first read and write with
`cloud_firestore_dart`, on the Dart VM (servers, command line tools, Flutter apps) and in the
browser. It assumes you have a Firebase project with a Firestore database, or that you use the
[emulator](emulator_and_testing.md).

`cloud_firestore_dart` is an unofficial port of the Firebase Android SDK. It has been verified
mostly against the Firestore emulator; against production Firestore only a short verification
kit was run, on a Standard edition database.
See [Features and limits](features.md) for what is done and what is not.

> **Setup guides.** For a Flutter app or a server, the shortest path is one of these:
> [FlutterFire API with the `*_dart_platform` adapters](setup_flutterfire_apps.md),
> [Flutter on the pure-Dart clients](setup_flutter_dart.md),
> [a Dart server or command-line tool](setup_dart_server.md).

## Install

```shell
dart pub add cloud_firestore_dart firebase_app_dart
```

`firebase_app_dart` holds the `FirebaseApp` and its `FirebaseOptions`; Firestore needs one to
know the project. For signed-in users or server credentials, also add
[`firebase_auth_providers_dart`](../../firebase_auth/firebase_auth_providers_dart/README.md).

How the three packages fit together: the token provider is set on the app, and the Firestore instance
reads the app's options and token provider once, when it is created.

```mermaid
flowchart LR
  accTitle: How the three packages fit together
  accDescr: A token provider from firebase_auth_providers_dart is set as the authProvider of the FirebaseApp from firebase_app_dart. FirebaseFirestore.instanceFor of cloud_firestore_dart reads the app's options and token provider once and sends requests with the token to Cloud Firestore or the emulator.
  subgraph authPkg["firebase_auth_providers_dart (optional)"]
    provider["FirebaseUserAuth, OAuthTokenProvider<br/>or applicationDefaultCredentials()"]
  end
  subgraph appPkg["firebase_app_dart"]
    app["FirebaseApp<br/>FirebaseOptions: projectId, apiKey, appId"]
  end
  subgraph firestorePkg["cloud_firestore_dart"]
    firestore["FirebaseFirestore.instanceFor(app: app)"]
  end
  backend["Cloud Firestore or the emulator"]
  provider -- "app.authProvider = ..." --> app
  app -- "options and token provider, read once" --> firestore
  firestore -- "requests, with the token if there is one" --> backend
```

## Create the app and the Firestore instance

```dart
import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';

final FirebaseApp app = FirebaseApp.withOptions(
  const FirebaseOptions(
    apiKey: '<the Web API key of the project>',
    appId: '1:1234567890:web:0123456789abcdef',
    projectId: 'my-project',
  ),
);

// Returns at once: the client opens its cache and connects in the background,
// and every operation waits for that.
final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(app: app);
```

- The options are those of a Firebase app of the project. The values of a web app (Firebase
  console, *Project settings*, *Your apps*) work on every platform. The
  [`firebase_app_dart` README](../../firebase_core/firebase_app_dart/README.md) explains how to
  make an application id for a desktop platform.
- `FirebaseFirestore.instanceFor` returns the same instance for the same app and database until that
  instance is terminated. The settings are those of the call that creates it: a later call
  without settings or with equal ones returns the instance, a later call with different settings
  throws a `StateError` (as the JS and Android SDKs refuse new settings once the instance exists).
  The cache opener is only used by the first call. Use `database: 'my-database'` for a named
  database.
- Without a token provider the requests are not authenticated, so the security rules see no
  user. See [Authentication](authentication.md).

The path from `instanceFor` to a first read: the call returns before the client has started, and the
first operation waits for it.

```mermaid
sequenceDiagram
  accTitle: From instanceFor to a first read
  accDescr: FirebaseFirestore.instanceFor returns the instance at once while the client opens its cache in the background. A get() waits until the client has started, listens to the document on the backend and returns the DocumentSnapshot.
  participant code as Your code
  participant fs as Firestore instance
  participant be as Firestore backend
  code->>fs: FirebaseFirestore.instanceFor(app: app)
  fs-->>code: the instance, at once
  Note over fs: opens the cache and starts the client in the background
  code->>fs: cities.doc('SF').get()
  Note over fs: waits until the client has started
  fs->>be: listens to the document
  be-->>fs: the document
  fs-->>code: DocumentSnapshot
```

## Read and write

```dart
final CollectionReference<Map<String, Object?>> cities = firestore.collection('cities');

// Writes complete when the backend has acknowledged them.
await cities.doc('SF').set({'name': 'San Francisco', 'state': 'CA', 'population': 870000});
await cities.doc('SF').update({'population': FieldValue.increment(1)});
final DocumentReference<Map<String, Object?>> added = await cities.add({'name': 'Tokyo'});

// One read.
final DocumentSnapshot<Map<String, Object?>> sf = await cities.doc('SF').get();
print(sf.data());

// A query.
final QuerySnapshot<Map<String, Object?>> californian = await cities
    .where('state', isEqualTo: 'CA')
    .orderBy('population', descending: true)
    .limit(10)
    .get();
for (final QueryDocumentSnapshot<Map<String, Object?>> city in californian.docs) {
  print('${city.id}: ${city.data()}');
}

// Changes in real time, until the subscription is cancelled.
final subscription = cities.where('state', isEqualTo: 'CA').snapshots().listen(
  (QuerySnapshot<Map<String, Object?>> snapshot) {
    for (final DocumentChange<Map<String, Object?>> change in snapshot.docChanges) {
      print('${change.type}: ${change.doc.id}');
    }
  },
);
await subscription.cancel();
await added.delete();
```

The package [`example/`](../../cloud_firestore/cloud_firestore_dart/example/README.md) folder
has a runnable program for each topic: a quick start (`main.dart`), a backend process
(`server.dart`), queries, aggregations, converters, transactions, bundles, snapshot JSON, offline
persistence, the emulator, the lifecycle, Firestore Lite and Pipelines.

## End the program

On the Dart VM the instance keeps network connections and timers open, so a command line
program does not exit while an instance is alive. Terminate it when you are done:

```dart
// Writes that the backend has not acknowledged yet are kept in a persistent
// cache and sent by the next instance; with a memory cache they are lost.
await firestore.waitForPendingWrites();
await firestore.terminate();
```

After `terminate()` the instance cannot be used again; `FirebaseFirestore.instanceFor` creates a new one.
See [the lifecycle](transactions_and_lifecycle.md#lifecycle-terminate) for what
happens to work in progress.

## Flutter

Use the package as a plain Dart package: there is no plugin to register. Create the app and the
instance once, for example in `main()` before `runApp`. To keep the cache across restarts, give
the instance the SQLite opener of `cloud_firestore_dart_sqlite` and a directory from
`path_provider` (see [Offline persistence](offline_persistence.md)). On Flutter 3.38 or later
its `sqlite3` 3.x bundles SQLite with the app; on older ones add `sqlite3_flutter_libs`
(`^0.5.0`, with `sqlite3` 2.x) for that.

Two Flutter specifics:

- **Hot restart** starts a new isolate while the old one may still hold the cache open. The new
  client takes the cache over (see [Several clients on one cache](multiple_clients.md)).
- **Connectivity**: on the VM the client notices a new network address by itself while it is
  offline. You can also feed it the connectivity events of a plugin through
  `PlatformDependencies.onNetworkConnected`; see
  [Connectivity](offline_persistence.md#connectivity).

## The web

The same code runs in the browser (supported in Chrome, tested against the emulator only).
Browsers have no sockets, so there the client talks to Firestore the way the JS SDK does: REST
for one-shot calls, WebChannel for listeners and writes.

- Build the app as any Dart web app, with dart2wasm (`dart compile wasm`, or
  `flutter build web --wasm`). Use dart2js (`dart compile js`, `flutter build web`) only for a
  browser without WebAssembly garbage collection or a dependency that does not compile to wasm:
  compiled to JavaScript, integers above 2^53 lose precision. [Build and serve a web
  app](cookbook.md#build-and-serve-a-web-app-with-dart2wasm) has the commands.
- Do not compile with `-Dprotobuf.omit_field_names=true` or `-Dprotobuf.omit_enum_names=true`;
  the web transport needs those names and refuses to start without them.
- The cache is in memory unless you pass the web opener (IndexedDB or OPFS); see
  [Offline persistence on the web](offline_persistence.md#on-the-web).
- If listeners or writes never complete behind a proxy that buffers streamed responses, use
  long polling:

```dart
final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
  app: app,
  settings: Settings(webExperimentalForceLongPolling: true),
);
```

For a smaller program that only reads and writes, without cache or listeners, see
[Firestore Lite](lite.md). [Platforms](platforms.md) has the details of the web transport, its
measurements and its limits.

## Next steps

- [Queries, data and the API](queries_and_data.md)
- [Transactions and the lifecycle](transactions_and_lifecycle.md)
- [Authentication and App Check](authentication.md)
- [Offline persistence and cache settings](offline_persistence.md)
- [Several clients on one cache](multiple_clients.md)
- [The emulator and testing](emulator_and_testing.md)
- [Firestore Lite](lite.md)
- [Pipelines (preview, Enterprise only)](pipelines.md)
- [Platforms](platforms.md)
- [Features and limits](features.md)
- [Migrating from the `_vm` packages](../migrating_from_vm_packages.md)
