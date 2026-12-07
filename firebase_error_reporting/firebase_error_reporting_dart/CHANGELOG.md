## 0.1.5

- No change in the API: the relay transport reads the `IdTokenResult` of `firebase_app_dart` 0.3.0 (was
  `GetTokenResult`).
- Requires firebase_app_dart ^0.3.0.

## 0.1.4

- Accepts `firebase_auth_providers_dart` 0.5.x (`^0.5.0`); 0.4.x is no longer allowed.

## 0.1.3

- README: the status line no longer names a version; the CHANGELOG lists what each version changed.

## 0.1.2

- README: the status line names the current version. No code change.

## 0.1.1

- The app's `FirebaseOptions.apiKeyHeaders` (an API key limited to an Android or Apple app) are sent with the API key
  by `directWithApiKey` when its key is the app's. The answer
  of a refused event is not shown then: it may name the app. Nothing is sent by a browser build.
- The constraint on `firebase_app_dart` is `^0.2.4` instead of `^0.2.3`.
- Docs: an app in users' hands reports with `directWithApiKey` and the API key of its Firebase options.

## 0.1.0

- First version: a pure-Dart reporter of Dart errors to Google Cloud Error Reporting, for the project of a Firebase
  app. It is not Crashlytics: Dart errors only, no native crashes, no crash-free users.
- `ErrorReporter`: `runGuarded`, `recordError`, `recordErrorText`, `watchIsolate`, `beforeSend`, collection on and off,
  a rate limit for similar errors, and a queue that a store keeps across restarts.
- Transports: `relay` (an app in users' hands, through a server of yours that checks App Check and the user),
  `structuredLog` (Cloud Run, Cloud Run functions, GKE, App Engine), `directWithCredentials` and `directWithApiKey`.
- URLs are sent without query, fragment and user info, the answer of a refused event is redacted, and a token goes to
  `https` or loopback only.
- A reporter closes itself when its `firebase_app_dart` app is deleted, and saves what was not sent.
