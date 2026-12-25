# cloud_firestore_dart_platform

An unofficial implementation of the platform interface of the official
[`cloud_firestore`](https://pub.dev/packages/cloud_firestore) Flutter plugin, on top of the pure-Dart client
[`cloud_firestore_dart`](https://pub.dev/packages/cloud_firestore_dart). Your app keeps the official API
(`FirebaseFirestore.instance.collection(...)`, `withConverter`, `snapshots()`, `runTransaction`, ...), and
`cloud_firestore_dart` does the work underneath, in Dart, without the native Firebase SDKs.

You need it for a Flutter app on Linux desktop, where `cloud_firestore` and `firebase_core` have no
implementation of their own: add it to `pubspec.yaml` and it registers itself. On Windows and macOS a direct
dependency on it also registers itself, in place of FlutterFire's native plugin. On Android, iOS and the web it is
an opt-in through `CloudFirestoreDart.use()`, for one Dart implementation everywhere. It is not affiliated with or endorsed by Google or Firebase.

> **Status: built against the 0.2 API of `cloud_firestore_dart`.** Tested with `flutter test` against the Firestore emulator through the
> classes of `cloud_firestore` 7.1.0. Tried on Debian 13 (trixie), x86_64, Flutter 3.44.9, on 2026-11-16: the Linux
> desktop app [`examples/flutterfire_on_linux`](https://github.com/long1eu/firebase_dart_sdk/tree/main/examples/flutterfire_on_linux)
> built in debug, registered this package automatically and passed its integration tests (live list, writes, batch,
> transaction, query, disk cache across a restart) against the emulator under Xvfb. A release build also ran on
> 2026-11-20 in an Ubuntu 24.04 arm64 container (a VM on a Mac). On Windows 11 see the table
> below. Not yet run on a device or against a production project.

## When to use it

- **Linux desktop.** Neither `cloud_firestore` nor `firebase_core` has a Linux implementation. With this package
  they work there: it registers itself on Linux, and also installs a small Dart implementation of `firebase_core`.
- **Windows and macOS desktop.** Listed as a direct dependency, it replaces the native `cloud_firestore` plugin,
  whose Firebase SDK stays in the build (the C++ SDK is linked on Windows), with no code. Proven on Windows;
  run on macOS on 2026-12-07 through `firebase_desktop_dart`. With `firebase_desktop_dart`, `useFirebaseDart()` installs the adapter at run time; no direct dependency needed.
- **One implementation everywhere.** On Android, iOS and the web you can choose to run Firestore through
  `cloud_firestore_dart` instead of the native SDK, for example to get the same behaviour on every platform.

## How to enable it

Add it next to the official packages:

```yaml
dependencies:
  cloud_firestore: ^7.1.0
  firebase_core: ^5.1.0
  cloud_firestore_dart_platform: ^0.2.0
```

**On Linux** nothing else is needed: Flutter calls `CloudFirestoreDart.registerWith()` before `main()`. Pass the
options to `Firebase.initializeApp` (there is no native configuration file to read them from):

```dart
await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
await FirebaseFirestore.instance.doc('cities/SF').set({'name': 'San Francisco'});
```

**On Windows and macOS** nothing else is needed either, as long as the app lists this package as a direct
dependency (as above): the Flutter tool then prefers it over the native implementation inside `cloud_firestore` (which
stays in the build) and calls `CloudFirestoreDart.registerWith()` before `main()`.
`firebase_core` stays native, so `flutterfire configure` options work as they are. (Proven on Windows 11 with the
Realtime Database package of this repository, which declares Windows the same way; run on macOS on 2026-12-07 through
`firebase_desktop_dart`.) With `firebase_desktop_dart`, `useFirebaseDart()` installs the adapter at run time; no direct dependency needed.

**On Android, iOS and the web**, call `CloudFirestoreDart.use()` at the start of `main()`, before the first use of
`Firebase` or `FirebaseFirestore`:

```dart
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  CloudFirestoreDart.use();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  runApp(const MyApp());
}
```

`use()` replaces `FirebaseFirestorePlatform.instance` and `FieldValueFactoryPlatform.instance`. It runs after the
plugin registrant, so it wins over the official implementation. On Android and iOS `firebase_core` keeps its
native implementation (it provides the `FirebaseApp` and its options), and the native Firestore SDK of
`cloud_firestore` is still built into the app, unused. Call `use()` on Windows and macOS too when you want to pass
arguments; it replaces the configuration of the automatic registration.

### Options of `use`

| Argument | Default | What it does |
| --- | --- | --- |
| `openDatabase` | SQLite in the application support directory; memory on the web | Opens the SQLite database of the offline cache (`FirebaseFirestore.instanceFor(openDatabase:)` of `cloud_firestore_dart`), for example `sqliteOpener(directory: ...)` of `cloud_firestore_dart_sqlite`. `Settings(persistenceEnabled: false)` keeps an instance in memory. |
| `tokenProviderFor` | the signed-in user of the registered auth implementation (below); no user when none is registered | Returns the token provider (`AuthTokenProvider` of `firebase_app_dart`) for the requests of a FlutterFire app in its place; must not return null. |
| `useDartCore` | Linux only | Installs `DartFirebaseCore` in place of the method-channel implementation of `firebase_core`; a core another package installed is kept, also with `true`. Pass `true` for any platform (tests), `false` to never do it. |

### An API key limited to the app

On Android, `use()` has `Firebase.initializeApp` first read the running app's package name and signing SHA-1 through
[`firebase_app_identity`](https://pub.dev/packages/firebase_app_identity) and pass them to
`FirebaseOptions.setAndroidApp` of `firebase_app_dart`, so the requests carry them and an API key limited to the
Android app accepts them; on iOS and macOS the `iosBundleId` of the options is sent. Nothing to call: only call
`use()` before `Firebase.initializeApp`, as above. When the read fails, one line is printed and the requests go without
the values ([guide](https://github.com/long1eu/firebase_dart_sdk/blob/main/docs/guides/api_keys.md)).

### The offline cache

The cache is **on disk by default**, as with the native SDKs: SQLite files of
[`cloud_firestore_dart_sqlite`](https://pub.dev/packages/cloud_firestore_dart_sqlite) in `firestore` under the
application support directory (`getApplicationSupportDirectory()` of `path_provider`), found at the first open. The
app writes no path code. To keep an instance in memory, set
`FirebaseFirestore.instance.settings = const Settings(persistenceEnabled: false)` before its first use; to choose the
directory, pass `use(openDatabase: sqliteOpener(directory: ...))`.

When the default cache cannot be opened (no application support directory, a read-only or full disk, a corrupt
file), that instance keeps its cache in SQLite in memory (`sqliteMemoryOpener()`) and prints one line, as the
Realtime Database adapter does. When SQLite itself cannot be loaded, the operations of the instance fail.

On the web the cache stays in memory unless the app asks for SQLite: it runs SQLite as WebAssembly, whose files
`dart run cloud_firestore_dart_sqlite:setup_web web` adds to the app, and is then passed as
`use(openDatabase: sqliteOpener())`. Under `flutter test` the default is memory too (`path_provider` has no
implementation there).

`use()` throws a `StateError` once a Firestore instance has started, because the configuration is read when an
instance starts. Calling it again before that replaces the configuration (for example after the automatic
registration on Linux, Windows and macOS).

### Signed-in users

Requests carry the signed-in user of the app, with nothing to pass: the auth implementation is registered once as
the source of the user, and the Firestore, Storage and Realtime Database platform packages of this repository ask
it when they first work for an app.

- With `firebase_auth_dart_platform`, `FirebaseAuthDart.use()` registers it, and so does its registration before
  `main()` on Linux, Windows and macOS.
- With the official `firebase_auth` (its native implementation), call `FlutterFireBridge.useAuthForAdapters()` of
  `cloud_firestore_dart_flutterfire`:

```dart
// At the start of main(), before the first use of Firebase.
FlutterFireBridge.useAuthForAdapters();
CloudFirestoreDart.use();
```

Register before the first use of a product: the last registration before it is the one asked, and a registration
after it throws a `StateError`. With nothing registered there is no user (one log line says so), which is enough
for the emulator and for open rules. The first requests of a start wait until the stored session is read. A **write** (`set`, `add`, `update`,
`delete`, a batch) issued before that is, however, queued for no user, and is not sent as the restored user: await
`FirebaseAuth.instance.authStateChanges().first` before the first write of a start.

To keep the user of an app away from these packages, pass `shareUserWithAdapters` to the registration. The unit is
the app, not the product:

```dart
FirebaseAuthDart.use(
  shareUserWithAdapters: (FirebaseApp app) => app.name != 'public',
);
```

`tokenProviderFor` replaces the default for this package: the provider it returns is used, and it must return one
(null throws a `StateError`). The platform packages of one app share a `firebase_app_dart` app and its token
provider, so pass the same `tokenProviderFor` to each of them, or to none: a package that was given one throws a
`StateError` when another package already runs the app as the default user. A `firebase_app_dart` app that the
application set up itself with its own token provider keeps it.

The official plugin reports a new user a moment after `signInWith...()` completes. With `useAuthForAdapters`, when
a write right after a sign-in must belong to the new user, `await FlutterFireBridge.waitForCurrentUser()` first: it
completes once Firestore works for the user `FirebaseAuth.currentUser` returns. Do the same at the start of a
listener of the plugin's `authStateChanges()`, `idTokenChanges()` or `userChanges()` that writes for the user of the
event. Waiting for `authStateChanges()` alone is not enough: the bridge follows `idTokenChanges()`, and the plugin's
auth-state event can reach the app before its ID-token event reaches the bridge, so the write would still be queued
for the previous user (or for nobody). `waitForCurrentUser()` throws a `StateError` until a Firestore or Storage
request of the app has made the provider, and when the Realtime Database package was the first product used on the
app.

`firebase_auth_dart_platform` has no such gap: a sign-in completes after Firestore has queued the switch, and a
write issued in a listener of `authStateChanges()`, `idTokenChanges()` or `userChanges()` belongs to the user of the
event.

The package does not depend on `firebase_auth`. A provider written by hand, for example the pure-Dart
`FirebaseAuth` of [`firebase_auth_providers_dart`](https://pub.dev/packages/firebase_auth_providers_dart)
without the `firebase_auth` API, goes in through `tokenProviderFor`:

```dart
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';

final FirebaseAuth auth = FirebaseAuth(
  apiKey: DefaultFirebaseOptions.currentPlatform.apiKey,
  appId: DefaultFirebaseOptions.currentPlatform.appId,
);
CloudFirestoreDart.use(tokenProviderFor: (FirebaseApp app) => auth);
// later
await auth.signInWithEmailAndPassword(email: email, password: password);
```

## How to enforce it in a project

Selection happens at run time, so the reliable way to enforce this implementation is the explicit call:

1. Call `CloudFirestoreDart.use()` first thing in `main()` (and in the setup of integration tests).
2. Check it where it matters, for example `assert(CloudFirestoreDart.isRegistered);` after `Firebase.initializeApp`.

How the plugin tooling resolves implementations, and what `dependency_overrides` can and cannot do:

- Flutter picks one implementation of `cloud_firestore` per platform. On Linux this package is the only one, so it
  is used even as a transitive dependency. On Windows and macOS `cloud_firestore` has its own native
  implementation, and a **direct** dependency on this package wins over it (the Flutter tool prefers a direct
  dependency that `implements` the plugin over the app-facing package's own implementation); as a transitive
  dependency it loses, and the app calls `use()`. With `firebase_desktop_dart`, `useFirebaseDart()` installs the adapter at run time; no direct dependency needed. Two direct dependencies that both implement it are a build
  error, and the fix is to remove one.
- `dependency_overrides` cannot remove a plugin or change which one registers. Use it only to force a version, for
  example when a newer `cloud_firestore` needs a `cloud_firestore_platform_interface` outside this package's range
  (`^8.1.0`). Such an override builds, but the interface may have changed under this package: run your tests.
- This package does not register itself on Android, iOS or the web. There, the explicit `use()` call is what
  selects it. On Windows and macOS adding it as a direct dependency is the opt-in.

## Support matrix

What `cloud_firestore` can ask of a platform implementation, and what this one does. "Tested" means covered by
`test/` through `cloud_firestore`'s own classes against the emulator (or without it, for the unit tests).

| Area | Status |
| --- | --- |
| Documents: `get` (with `Source`), `set` (with `merge` and `mergeFields`), `update` (dotted strings and `FieldPath`s with dots), `delete`, `add` | implemented, tested |
| Typed converters (`withConverter`) | implemented, tested |
| Queries: `==`, `!=`, `<`, `<=`, `>`, `>=`, `array-contains`, `array-contains-any`, `in`, `not-in`, `isNull`, `FieldPath.documentId`, `Filter.or` / `Filter.and` | implemented, tested |
| `orderBy` (with `descending`), `limit`, `limitToLast`, `startAt`, `startAfter`, `endAt`, `endBefore`, `startAtDocument`, `startAfterDocument`, `endAtDocument`, `endBeforeDocument`, `collectionGroup` | implemented, tested |
| Aggregations: `count()`, `aggregate(count(), sum(), average())` | implemented, tested |
| Listeners: document and query `snapshots(includeMetadataChanges:)`, `docChanges` with `oldIndex` / `newIndex`, `ListenSource.cache` | implemented, tested |
| Snapshot metadata (`hasPendingWrites`, `isFromCache`) | implemented, tested |
| `GetOptions.serverTimestampBehavior` (`none`, `estimate`, `previous`) | implemented, tested |
| Write batches | implemented, tested |
| Transactions: `get`, `set`, `update`, `delete`, an error in the handler | implemented, tested |
| Transaction `timeout` and `maxAttempts` | implemented, tested |
| Field values: `serverTimestamp`, `increment`, `arrayUnion`, `arrayRemove`, `delete`, `minimum`, `maximum` | implemented, tested |
| Values: null, bool, int (64 bit), double, String, `Timestamp`, `DateTime` (stored as a `Timestamp`), `GeoPoint`, `Blob`, `DocumentReference`, `VectorValue`, nested maps and lists | implemented, tested (round trip) |
| Errors: `FirebaseException` with `plugin: 'cloud_firestore'` and the official `code` strings (`not-found`, `failed-precondition`, ...) | implemented, tested for `not-found` and `failed-precondition`; all 17 codes unit-tested |
| `enableNetwork`, `disableNetwork`, `waitForPendingWrites`, `snapshotsInSync` | implemented, tested |
| `terminate`, `clearPersistence` (refused while running, allowed after `terminate`) | implemented, tested |
| `settings`, `useFirestoreEmulator` | implemented, tested (host, port, SSL); `cacheSizeBytes` passed on, untested |
| `loadBundle`, `namedQueryGet` | implemented, tested |
| `persistentCacheIndexManager()`, `setIndexConfigurationFromJSON` | implemented, untested (they need a disk cache) |
| Disk cache through `openDatabase` | implemented, untested in this package (tested in `cloud_firestore_dart`) |
| Several databases (`instanceFor(databaseId:)`), several apps | implemented, untested (the emulator has one database) |
| `FirebaseFirestore.setLoggingEnabled` | implemented (switches `cloud_firestore_dart` logging), untested |
| Signed-in user through `tokenProviderFor`, with a hand-written provider and with `FlutterFireAuthTokenProvider` (fed by a fake user, not the plugin) | implemented, tested that the provider is asked for a token; the emulator runs open rules, so the backend's view of the user is not checked |
| Signed-in user by default (the registered auth implementation) | implemented; tested without a server: the provider of the shared app is the auth client, and a write issued before the stored session is read stays a write of nobody (`test/default_user_test.dart`) |
| `firebase_core` on Linux (`DartFirebaseCore`): `initializeApp`, `app`, `apps`, `delete` | implemented, unit-tested |
| Pipelines (`FirebaseFirestore.pipeline()`) | **not implemented**: throws `UnimplementedError`. Use `package:cloud_firestore_dart/pipelines.dart` directly |
| `TransactionPlatform.commands` | **not implemented** (`UnimplementedError`); `cloud_firestore` does not read it |

## How it differs from the official plugin

- **Offline cache.** On disk by default, as in the native SDKs, except on the web, where it is in memory unless you
  pass `openDatabase` to `use()`.
- **Settings after start.** Changing `settings` (or calling `useFirestoreEmulator`) after the first operation throws
  a `failed-precondition` `FirebaseException` at once. After `terminate()` they may change again.
- **Emulator host.** Without TLS (`useFirestoreEmulator`, or `Settings(sslEnabled: false)`) the host must be an
  emulator host: `localhost`, an IP address, or a name of letters, digits, `-` and `.`. A production host of Google
  or Firebase, a name with `_`, an IPv6 zone id and a Cloud Workstations host (`*.cloudworkstations.dev`) throw an
  `ArgumentError` at the call. For a Cloud Workstations host pass `sslEnabled: true` to `useFirestoreEmulator`; on
  the web `cloud_firestore` does not pass that argument on, so set
  `settings = Settings(host: 'host:443', sslEnabled: true)` there.
- **Transaction timeout.** When `timeout` passes, the future fails with `deadline-exceeded` and no new attempt
  starts, but an attempt that is committing is not cancelled and may still take effect.
- **Error messages.** The `code` strings are the official ones; the `message` texts are those of
  `cloud_firestore_dart`. Two codes are this package's own: `no-options` (`Firebase.initializeApp` without options
  under `DartFirebaseCore`) and `load-bundle-error` (a bundle that fails with an error that is not a Firestore
  error).
- **BSON types** of Enterprise databases (`Int32Value`, `BsonObjectId`, ...) have no FlutterFire equivalent. They
  are returned as the `cloud_firestore_dart` classes and can be written the same way.
- **`firebase_core` on Linux** keeps its apps in memory and needs `options`. The other FlutterFire adapters of this
  repository (Auth, Storage, Database and the rest) install a core of their own by the same rule: the first to register
  provides `firebase_core` and the others keep it, so they all see the same apps. FlutterFire plugins without such an
  adapter still have no Linux implementation.
- **Windows**: `cloud_firestore` itself throws `UnimplementedError` for `snapshots(source: ListenSource.cache)` and
  `persistentCacheIndexManager()` on Windows, whichever implementation is selected, because it checks the platform
  before it calls the implementation.

## Platforms

| Platform | Selected by | Notes |
| --- | --- | --- |
| Linux | automatic (`dartPluginClass`) | `DartFirebaseCore` is installed too; tried in a debug build on Debian 13 x86_64 with Flutter 3.44.9 and in a release build on Ubuntu 24.04 arm64 (a container) with Flutter 3.50.1 (`examples/flutterfire_on_linux`) |
| Windows | automatic when a direct dependency (`dartPluginClass`) | Replaces the native plugin (C++ SDK), which stays in the build (linked); `firebase_core` stays native. Run with `use()` on Windows 11 x64 (Flutter 3.47.8, against the emulator): `examples/flutterfire_on_windows` passed its integration tests, sum and average aggregations included, and the disk cache across a restart; the automatic registration is not run yet |
| macOS | automatic when a direct dependency (`dartPluginClass`) | Replaces the native plugin, which stays in the build; `firebase_core` stays native; ran on 2026-12-07 through `firebase_desktop_dart` (Firestore and Auth only) |
| Android, iOS | `CloudFirestoreDart.use()` | `firebase_core` and the native Firestore SDK stay in the build; not run on these platforms yet |
| Web | `CloudFirestoreDart.use()` | `cloud_firestore_dart` on the web is supported in Chrome; not run through this package |

## Running the tests

From the repository root, with a private emulator:

```sh
./tool/start_private_emulator.sh 8090
cd cloud_firestore/cloud_firestore_dart_platform
FIRESTORE_EMULATOR_HOST=127.0.0.1:8090 flutter test
cd ../.. && ./tool/stop_private_emulator.sh 8090
```

Without `FIRESTORE_EMULATOR_HOST` only the unit tests run; the emulator tests are skipped.

## License

Apache License 2.0; see `LICENSE` and `NOTICE`.
