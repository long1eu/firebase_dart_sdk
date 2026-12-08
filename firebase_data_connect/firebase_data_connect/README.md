# firebase_data_connect (override package)

An unofficial package with the name of FlutterFire's
[`firebase_data_connect`](https://pub.dev/packages/firebase_data_connect), for a Flutter app whose generated Data
Connect code should run on [`firebase_data_connect_dart`](../firebase_data_connect_dart), the pure-Dart client of
this repository, instead of FlutterFire's plugin. The code that `firebase dataconnect:sdk:generate` writes imports
`package:firebase_data_connect/firebase_data_connect.dart`; with this package in `dependency_overrides` that import
is this package, and the generated code compiles unchanged and needs no rewrite after each generate.

You need it for a Flutter app on Linux, Windows or macOS desktop, next to the other adapters of this repository
(`firebase_desktop_dart`, or the `*_dart_platform` packages). It is not on pub.dev: the name belongs to FlutterFire,
so the app takes it from git. It is not affiliated with or endorsed by Google or Firebase.

> **Status: 0.1.0, from git only.** Tested with `flutter test`: three samples of generated code (two from
> firebase-tools 15.18.0, one from FlutterFire's own example) compile against it, and a generated query and mutation
> run over gRPC against a fake Data Connect service, with the tokens of the configured providers. It has not run in
> a desktop build, against the Data Connect emulator through this package, or against a production project.

## How to add it

The override replaces FlutterFire's `firebase_data_connect` for the whole app, on every platform it builds for. Keep
`firebase_data_connect` in `dependencies` (the generated code names it) and add the override:

```yaml
dependencies:
  firebase_core: ^5.1.0
  firebase_data_connect: ^0.4.2 # the generated code imports it
  firebase_desktop_dart: ^0.1.0 # or the *_dart_platform packages the app uses

dependency_overrides:
  firebase_data_connect:
    git:
      url: https://github.com/long1eu/firebase_dart_sdk
      path: firebase_data_connect/firebase_data_connect
      ref: main # or a commit, to pin it
```

`firebase_data_connect_dart` and `firebase_app_dart` come with it from pub.dev. `flutter pub get` prints that the
package is overridden; `pubspec.lock` records the commit.

Then initialise Firebase as for the other adapters and use the generated connector as before:

```dart
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_data_connect/firebase_data_connect.dart';
import 'package:flutter/widgets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  // The generated connector calls FirebaseDataConnect.instanceFor like this, with the FlutterFire app.
  final FirebaseDataConnect dataConnect = FirebaseDataConnect.instanceFor(
    connectorConfig: ConnectorConfig('us-central1', 'my-connector', 'my-service'),
    sdkType: CallerSDKType.generated,
  );
  dataConnect.useDataConnectEmulator('127.0.0.1', 9399); // for the emulator only
}
```

On Linux pass the options of a web app of the project to `Firebase.initializeApp` (`firebase_desktop_dart`'s README
says how to get them). On Linux this package installs a small pure-Dart `firebase_core` before `main()` when no
other package did, by the same rule as the adapters of this repository, so an app with no other adapter still
starts. On Windows and macOS `firebase_core` stays native.

To go back to FlutterFire's plugin, remove the `dependency_overrides` entry.

## What it maps

`FirebaseDataConnect.instanceFor({app, sdkType, connectorConfig, cacheSettings})` takes the FlutterFire
`FirebaseApp` (by default `Firebase.app()`), as FlutterFire's does, and caches one instance per app name and
connector. The instance runs on the `firebase_app_dart` app of the same name and options: the one another adapter of
this repository already made for the FlutterFire app, or a new one, deleted with the FlutterFire app. A FlutterFire
app deleted and created again under the name gets a new instance; a reference made before keeps the earlier one.

### The signed-in user

The calls carry the ID token of the signed-in user, with nothing to pass, when the auth implementation is registered
at the start of `main` as the source of the user, as for the other adapters:

- `firebase_auth_dart_platform`: `FirebaseAuthDart.use()` (`useFirebaseDart()` of `firebase_desktop_dart` calls it);
- the official `firebase_auth`: `FlutterFireBridge.useAuthForAdapters()` of `cloud_firestore_dart_flutterfire`.

With none registered the calls carry no user, and one line says so. For another source of tokens, pass
`tokenProviderFor`:

```dart
import 'package:firebase_auth_dart_platform/firebase_auth_dart_platform.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_data_connect/firebase_data_connect_dart_setup.dart';

FirebaseDataConnectDart.use(
  tokenProviderFor: (FirebaseApp app) => FirebaseAuthDart.userAuthFor(app),
);
```

### App Check

The calls carry no App Check token unless `appCheckProviderFor` gives a provider. For the official
`firebase_app_check`:

```dart
import 'package:cloud_firestore_dart_flutterfire/cloud_firestore_dart_flutterfire.dart';
import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_data_connect/firebase_data_connect_dart_setup.dart';

FirebaseDataConnectDart.use(
  appCheckProviderFor: (FirebaseApp app) {
    final FirebaseAppCheck appCheck = FirebaseAppCheck.instanceFor(app: app);
    return FlutterFireAppCheckProvider(
      getToken: appCheck.getToken,
      onTokenChange: appCheck.onTokenChange,
    );
  },
);
```

FlutterFire's plugin takes `FirebaseAuth.instanceFor(app)` and `FirebaseAppCheck.instanceFor(app)` by itself. This
package takes the user from the registered auth implementation, as the other adapters of this repository do, and App
Check only when asked: `firebase_app_check` has no Linux implementation, and the other adapters do the same.

Call `FirebaseDataConnectDart.use` at the start of `main`, before `Firebase.initializeApp`; it throws a `StateError`
once an instance exists. It is in `package:firebase_data_connect/firebase_data_connect_dart_setup.dart`, so that the
library generated code imports has FlutterFire's names only.

## Where it differs from FlutterFire

Everything but `instanceFor` is the `flutterfire.dart` library of `firebase_data_connect_dart`; its
[README](../firebase_data_connect_dart/README.md#generated-code) lists where that differs from FlutterFire 0.4.2. In
short:

- `subscribe()` emits only the results this instance fetched (no server push), and logs that once.
- `cacheSettings` turns on the client's cache of query results, which shares entities when a response names them. This package
  sets no store for `CacheStorage.persistent` yet: the cache is in memory, with one warning, unless the app sets
  `FirebaseDataConnect.persistentCacheStore` (for example to `sqliteCacheStore(directory)` of
  `firebase_data_connect_dart_sqlite`) before the first `instanceFor`. `cacheOnly` on a miss fails with the code
  `cacheMiss`.
- `DataConnectError` extends `firebase_app_dart`'s `FirebaseException`, so `on FirebaseException` with the
  `firebase_core` class does not catch it.
- `FirebaseDataConnect.app` is the `firebase_app_dart` app, not the FlutterFire one, and `cachedInstances`, `auth`,
  `appCheck`, `transport`, `transportOptions`, `options`, `cacheManager`, `checkTransport()` and
  `checkAndInitializeCache()` do not exist. Generated code uses none of them.

## Without Flutter

A Dart program without Flutter cannot use this package (it depends on `firebase_core` and Flutter). It runs the
rewrite command of `firebase_data_connect_dart` on the generated directory instead; see that package's README.

## Documentation

- The guide: [docs/guides/data_connect.md](../../docs/guides/data_connect.md).
- Parity with FlutterFire and the official SDKs: [docs/data_connect_parity.md](../../docs/data_connect_parity.md);
  why this package exists (D11) and how it maps the app (D16):
  [docs/data_connect_decisions.md](../../docs/data_connect_decisions.md).

This package is not affiliated with, endorsed by or supported by Google LLC or Firebase. "Firebase" is a trademark
of Google LLC.
