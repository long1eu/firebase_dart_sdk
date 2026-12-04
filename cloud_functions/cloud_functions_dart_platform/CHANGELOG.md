## 0.1.0-dev.1

- First version, not on pub.dev (it waits for `cloud_functions_dart`): an implementation of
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
