## 0.1.1 (unreleased)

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
