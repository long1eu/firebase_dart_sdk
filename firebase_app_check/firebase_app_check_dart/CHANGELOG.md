## Unreleased

- The app's `FirebaseOptions.apiKeyHeaders` (an API key limited to an Android or Apple app) are sent with the API key
  with the debug token exchange. Nothing is sent by a browser build.
- The constraint on `firebase_app_dart` is `^0.2.4` instead of `^0.2.3`, the version this package is developed and
  tested with.
- Added `AppCheckErrorCode` and `FirebaseAppCheckException.errorCode`, the typed form of `code`.
- Added `FirebaseAppCheck.test` for the clock, elapsed, random and server origin hooks.
- `AppCheckToken` has `==` and `hashCode`, and `expireTime` is always in UTC.
- `errorCode` is a new member of `FirebaseAppCheckException`; a class that implements it must add it.
- Added `FirebaseAppCheck.isClosed`, `AppCheckTokenRequest`, `AppCheckTokenCallback` and `DebugAppCheckProvider.fromProcessEnvironment`.
- `DebugAppCheckProvider.fromProcessEnvironment(name:)` never prints a debug token passed as `name` by mistake. A
  `name` that is a version 4 UUID throws an `ArgumentError` that says so without the value, and the
  `FormatException` prints `name` only when it is made of ASCII letters, digits and `_`.
- A custom callback that answers a limited-use request with the session token (it ignored `request.limitedUse`)
  gets a `provider-error`: a backend that consumes the token would otherwise use up the one every later request
  sends. A fixed-string callback therefore fails `getLimitedUseToken()` once that string is the session token.
  The other direction is refused too: a session request answered with a limited-use token this instance handed
  out (one of the last 16, not expired) is a `provider-error` and is not cached, since the backend that got it
  may have consumed it. So a fixed-string callback fails `getToken()` after a `getLimitedUseToken()` that came
  first.

### Breaking (unreleased API)

None of these was ever published to pub.dev, so there is no deprecation path.

- Removed the deprecated `serverOrigin`, `clock`, `elapsed` and `random` parameters of the `FirebaseAppCheck`
  constructor and the deprecated `firebaseAppCheckExceptionCodes`. Migration: use `FirebaseAppCheck.test` for the
  hooks and `AppCheckErrorCode.values` for the codes.
- `CustomAppCheckProvider`'s callback takes one `AppCheckTokenRequest` instead of the named arguments `limitedUse` and
  `forceRefresh`. Migration: `getToken: (request) async { ... request.limitedUse ... request.forceRefresh ... }`. The
  constructor is now `const`.
- `AppCheckProvider` is `sealed` (it was `abstract final`), so a `switch` over it is exhaustive. Adding a subtype is
  a breaking change and ships only in a major release.
- `isTokenAutoRefreshEnabled` and `setTokenAutoRefreshEnabled(bool)` are replaced by the property `autoRefresh`
  (getter and setter). Migration: `appCheck.autoRefresh = false`. The FlutterFire names belong to a FlutterFire shim.
- A missing or empty `apiKey`, `projectId` or `appId` with a `DebugAppCheckProvider` is an `ArgumentError` when
  `FirebaseAppCheck` is constructed (it was a `StateError` at the first token request). Migration: catch it at startup,
  or fix the app's options.
- A call to `getToken`, `getLimitedUseToken` or the `autoRefresh` setter after `close()` throws a `StateError` (it was
  a `FirebaseAppCheckException` with code `app-check-closed`, and the setter did nothing). Migration: test
  `isClosed` first. A call that is waiting when `close()` runs still gets `app-check-closed`.
- `package:firebase_app_check_dart/io.dart` and `debugProviderFromEnvironment` are removed in favour of
  `DebugAppCheckProvider.fromProcessEnvironment({name})`, which is in the main library. It reads the process
  environment at run time, not a `-D`/`--dart-define` value. It throws a `FormatException` (it was a `StateError`)
  when the variable is unset, empty or not a version 4 UUID, and an `UnsupportedError` on the web.
  Migration: drop the `io.dart` import and catch `FormatException`.
- `AppCheckSeam` stays internal to the package: it is not exported and is marked `@internal`.

## 0.1.0

- `FirebaseAppCheck` with `getToken`, `getLimitedUseToken`, `onTokenChanged`, automatic refresh, rate control,
  optional persistence of the session token across restarts, and installation on the app's token seam.
- Two providers that are pure Dart on every platform: `DebugAppCheckProvider` (exchanges a debug token) and
  `CustomAppCheckProvider` (a token from the app's own function).
- Runs on the VM (macOS, Windows, Linux) and on the web (dart2js, dart2wasm).
- No log line, exception or `toString` carries a debug token, an App Check token or the API key.
