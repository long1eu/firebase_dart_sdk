# Setup: Flutter on the pure-Dart clients

Your code uses the Dart APIs (`FirebaseFirestore.instanceFor`, `FirebaseUserAuth`, `FirebaseDatabase`) on every
platform. One package, `firebase_flutter_dart`, does the setup in one call. This is the shortest path from an empty
app to a working call.

Use another guide when:

- you want to keep the FlutterFire API: [Setup: a Flutter app that keeps the FlutterFire API](setup_flutterfire_apps.md);
- the program has no Flutter: [Setup: a Dart server or command-line tool](setup_dart_server.md).

## 1. The pubspec

One line. The package is not published yet, so take it from the repository:

```yaml
dependencies:
  flutter:
    sdk: flutter
  firebase_flutter_dart:
    git:
      url: https://github.com/long1eu/firebase_dart_sdk
      path: firebase_core/firebase_flutter_dart
```

It needs Flutter 3.38 or later. It brings the Firestore and Realtime Database clients, Auth, the SQLite caches, the
secure store and the app identity. Storage and Remote Config are not part of it: add `firebase_storage_dart` or
`firebase_remote_config_dart` yourself.

## 2. The code

```dart flutter
import 'package:firebase_flutter_dart/firebase_flutter_dart.dart';
import 'package:firebase_flutter_dart/firestore.dart';
import 'package:flutter/material.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final FirebaseFlutter firebase = await FirebaseFlutter.initialize(
    const FirebaseOptions(
      apiKey: '<YOUR_API_KEY>',
      appId: '1:1234567890:web:0123456789abcdef',
      projectId: 'my-project',
    ),
  );
  final FirebaseFirestore firestore = firebase.firestore();
  await firestore.doc('cities/SF').set(<String, Object?>{'name': 'San Francisco'});
  runApp(const MyApp());
}
```

The options are those of a web app of the project (Firebase console, *Project settings*, *Your apps*). They work on
every platform.

`FirebaseFlutter.initialize` does these steps, and you write none of them:

- reads the app's package name and signing SHA-1 (Android) or bundle ID (iOS, macOS), for an API key that is limited
  to the app;
- creates the `FirebaseApp` with the app lifecycle (pause, resume, quit). Connectivity events are used only when you pass them;
- creates Auth (`firebase.auth`) with the session in the secure store, or in memory for the run when the store cannot
  be used (never a file), and makes it the user of Firestore and the Database;
- finds the application support directory for the caches;
- closes the Firestore instances and the databases when a desktop app quits.

For the Realtime Database, import `package:firebase_flutter_dart/database.dart` and call `firebase.database()` once.
Its names overlap with those of Firestore, so it has its own library.

The caches are SQLite files, in memory on the web. For the Auth emulator pass `authEmulatorHost: '127.0.0.1:9099'`
to `initialize`; for the Firestore emulator pass `Settings().withEmulator(host, port)` to `firebase.firestore`.

## 3. Platform steps

| Platform | Step | Needed for |
| --- | --- | --- |
| macOS | `com.apple.security.network.client` set to `true` in `macos/Runner/DebugProfile.entitlements` and `Release.entitlements` | every product |
| macOS | `keychain-access-groups` with an empty `<array/>` in both files, and a signed build | the session (without it the session is kept in memory) |
| Linux | `sudo apt install libsecret-1-dev` to build, and a running Secret Service | the session (without the service the session is kept in memory) |
| Windows | The ATL libraries of the Visual Studio Build Tools to build, and an interactive logon | the session |
| Android | `<uses-permission android:name="android.permission.INTERNET"/>` in `android/app/src/main/AndroidManifest.xml` (release builds) | every product |
| Android | exclude the secure-store preferences from Auto Backup | the session |
| Web | nothing: both caches are in memory | |

The entitlement block for macOS:

```xml
<key>com.apple.security.network.client</key>
<true/>
<key>keychain-access-groups</key>
<array/>
```

## What to read next

- [Flutter](flutter.md): a `StreamBuilder` over a query, snapshot metadata, connectivity and the app lifecycle.
- [Authentication and App Check](authentication.md): sign in with `firebase.auth`.
- The [`firebase_flutter_dart` README](../../firebase_core/firebase_flutter_dart/README.md): the options of
  `initialize`, `FlutterPlatformDependencies` and connectivity events.
