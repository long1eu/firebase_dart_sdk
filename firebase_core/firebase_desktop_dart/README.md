# firebase_desktop_dart

Unofficial. Not affiliated with Google or Firebase.

Runs a FlutterFire app (one written against `firebase_core`, `cloud_firestore`, `firebase_auth`, ...) on Linux,
Windows and macOS with one dependency and one call. It depends on the `*_dart_platform` adapters of this repository and
makes each one the implementation of its FlutterFire package; the work is done by the pure-Dart clients under them.

> **Status: first release (0.1.0).** Unit-tested: the call installs each adapter, and `only:` limits it. Each
> adapter's own README says what was run on which platform.

## Quick start

```yaml
dependencies:
  firebase_core: ^5.1.0
  cloud_firestore: ^7.1.0 # and the other FlutterFire packages the app uses
  firebase_desktop_dart: ^0.1.0
```

```dart
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_desktop_dart/firebase_desktop_dart.dart';
import 'package:flutter/material.dart';

import 'firebase_options.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  useFirebaseDart(); // before Firebase.initializeApp
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  runApp(const MyApp());
}
```

`firebase_options.dart` comes from `flutterfire configure`. The pure-Dart clients use a web app's options (API key,
app id, project id). Where the generated file has no options for Linux, return the options of a web app of the project
for Linux in `DefaultFirebaseOptions.currentPlatform`.

The package needs Dart ^3.12 and Flutter >=3.44.

## Platforms

| Platform | What `useFirebaseDart()` does |
| --- | --- |
| Linux | FlutterFire has no Linux plugins. The adapters would register themselves anyway; the call is what makes the setup the same as on the other desktops. A small pure-Dart `firebase_core` is installed too. |
| Windows | Replaces the native FlutterFire plugins (the C++ SDK) of each product with the adapters. `firebase_core` stays native. |
| macOS | Optional: the native FlutterFire plugins work on macOS. The call replaces them with the adapters, for an app that wants the same code on every desktop. `firebase_core` stays native. |
| Android, iOS, web | Nothing. The native FlutterFire plugins stay. |

The adapters are pulled in as dependencies of this package, not of the app, so on Windows and macOS Flutter registers
FlutterFire's native plugins before `main()`. The call then installs the adapters over them. The native plugins stay in
the build; nothing calls them.

## Choosing the products

By default the call selects Firestore, Auth, Storage, Realtime Database, Cloud Functions and Remote Config. `only:`
limits it:

```dart
useFirebaseDart(only: {FirebaseDartProduct.firestore, FirebaseDartProduct.auth});
```

Analytics is not in the default set: it has no default transport, and without one the first `FirebaseAnalytics` call
throws. To use it, add it to `only:` and configure it (see its README):

```dart
useFirebaseDart(only: {...FirebaseDartProduct.defaultProducts, FirebaseDartProduct.analytics});
FirebaseAnalyticsDart.configure(
  // ignore: experimental_member_use
  transport: AnalyticsTransport.gtag(measurementId: 'G-XXXXXXXXXX'),
);
```

Each product gets its adapter's defaults. For other options, call that adapter's `use(...)` after `useFirebaseDart()`
and before the product's first use; the later call replaces the configuration:

```dart
useFirebaseDart();
CloudFirestoreDart.use(openDatabase: sqliteOpener(directory: myDirectory));
```

That needs the adapter (here `cloud_firestore_dart_platform`) in the app's own `pubspec.yaml`.

## What each product needs

| Product | Adapter | Defaults, and what the platform needs |
| --- | --- | --- |
| Firestore | [`cloud_firestore_dart_platform`](https://github.com/long1eu/firebase_dart_sdk/blob/main/cloud_firestore/cloud_firestore_dart_platform/README.md) | Offline cache in SQLite under the application support directory. |
| Auth | [`firebase_auth_dart_platform`](https://github.com/long1eu/firebase_dart_sdk/blob/main/firebase_auth/firebase_auth_dart_platform/README.md) | Session in the system's secret store: libsecret on Linux (`libsecret-1-dev` to build, a running Secret Service), DPAPI on Windows, the keychain on macOS (the `keychain-access-groups` entitlement). Without it, the session is kept in memory for the run. The signed-in user is the default user of the other products. |
| Storage | [`firebase_storage_dart_platform`](https://github.com/long1eu/firebase_dart_sdk/blob/main/firebase_storage/firebase_storage_dart_platform/README.md) | Nothing beyond the network. |
| Realtime Database | [`firebase_database_dart_platform`](https://github.com/long1eu/firebase_dart_sdk/blob/main/firebase_database/firebase_database_dart_platform/README.md) | Persistence on, in SQLite under the application support directory. |
| Cloud Functions | [`cloud_functions_dart_platform`](https://github.com/long1eu/firebase_dart_sdk/blob/main/cloud_functions/cloud_functions_dart_platform/README.md) | Nothing beyond the network. |
| Remote Config | [`firebase_remote_config_dart_platform`](https://github.com/long1eu/firebase_dart_sdk/blob/main/firebase_remote_config/firebase_remote_config_dart_platform/README.md) | A file store under the application support directory, one process at a time. |
| Analytics (not default) | [`firebase_analytics_dart_platform`](https://github.com/long1eu/firebase_dart_sdk/blob/main/firebase_analytics/firebase_analytics_dart_platform/README.md) | A transport from `FirebaseAnalyticsDart.configure`. |

A sandboxed macOS app also needs the `com.apple.security.network.client` entitlement, as with the native plugins.

## License

Apache License 2.0; see [LICENSE](LICENSE) and [NOTICE](NOTICE).
