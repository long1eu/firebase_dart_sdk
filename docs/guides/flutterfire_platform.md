# The official cloud_firestore API on cloud_firestore_dart

`cloud_firestore_dart_platform` (in `cloud_firestore/cloud_firestore_dart_platform`, version 0.1.4 on
pub.dev) lets a Flutter app keep the official `cloud_firestore` API while `cloud_firestore_dart` does the
work. Use it on Linux, where the official plugin has no implementation, or on any platform when you want one Dart
implementation everywhere.

Tried on Debian 13 (trixie), x86_64, with Flutter 3.44.9 on 2026-11-16: the Linux desktop app
[`examples/flutterfire_on_linux`](../../examples/flutterfire_on_linux/), written only against the official API,
built in debug, registered the package with no code, and passed its integration tests against the emulator under
Xvfb, including the disk cache across a restart. On 2026-11-20 the same app was built in release and run in an
Ubuntu 24.04 arm64 container (in a VM on an Apple Silicon Mac), with screenshots in light and dark. Other
platforms, profile builds, physical ARM boards and production projects are not tried yet.

## How the official plugin finds its implementation

`cloud_firestore` (the app-facing package) does no Firestore work itself. Each `FirebaseFirestore` asks
`FirebaseFirestorePlatform.instance` (from `cloud_firestore_platform_interface`) for the platform object of its
app and database through `delegateFor`, and every reference, query, batch and transaction it hands out wraps a
platform object made by that instance. By default the instance is the method channel implementation, which talks
to the native SDK; `cloud_firestore_web` replaces it on the web from its `registerWith`, which Flutter calls before
`main()` because the web package names a `dartPluginClass` in its pubspec.

`cloud_firestore_dart_platform` plugs in at the same place:

- On Linux, Windows and macOS its pubspec declares `implements: cloud_firestore` with
  `dartPluginClass: CloudFirestoreDart`, so Flutter calls `CloudFirestoreDart.registerWith()` before `main()`. On Linux
  there is no other implementation, and it also installs a small Dart implementation of `firebase_core`, which has none
  there either. On Windows and macOS it replaces FlutterFire's native plugin, when it is a direct dependency of the app.
- On Android, iOS and the web the app calls `CloudFirestoreDart.use()` at the start of `main()`. It runs after the
  plugin registrant, so it replaces whatever was registered.

The sequence below follows one write from the app to the backend: the app talks only to `cloud_firestore`, and
the platform object turns the call into a `cloud_firestore_dart` call.

```mermaid
sequenceDiagram
    participant App as App code
    participant Official as cloud_firestore
    participant Platform as DartFirebaseFirestore
    participant Client as cloud_firestore_dart
    participant Backend as Firestore backend
    App->>Official: FirebaseFirestore.instance.doc('cities/SF').set(data)
    Official->>Platform: delegateFor(app), then doc(path)
    Official->>Platform: DocumentReferencePlatform.set(data)
    Platform->>Platform: convert values, start the client on first use
    Platform->>Client: DocumentReference.set(data)
    Client->>Backend: Commit over gRPC
    Backend-->>Client: write result or error
    Client-->>Platform: Future completes, or FirestoreException
    Platform-->>Official: Future completes, or FirebaseException
    Official-->>App: Future completes
```

## Setting it up

The shortest path, with the pubspec lines and the platform steps, is
[Setup: a Flutter app that keeps the FlutterFire API](setup_flutterfire_apps.md). In short:

```dart flutter
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  CloudFirestoreDart.use(); // only on Android, iOS and the web
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  runApp(const MyApp());
}
```

`use()` takes three optional arguments: `openDatabase` for a cache of your own (without it the cache is SQLite in
the application support directory, and memory on the web), `tokenProviderFor` for a token provider of your own (a
provider per FlutterFire app), and `useDartCore` to force or forbid the Dart `firebase_core`. Call it before the
first Firestore operation.

Requests carry the signed-in user without `tokenProviderFor`, once the auth implementation is registered at the
start of `main()`: `FirebaseAuthDart.use()` of `firebase_auth_dart_platform`, or
`FlutterFireBridge.useAuthForAdapters()` of `cloud_firestore_dart_flutterfire` for the official `firebase_auth`.
With neither, requests carry no user. The adapter's README has the rules (the opt-out, and the first write of a
start).

## What to read next

The package README lists what is implemented and tested, what is not implemented (Pipelines), how it differs from
the official plugin (memory cache by default, settings fixed after the first operation, transaction timeouts that
do not cancel), and how to enforce the selection in a project.
