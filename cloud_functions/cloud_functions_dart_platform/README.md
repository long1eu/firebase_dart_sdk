# cloud_functions_dart_platform

An unofficial implementation of the platform interface of the official
[`cloud_functions`](https://pub.dev/packages/cloud_functions) Flutter plugin, on top of
[`cloud_functions_dart`](../cloud_functions_dart), a pure-Dart client of Firebase callable Cloud Functions. Your app
keeps the official API (`FirebaseFunctions.instance.httpsCallable('echo').call(...)`, `stream()`,
`useFunctionsEmulator`, ...), and the Dart client makes the calls underneath, without the native Firebase SDKs.

You need it for a Flutter app on Linux or Windows desktop, where `cloud_functions` has no implementation of its own:
add it to `pubspec.yaml` and it registers itself. On macOS a direct dependency on it also registers itself, in place
of FlutterFire's native plugin. On Android and iOS it is an opt-in through `FirebaseFunctionsDart.use()`; the web is
not supported. It
is not affiliated with or endorsed by Google or Firebase.

> **Status:** Not on pub.dev: it waits for `cloud_functions_dart`, which is not published yet. Use it from a git
> dependency or a path. Unit-tested with `flutter test` through the classes of `cloud_functions` 7.1.0
> (`cloud_functions_platform_interface` 6.2.0) against a fake server, and against the Functions emulator with the
> fixture functions of this repository. It has not yet run in a desktop build or against a production project.

## How to enable it

Add it next to the official package. Until it is on pub.dev, as a git dependency:

```yaml
dependencies:
  firebase_core: ^5.1.0
  cloud_functions: ^7.1.0
  cloud_functions_dart_platform:   # registers itself on Linux, Windows and macOS
    git:
      url: https://github.com/long1eu/firebase_dart_sdk
      path: cloud_functions/cloud_functions_dart_platform
```

`cloud_functions_dart` is not on pub.dev either, so it comes from the same repository:

```yaml
dependency_overrides:
  cloud_functions_dart:
    git:
      url: https://github.com/long1eu/firebase_dart_sdk
      path: cloud_functions/cloud_functions_dart
```

**On Linux and Windows** nothing else is needed: Flutter calls `FirebaseFunctionsDart.registerWith()` before
`main()`. On Linux pass the options to `Firebase.initializeApp` (there is no native configuration file to read them
from):

```dart
await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
final HttpsCallableResult<Map<String, dynamic>> result = await FirebaseFunctions.instance
    .httpsCallable('addMessage')
    .call<Map<String, dynamic>>(<String, Object?>{'text': 'Hello'});
```

**On macOS** nothing else is needed either, as long as the app lists this package as a direct dependency (as above):
the Flutter tool then prefers it over the native implementation inside `cloud_functions` (which should then leave the
build) and calls `FirebaseFunctionsDart.registerWith()` before `main()`. `firebase_core` stays native. (Proven on
Windows 11 with the Realtime Database package of this repository, which declares its platforms the same way; not run
on macOS yet.) Call `use()` there too when you want to pass arguments; it replaces the configuration of the automatic
registration.

**On Android and iOS**, call `FirebaseFunctionsDart.use()` at the start of `main()`, before the first use of
`Firebase` or `FirebaseFunctions`. There `firebase_core` keeps its native implementation, and the native Functions
SDK is still built into the app, unused.

### The signed-in user

Calls carry the ID token of the signed-in user of the app, with nothing to pass: the auth implementation is
registered once as the source of the user, and the platform packages of this repository ask it when they first work
for an app.

- With `firebase_auth_dart_platform`, `FirebaseAuthDart.use()` registers it, and so does its registration before
  `main()` on Linux, Windows and macOS.
- With the official `firebase_auth` (its native implementation), call `FlutterFireBridge.useAuthForAdapters()` of
  `cloud_firestore_dart_flutterfire`:

```dart
// At the start of main(), before the first use of Firebase.
FlutterFireBridge.useAuthForAdapters();
FirebaseFunctionsDart.use();
```

Register before the first use of a product: the last registration before it is the one asked, and a registration
after it throws a `StateError`. With nothing registered there is no user (`request.auth` is null in the function, and
one log line says so), which is enough for the emulator and for functions that allow signed-out calls.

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
`StateError` when another package already runs the app as the default user.

### App Check

With the official [`firebase_app_check`](https://pub.dev/packages/firebase_app_check), calls carry its token in the
`X-Firebase-AppCheck` header once you pass `appCheckProviderFor`. The provider is the `FlutterFireAppCheckProvider` of
[`cloud_firestore_dart_flutterfire`](https://pub.dev/packages/cloud_firestore_dart_flutterfire), the same one the
other platform packages take; neither package depends on `firebase_app_check`.

```dart
FirebaseFunctionsDart.use(
  appCheckProviderFor: (FirebaseApp app) {
    final FirebaseAppCheck appCheck = FirebaseAppCheck.instanceFor(app: app);
    return FlutterFireAppCheckProvider(
      getToken: appCheck.getToken,
      onTokenChange: appCheck.onTokenChange,
    );
  },
);
```

Without `appCheckProviderFor`, or when it returns null, calls have no App Check header. A token that cannot be had
fails no call: the backend decides, as with the App Check SDKs. `HttpsCallableOptions(limitedUseAppCheckToken: true)`
asks the provider for a limited-use token. For that, pass a `FlutterFireLimitedUseAppCheckProvider` (same package),
which also takes `getLimitedUseToken`:

```dart
FirebaseFunctionsDart.use(
  appCheckProviderFor: (FirebaseApp app) {
    final FirebaseAppCheck appCheck = FirebaseAppCheck.instanceFor(app: app);
    return FlutterFireLimitedUseAppCheckProvider(
      getToken: appCheck.getToken,
      onTokenChange: appCheck.onTokenChange,
      getLimitedUseToken: appCheck.getLimitedUseToken,
    );
  },
);
```

With a provider that has no limited-use tokens (`FlutterFireAppCheckProvider`), such a call goes without the App Check
header; the session token is never sent in its place. A limited-use token that cannot be had is the placeholder
token, never the session token.

### Options of `use`

| Argument | Default | What it does |
| --- | --- | --- |
| `tokenProviderFor` | the signed-in user of the registered auth implementation; no user when none is registered | Returns the token provider of a FlutterFire app in its place; called once per app, and must not return null. |
| `appCheckProviderFor` | none: no App Check header | Returns the App Check token provider of a FlutterFire app (above); called once per app. |
| `httpClient` | one for all instances | The `http.Client` of the requests (tests, proxies). |
| `useDartCore` | Linux only, when `firebase_core` has no other implementation | Installs a small pure-Dart `firebase_core`. Pass `true` to force it (tests), `false` to never do it. |

`use()` throws a `StateError` once an instance has made a call, because the configuration is read then.

### `firebase_core` on Linux

`firebase_core` has no Linux implementation either. This package installs a small one (apps in memory,
`initializeApp` needs `options`) only while `firebase_core` still has its default implementation. The other platform
packages of this repository do the same with their own, so they can be in one app: whichever registers first provides
`firebase_core`, and the others keep it. Under `flutter test`, the registration leaves `firebase_core` alone, so that
`setupFirebaseCoreMocks` keeps working; call `use()` to choose otherwise.

## What is implemented

| Official API | Underneath | Notes |
| --- | --- | --- |
| `FirebaseFunctions.instanceFor(app:, region:)` | one platform instance per app and region, with one `cloud_functions_dart` client per emulator origin | a `region` that is a URL (`https://...`) is a custom domain, as on Android and the web |
| `httpsCallable(name, options:)` | `httpsCallable(name, options:)` | the options are read at each call |
| `httpsCallableFromUrl`, `httpsCallableFromUri` | `httpsCallableFromUrl` | `https`, or `http` to a loopback host or the emulator |
| `HttpsCallable.call<T>([data])` | `call(data)` | `HttpsCallableOptions.timeout` (60 s by default) covers the token fetch and the answer |
| `HttpsCallable.stream<T, R>([data])` | `stream(data)` | `Chunk` per message, `Result` last; `timeout` limits each silence; cancelling the subscription stops the events but **not** the request (see below) |
| `HttpsCallableOptions.limitedUseAppCheckToken` | `limitedUseAppCheckTokens` | see "App Check" |
| `HttpsCallableOptions.webAbortSignal` | the stream's subscription | streams on every platform: `Abort` ends the stream with `cancelled` before anything is sent, `TimeLimit` ends it with `cancelled` when the time is up; `Any` combines them |
| `useFunctionsEmulator(host, port)` | `FirebaseFunctions.emulator` | the calls go to `http://host:port/<project>/<region>/<name>` with the app's tokens; a custom domain gives way to it |

Without `useFunctionsEmulator`, `FIREBASE_FUNCTIONS_EMULATOR_HOST=host:port` in the environment sends the calls to the
emulator, as for the other products of this repository.

## Errors

Every failure of a call is FlutterFire's `FirebaseFunctionsException` (plugin `firebase_functions`):

- an `HttpsError` of the function keeps its code (one of the 16 canonical codes), message and `details`, as the
  native plugins pass them on;
- a timeout is `deadline-exceeded`, a cancel `cancelled`, a network failure `unavailable` (as on Android; `internal`
  on the web, `unknown` on iOS);
- an invalid name, region, custom domain, URL, timeout or value (a `NaN`) is `invalid-argument`, and
  the call sends nothing;
- a Firebase app deleted and created again under its name with other options is `internal`.

A call on a deleted app throws `firebase_core`'s `no-app` `FirebaseException`, as the other products do. A call or a
stream in flight when its app is deleted ends with `cancelled`.

## Ending a stream early

Cancelling the subscription of `HttpsCallable.stream` stops the events, but the request goes on until the function
ends it: `cloud_functions` 7.1.0 listens to the platform stream through `asBroadcastStream()` without `onCancel`, so
the cancel never reaches this package (nor the native plugins). To end the request itself, pass
`HttpsCallableOptions(webAbortSignal: ...)`: `TimeLimit(duration)` ends it with `cancelled` when the time is up, and
`Abort()` before it starts. Deleting the app ends it too.

## How it differs from the official plugin

- **App Check** is opt-in: pass `appCheckProviderFor` (see "App Check" above). The official plugin picks up
  `firebase_app_check` by itself.
- **Tokens over clear text**: an `http` URL (`httpsCallableFromUrl`) is refused unless its host is a loopback host or
  the emulator. The emulator that the app configures with `useFunctionsEmulator` gets the ID token and the App Check
  token over plain `http` whatever its host, a LAN address included (with one warning in the log), as on Android
  and the web; iOS fails such a call with `unauthenticated`. `allowInsecureTokenAttachment` is not read.
- **No FCM token** is sent: there is no Messaging package in this repository.
- **The stream's `timeout`** is a limit on each silence, not on the whole stream; a long stream is fine as long as the
  function sends something (it pings every 30 s by default). Use `webAbortSignal: TimeLimit(...)` for a limit on the
  whole stream.

## Platforms

| Platform | Selected by | Notes |
| --- | --- | --- |
| Linux | automatic (`dartPluginClass`) | `firebase_core` is installed too, unless another package did it first |
| Windows | automatic (`dartPluginClass`) | `cloud_functions` has no Windows implementation; `firebase_core` stays native |
| macOS | automatic when a direct dependency (`dartPluginClass`) | replaces the native plugin, which should leave the build (not yet run on macOS); `firebase_core` stays native |
| Android, iOS | `FirebaseFunctionsDart.use()` | `firebase_core` stays native |
| Web | not supported | use the official plugin |
