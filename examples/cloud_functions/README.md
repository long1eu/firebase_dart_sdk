# cloud_functions

Four small HTTP functions on the **experimental** Dart runtime of Cloud Functions for Firebase (`bin/server.dart`):

| Function | What it does | Settings in `.env` |
| --- | --- | --- |
| `applesignin` | Sign in with Apple's `form_post` relay (`../apple_relay`), at `/apple` | `APPLE_SERVICES_ID` |
| `errorreporting` | forwards error reports (`../error_reporting_relay`), at `/errors`; App Check and a signed-in user required | `PROJECT_NUMBER`, `ERROR_SERVICES` |
| `analytics` | forwards GA4 events (`../analytics_relay`), at `/collect`; App Check and a signed-in user required | `PROJECT_NUMBER`, `GA_MEASUREMENT_ID`, `ALLOWED_APP_IDS` |
| `googletoken` | adds the client secret to a Google token request (code with PKCE, or refresh) | `GOOGLE_CLIENT_ID` |

A function without its settings answers 503. Secrets stay in Secret Manager; `.env` names the version of each:
`FIREBASE_SECRET_REF_GA_API_SECRET=<secret>:<version>` and `FIREBASE_SECRET_REF_GOOGLE_CLIENT_SECRET=<secret>:<version>`.

Change the service account in `bin/server.dart` to one of your project, with `roles/errorreporting.writer`. Then:

```sh
firebase experiments:enable dartfunctions
firebase deploy --only functions:dart
```

**Limits.** The functions are public. The runtime waits for a request body that never comes, so one client can hold
connections until the timeout; `timeoutSeconds`, `concurrency` and `maxInstances` bound what that costs, not the
downtime. A code whose request ends in a 5xx may have been spent: start a new sign-in.
