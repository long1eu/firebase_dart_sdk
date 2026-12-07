## 0.2.0

- Renamed `FirebaseAppCheck.onTokenChanged` to `onTokenChange` (matching FlutterFire).
- Requires firebase_app_dart ^0.3.0.

## 0.1.1

- Docs: Firestore reads the app's App Check provider at each request (from `cloud_firestore_dart`'s next release),
  so it no longer has to be created after `FirebaseAppCheck`; Auth and the Realtime Database still do. No code
  change.

## 0.1.0

First release.

- `FirebaseAppCheck` with `getToken`, `getLimitedUseToken`, `onTokenChanged`, automatic refresh, rate control,
  optional persistence of the session token across restarts, and installation on the app's token seam.
- Two providers that are pure Dart on every platform: `DebugAppCheckProvider` (exchanges a debug token) and
  `CustomAppCheckProvider` (a token from the app's own function).
- Runs on the VM (macOS, Windows, Linux) and on the web (dart2js, dart2wasm).
- No log line, exception or `toString` carries a debug token, an App Check token or the API key.
- The app's `FirebaseOptions.apiKeyHeaders` are sent with the API key, so a key limited to the app works.
