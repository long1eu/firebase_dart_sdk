## Unreleased

- **`RecaptchaEnterpriseAppCheckProvider(siteKey:)`, for web pages.** It gets a reCAPTCHA Enterprise token from
  Google's script in the page (through `secure_flow`'s in-page presenter, action `fire_app_check`) and exchanges it
  with `exchangeRecaptchaEnterpriseToken`. The script is loaded at the first token request, not at construction. Off
  the web and in a web worker the constructor throws an `UnsupportedError`; a malformed site key is an
  `ArgumentError` without the value. It is tested against a fake `grecaptcha` only: the checks with a real key are
  still to be done. The README lists the content security policy a page needs, and the pages that are not
  supported (Trusted Types, a nonce-only policy without `'strict-dynamic'`).
- **Breaking: `AppCheckProvider` has a third subtype.** An exhaustive `switch` over a provider needs a case for
  `RecaptchaEnterpriseAppCheckProvider`.
- **New code `recaptcha-error`** (`AppCheckErrorCode.recaptchaError`): the reCAPTCHA step gave no token. The message
  names the step; there is no `cause`, and nothing is sent to the server. One request has 7 seconds for the script,
  the reCAPTCHA token and the exchange together; the exchange gets the time that is left, and is not sent with less
  than one second left. These failures count on the gate like an unreachable server (up to 5 minutes).
- The reCAPTCHA token is treated as the debug token is: it is sent in the request body only, an echo of it in a
  server message becomes `<redacted>`, and a 200 whose token contains it is refused.
- The `ArgumentError` for a missing option now says "this App Check provider needs it" (was "the App Check debug
  provider needs it").
- There is no implicit debug mode: no page variable replaces the reCAPTCHA provider by a debug token.
- New dependency: `secure_flow`.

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
