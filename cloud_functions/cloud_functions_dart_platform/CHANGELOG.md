## Unreleased

- Security: two FlutterFire apps whose names differ only in leading or trailing white space ("x" and " x") are
  refused with a `StateError` while both exist (#485). `firebase_app_dart` keeps a name without that white space, so
  the two shared one `firebase_app_dart` app, and the second to be used ran on the token providers of the first:
  its calls went as the user of the first app.

## 0.1.3

- Requires cloud_functions_dart ^0.1.3.
- `FirebaseFunctionsDart.use` takes `messagingTokenFor`, a `MessagingTokenFactory` that gives the FCM registration
  token of a call made for a FlutterFire app (for example from `firebase_messaging`); it is sent in the
  `Firebase-Instance-ID-Token` header, best effort.

## 0.1.2

- No change in the API. The README and the tests use the new names of `firebase_auth_providers_dart` 0.6.0.
- Requires firebase_app_dart ^0.3.0.

## 0.1.1

- `useDartCore: true` no longer replaces a `firebase_core` implementation that is already in place: like the
  default, it installs the pure-Dart core only over the method-channel one. Before, it replaced any core but this
  package's own, so with two adapters of this repository in one app (Firestore and Storage, say) the second
  `use(useDartCore: true)` dropped the first one's core and the apps made on it. Every FlutterFire adapter of this
  repository now follows the same rule: the first to install a core keeps it, and all of them see the same apps.

## 0.1.0

- First version: an implementation of
  `FirebaseFunctionsPlatform` and `HttpsCallablePlatform` (the platform interface of the official `cloud_functions`
  plugin) on top of `cloud_functions_dart`, so that an app keeps the official API: `instanceFor(app:, region:)` (a
  `region` that is a URL is a custom domain), `httpsCallable`, `httpsCallableFromUrl`, `httpsCallableFromUri`,
  `call`, `stream` (`Chunk` and `Result`), `useFunctionsEmulator`, and `HttpsCallableOptions` (`timeout`,
  `limitedUseAppCheckToken`, and `webAbortSignal` for streams on every platform).
- Errors are FlutterFire's `FirebaseFunctionsException` with the code, message and details of the function's
  `HttpsError`; an invalid name, region, URL, timeout or value is `invalid-argument`.
- Calls carry the signed-in user of the registered auth implementation by default (`FirebaseAuthDart.use()`,
  `FlutterFireBridge.useAuthForAdapters()`), with the per-app opt-out `shareUserWithAdapters`, or the provider of
  `tokenProviderFor`; App Check through `appCheckProviderFor` (limited-use tokens with
  `FlutterFireLimitedUseAppCheckProvider`, never the session token in their place).
- Cancelling the subscription of `HttpsCallable.stream` does not end the request: `cloud_functions` 7.1.0 does not
  pass the cancel on. `webAbortSignal` or the delete of the app ends it.
- The clients of a Firebase app end with it: a call or a stream in flight when the app is deleted ends with
  `cancelled`, and an app created again under the name gets a new client.
- Registers itself on Linux and Windows, and on macOS when the app lists it as a direct dependency;
  `FirebaseFunctionsDart.use()` selects it on any other platform. Under `flutter test` the registration leaves
  `firebase_core` alone.
