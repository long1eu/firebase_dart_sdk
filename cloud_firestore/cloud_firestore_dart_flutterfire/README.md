# cloud_firestore_dart_flutterfire

Unofficial bridge from the FlutterFire plugins to
[`cloud_firestore_dart`](https://pub.dev/packages/cloud_firestore_dart), the pure-Dart Firestore client. You
need it in a Flutter app that initializes Firebase with `firebase_core`, signs its users in with
`firebase_auth`, and uses `cloud_firestore_dart` (not the official `cloud_firestore` plugin) for Firestore:
for example to run the same Dart client and code as its backend, or to keep the native Firestore SDKs out of
the build. It reuses the FlutterFire app options and the signed-in user, so you do not copy the options by
hand and the user does not sign in twice. It does not open a new platform: `firebase_auth` supports the same
platforms as the official `cloud_firestore`. To keep the official `cloud_firestore` API instead, see
[`cloud_firestore_dart_platform`](https://pub.dev/packages/cloud_firestore_dart_platform). It is not
affiliated with or supported by Google or Firebase.

> **Status:** Covered by unit tests with fake plugins only. It has not been run in a
> Flutter app with the real plugins, on any platform, or against a real Firebase project.

## Install

```shell
flutter pub add cloud_firestore_dart cloud_firestore_dart_flutterfire firebase_core firebase_auth
```

Dart 3.8 and Flutter 3.32 or later, `firebase_core` 5.1 or later (`^5.1.0`) and `firebase_auth`
7.0.1 or later (`^7.0.1`).

## The common case

```dart
await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
final FirebaseFirestore firestore = await FlutterFireBridge.firestore();
await FirebaseAuth.instance.signInAnonymously(); // or any sign-in of firebase_auth
```

`FlutterFireBridge.firestore()` creates a `firebase_app_dart` app with the name and the options
of `Firebase.app()`, makes a `FlutterFireAuthTokenProvider` for `FirebaseAuth.instance` its token
provider, and returns `FirebaseFirestore.instanceFor` that app. Pass `app:`, `auth:`, `databaseId:`,
`settings:`, `openDatabase:` (a SQLite cache, see the Flutter guide) and `appCheckProvider:` for
anything other than the defaults. Later calls return the same instance.

One `auth` per app: a later call for the same app must name the same `auth:` as the first (or
none, when the first named none). A call that finds the provider of another FlutterFire app in
the `firebase_app_dart` app throws a `StateError`. Two apps whose names differ only in surrounding
spaces map to one `firebase_app_dart` app: every call of the bridge for the second of them throws.

Firestore follows the plugin's user: a sign-in, a sign-out or a switch of users restarts its
streams with the new identity, and the pending writes of each user stay with that user, as with
`FirebaseAuth` of `firebase_auth_providers_dart`.

The plugin completes `signInWith...()` a moment before it reports the new user. When the next
write must belong to the new user, wait for the bridge first:

```dart
await FirebaseAuth.instance.signInAnonymously();
await FlutterFireBridge.waitForCurrentUser();
await firestore.doc('users/${FirebaseAuth.instance.currentUser!.uid}').set(data);
```

Do the same at the start of your own listener of the plugin's `authStateChanges()`,
`idTokenChanges()` or `userChanges()` when it writes for the user of the event: the bridge follows
`idTokenChanges()` only, and the event can reach your listener before it reaches the bridge (the
plugin's auth-state event before its ID-token event, or a listener registered before the bridge).
Waiting for `authStateChanges()` alone does not make the write the new user's.

## Wiring by hand

```dart
import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
import 'package:cloud_firestore_dart_flutterfire/cloud_firestore_dart_flutterfire.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart' as flutterfire;

final flutterfire.FirebaseApp source = flutterfire.Firebase.app();
final FlutterFireAuthTokenProvider auth =
    FlutterFireAuthTokenProvider(FirebaseAuth.instanceFor(app: source));
// The firebase_app_dart app, with the same name and options, and the provider.
final FirebaseApp app =
    dartAppFor(source.name, source.options, authProvider: auth);
final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(app: app);
```

- `firebaseOptionsFromFlutterFire(options)` maps the options alone. The two packages use the same
  field names and every field is copied, except `recaptchaSiteKey`, which `firebase_app_dart` does
  not have.
- `dartAppFor(name, options, ...)` creates the app on the first call and returns it afterwards;
  it throws a `StateError` when an app with that name exists with other options.
- `FlutterFireAuthTokenProvider(auth)` has the identity of the app of `auth`, or it is not made.
  It throws a `FirebaseException` with the code `no-app` when that app no longer exists, and
  one with the code `unsupported-core` (plugin `cloud_firestore_dart_flutterfire`) when
  `firebase_core` gives no identity of the app: a fake of `FirebasePlatform` whose `app()` returns
  a new object at each call (return the same object for as long as the app lives), or an
  identifying app with another name or other options than `Firebase.app` returns. A fake
  `FirebaseAuth` whose `app` throws is refused with that error. `FlutterFireBridge.firestore` and
  the default user of `useAuthForAdapters` throw the same. Once its app is deleted, the provider
  is closed and serves nobody, also when an app of the same name is made again.
- `FlutterFireAuthTokenProvider.fromSource(currentUser: ..., idTokenChanges: ...)` takes any
  user source; the tests drive it with fakes.

`firebase_core` and `firebase_app_dart` both export `Firebase`, `FirebaseApp`, `FirebaseOptions`
and `FirebaseException`; import one of them with a prefix, as above.

## With the official `cloud_firestore` API

If the app should keep the official `cloud_firestore` API (`FirebaseFirestore.instance...` of
FlutterFire) and only run it on `cloud_firestore_dart`, use `cloud_firestore_dart_platform` from
the same repository, and register the official `firebase_auth` as the source of its signed-in user:

```dart
// At the start of main(), before the first use of Firebase.
FlutterFireBridge.useAuthForAdapters();
CloudFirestoreDart.use();
```

`useAuthForAdapters()` does the same for `firebase_storage_dart_platform` and
`firebase_database_dart_platform`: a package that was given no `tokenProviderFor` sends its requests as the user
of `FirebaseAuth.instanceFor(app: app)`, through a `FlutterFireAuthTokenProvider`.

- Call it before the first use of a product. The last registration before that use is the one asked (this one,
  or `FirebaseAuthDart.use()` of `firebase_auth_dart_platform`); a registration after it throws a `StateError`.
- A request issued before the plugin reported its first user waits for that report (on the web a stored session
  is restored only then), at most `userChangeTimeout`. A Firestore write issued before it is queued for no user:
  await `FirebaseAuth.instance.authStateChanges().first` before the first write of a start.
- `shareUserWithAdapters` is the opt-out, per FlutterFire app:
  `FlutterFireBridge.useAuthForAdapters(shareUserWithAdapters: (app) => app.name != 'public')`. The opt-outs of
  all registrations add up (an app that `FirebaseAuthDart.use(shareUserWithAdapters: ...)` opted out stays
  without the default user). A `tokenProviderFor` given to any product package of the app still applies to all
  of them.
- It needs a registered implementation of `firebase_auth` on the platform, and creates the `FirebaseAuth` of an
  app when a product first works for it.

Both packages map the FlutterFire options the same way, so they share the `firebase_app_dart` app
of a FlutterFire app when an app uses both.

## App Check

This package does not depend on `firebase_app_check`, so that apps without App Check do not get
the plugin and its native SDKs. If you use it, pass its two members:

```dart
final FirebaseAppCheck appCheck = FirebaseAppCheck.instance;
final FirebaseFirestore firestore = await FlutterFireBridge.firestore(
  appCheckProvider: FlutterFireAppCheckProvider(
    getToken: appCheck.getToken,
    onTokenChange: appCheck.onTokenChange,
  ),
);
```

A failed App Check request does not fail the Firestore request: it goes out with the placeholder
token of the App Check SDKs in the header and a warning is logged.

Firestore uses session tokens only. For a package that asks the provider for limited-use tokens,
use `FlutterFireLimitedUseAppCheckProvider`, which takes `getLimitedUseToken:
appCheck.getLimitedUseToken` as a third argument. `FlutterFireAppCheckProvider` gives no
limited-use token, and never the session token in its place.

## What is not covered

- Only `firebase_core` and `firebase_auth` (and App Check through callbacks). Storage,
  Functions, Messaging and the other FlutterFire plugins are not bridged.
- The bridge does not sign anybody in: use `firebase_auth` for that.
- It does not follow a FlutterFire app that is deleted; terminate the Firestore instance and
  delete the `firebase_app_dart` app yourself.
- The `onTokenChanged` events of the provider carry a marker instead of the ID token for a
  signed-in user (`firebase_auth` reports the change without the token); call `getAccessToken`
  for the token. Firestore only reads the user id.
- It implements `AuthTokenProvider` and `AppCheckTokenProvider` of `firebase_app_dart`; this
  package declares the range of that package it was built against.

## Platforms

The bridge is plain Dart on top of the plugins, so it runs where both `firebase_auth` and
`cloud_firestore_dart` run: Android, iOS, macOS and the web (where `cloud_firestore_dart` is
supported in Chrome), and Windows where `firebase_auth` supports it. On Linux there is no
`firebase_auth` plugin. None of these was tried with the bridge; see the
[Flutter guide](https://github.com/long1eu/firebase_dart_sdk/blob/main/docs/guides/flutter.md)
for what was tried with `cloud_firestore_dart` itself, and the
[FlutterFire bridge guide](https://github.com/long1eu/firebase_dart_sdk/blob/main/docs/guides/flutterfire_bridge.md)
for how user changes propagate.

## License

Apache-2.0; see `LICENSE` and `NOTICE`.
