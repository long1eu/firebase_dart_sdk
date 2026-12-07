# Setup: a Flutter app that keeps the FlutterFire API

Your code stays on `firebase_core`, `cloud_firestore`, `firebase_auth` and the other official packages. For each
product you add one more package, `<product>_dart_platform`, and it does the work in Dart. This is the shortest path
from an empty app to a working call.

Use another guide when:

- you want the Dart API and not the FlutterFire API: [Setup: Flutter on the pure-Dart clients](setup_flutter_dart.md);
- the program has no Flutter: [Setup: a Dart server or command-line tool](setup_dart_server.md).

## 1. The pubspec

Per product, two lines: the official package and its adapter. `firebase_core` is always needed.

```yaml
dependencies:
  flutter:
    sdk: flutter
  firebase_core: ^5.1.0

  cloud_firestore: ^7.1.0
  cloud_firestore_dart_platform: ^0.2.0

  firebase_auth: ^7.0.1
  firebase_auth_dart_platform: ^0.3.0

  firebase_storage: ^14.1.0
  firebase_storage_dart_platform: ^0.3.0

  firebase_database: ^13.1.0
  firebase_database_dart_platform: ^0.2.0

  firebase_remote_config: ^7.1.0
  firebase_remote_config_dart_platform: ^0.2.0

  cloud_functions: ^7.1.0
  cloud_functions_dart_platform: ^0.1.0
```

Keep only the products you use. Both lines must be in your own `pubspec.yaml`. An adapter that only another package
pulls in is not chosen over FlutterFire's own plugin on Windows and macOS.

The Database and Remote Config adapters need Flutter 3.44 or later, and so does `cloud_functions` 7.1.0. The others
need 3.38 (Auth, Firestore) or 3.32 (Storage). The versions are those of this repository. A version that is not on
pub.dev yet can come from a `git:` dependency with the `path:` of the package.

**Desktop only, one line instead:** `firebase_desktop_dart: ^0.1.0` depends on every adapter, and `useFirebaseDart();`
before `Firebase.initializeApp` selects them on Linux, Windows and macOS (it does nothing on Android, iOS and the web).
The app then lists only the official packages next to it. See its
[README](../../firebase_core/firebase_desktop_dart/README.md).

## 2. Platforms

| Platform | What the adapter does | What you write |
| --- | --- | --- |
| Linux, Windows, macOS | Flutter registers it before `main()`. On Windows and macOS it replaces FlutterFire's native plugin of that product (`cloud_functions` has none on Windows). | nothing |
| Android, iOS, web | Not automatic. The native plugin stays in the build, unused. | one line per product, in `main()` (below) |

On Android, iOS and the web, start `main()` like this. The `use()` calls come before `Firebase.initializeApp`:

```dart flutter
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  CloudFirestoreDart.use();
  FirebaseAuthDart.use();
  FirebaseStorageDart.use();
  FirebaseDatabaseDart.use();
  FirebaseRemoteConfigDart.use();
  FirebaseFunctionsDart.use();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  runApp(const MyApp());
}
```

Each adapter's README says which of these it supports on the web.

## 3. The code in `main`

On Linux, Windows and macOS this is all:

```dart flutter
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  runApp(const MyApp());
}
```

Then call the official API:

```dart flutter
await FirebaseFirestore.instance.doc('cities/SF').set(<String, Object?>{'name': 'San Francisco'});
```

No code is needed for the signed-in user, the disk cache or the app identity:

- **The user.** Firestore, Storage, the Database and Functions use the user of `firebase_auth_dart_platform` by
  default.
  To keep an app's user away from them, pass `shareUserWithAdapters` to `FirebaseAuthDart.use()`.
- **Native `firebase_auth` instead of the adapter** (for example on Android and iOS): add
  `cloud_firestore_dart_flutterfire: ^0.1.5` and call `FlutterFireBridge.useAuthForAdapters();` first in `main()`.
- **The cache.** Firestore and the Database keep a SQLite cache in the application support directory (in memory on
  the web).
- **The session.** The Auth adapter keeps it in the secure store of the platform. When that store cannot be used,
  it keeps it in memory for the run. It never writes it to a file.
- **Android app identity.** Read automatically, for an API key that is limited to the app.

## 4. Options on Linux

`flutterfire configure` does not write options for Linux, and there is no native configuration file. Write
`FirebaseOptions` by hand, with the values of a web app of the project (Firebase console, *Project settings*,
*Your apps*), and return them for Linux in your `firebase_options.dart`:

```dart flutter
const FirebaseOptions linux = FirebaseOptions(
  apiKey: '<YOUR_API_KEY>',
  appId: '1:1234567890:web:0123456789abcdef',
  projectId: 'my-project',
  storageBucket: 'my-project.firebasestorage.app', // Storage
  databaseURL: 'https://my-project-default-rtdb.firebaseio.com', // Realtime Database
);
```

On Windows and macOS `firebase_core` stays native, so the options from `flutterfire configure` work as they are.

## 5. Platform steps that remain

| Platform | Step | Needed for |
| --- | --- | --- |
| macOS | `com.apple.security.network.client` set to `true` in `macos/Runner/DebugProfile.entitlements` and `Release.entitlements` | every product |
| macOS | `keychain-access-groups` with an empty `<array/>` in both files, and a signed build | the session of the Auth adapter (without it the session is kept in memory) |
| Linux | `sudo apt install libsecret-1-dev` to build, and a running Secret Service (GNOME Keyring, KDE Wallet) | the session of the Auth adapter (without the service the session is kept in memory) |
| Windows | The ATL libraries of the Visual Studio Build Tools to build, and an interactive logon | the session of the Auth adapter |
| Android | `<uses-permission android:name="android.permission.INTERNET"/>` in `android/app/src/main/AndroidManifest.xml` (release builds) | every product |
| Android | exclude the secure-store preferences from Auto Backup | the session of the Auth adapter |
| Web | `dart run cloud_firestore_dart_sqlite:setup_web web`, and `CloudFirestoreDart.use(openDatabase: sqliteOpener())` | a Firestore cache on disk (without it the cache is in memory) |

The entitlement block for macOS:

```xml
<key>com.apple.security.network.client</key>
<true/>
<key>keychain-access-groups</key>
<array/>
```

## What to read next

- [The official cloud_firestore API on cloud_firestore_dart](flutterfire_platform.md): how the adapter plugs in.
- [Realtime Database in a FlutterFire app](database_flutter.md).
- The README of each adapter: the options of `use()`, what differs from the native plugin, and what was tried.
