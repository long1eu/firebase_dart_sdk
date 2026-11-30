# cloud_functions

Four small HTTP functions on the **experimental** Dart runtime of Cloud Functions for Firebase (`bin/server.dart`):

| Function | What it does | Settings in `.env` |
| --- | --- | --- |
| `applesignin` | Sign in with Apple's `form_post` relay, at `/apple` | `APPLE_SERVICES_ID` |
| `errorreporting` | forwards error reports, at `/errors`; App Check and a signed-in user required | `PROJECT_NUMBER`, `ERROR_SERVICES` |
| `analytics` | forwards GA4 events, at `/collect`; App Check and a signed-in user required | `PROJECT_NUMBER`, `GA_MEASUREMENT_ID`, `ALLOWED_APP_IDS` |
| `googletoken` | adds the client secret to a Google token request (code with PKCE, or refresh) | `GOOGLE_CLIENT_ID` |

A function without its settings answers 503. Secrets stay in Secret Manager; `.env` names the version of each:
`FIREBASE_SECRET_REF_GA_API_SECRET=<secret>:<version>` and `FIREBASE_SECRET_REF_GOOGLE_CLIENT_SECRET=<secret>:<version>`.

## Deploy

You need Dart 3.11, the Firebase CLI 15.15.0 or later and the Blaze plan. Change the service account in
`bin/server.dart` to one of your project, with `roles/errorreporting.writer`. Then:

```sh
firebase experiments:enable dartfunctions
firebase deploy --only functions:dart
```

**Limits.** The functions are public. The runtime waits for a request body that never comes, so one client can hold
connections until the timeout; `timeoutSeconds`, `concurrency` and `maxInstances` bound what that costs, not the
downtime. A code whose request ends in a 5xx may have been spent: start a new sign-in.

## Run a relay as a plain server

Each relay is a `package:shelf` handler in `lib/`, and runs on any `https` host without Cloud Functions. TLS is the
host's.

```sh
APPLE_SERVICES_ID=com.example.app.web dart run bin/apple_relay.dart
PROJECT_ID=my-project PROJECT_NUMBER=123456789012 SERVICES=notes-desktop dart run bin/error_reporting_relay.dart
# with GA_API_SECRET exported (read -rs GA_API_SECRET && export GA_API_SECRET keeps it out of the shell history):
PROJECT_ID=my-project PROJECT_NUMBER=123456789012 GA_MEASUREMENT_ID=G-XXXXXXXXXX dart run bin/analytics_relay.dart
```

`dart compile exe` makes a native binary of each. The comment at the top of the analytics and error reporting
programs lists every variable; Apple's also reads `APPLE_RELAY_PATH` (`/apple`), `PORT` (8080) and
`APPLE_RELAY_VERIFY_TOKENS` (`false`, for debugging only, turns the token check off). On Cloud Run set
`TRUSTED_PROXY_HOPS=1` for the two guarded relays, `--timeout=30`, `--concurrency` and `--max-instances`, and give
each its own service account: the error reporting relay needs `roles/errorreporting.writer`, the analytics relay
only access to its secret, Apple's none.

For a local try, `HOST=127.0.0.1 REQUIRE_APP_CHECK=false` accepts requests without App Check on a loopback host.

## Sign in with Apple

`AppleWebFlow` of [`secure_flow`](../../secure_flow/secure_flow/README.md#sign-in-with-apple-through-a-relay) needs an
`https` endpoint: Apple never posts to `127.0.0.1`. The relay checks the ID token against Apple's keys and answers
with a page whose form posts the same fields to the app's listener on `127.0.0.1`. It stores and logs nothing, and
never sees the raw nonce. That README lists the rules and what a relay sees; a compromised relay can sign the app in
to another account, so guard its deploy rights like those of the app.

1. **A host of its own.** The app's listener takes forms from the relay's origin, so nothing else may be served
   there. `https://<region>-<project>.cloudfunctions.net` is shared by every function of the project: use the
   function's `run.app` address, or a Hosting site that serves only the relay, with this rewrite:

   ```json
   {"source": "/apple", "run": {"serviceId": "applesignin", "region": "europe-west1"}}
   ```

2. **Apple Developer account** (the paid program, and a primary App ID with Sign in with Apple enabled).
   Certificates, Identifiers & Profiles, Identifiers, **+**, **Services IDs**: identifier `com.example.app.web`.
   Enable **Sign in with Apple** on it and **Configure**: the primary App ID, the domain `apple-relay.example.com`,
   and the return URL `https://apple-relay.example.com/apple` (exactly; no trailing `/`). No file is uploaded to the
   domain.
3. **Firebase Authentication** (when the app signs in to Firebase): Sign-in method, **Apple**, with that Services ID.
   `revokeToken` also needs the OAuth code flow configuration (team ID, key ID, private key). Apple's key goes only
   there, never into the relay or the app.
4. **Check it:** `curl -i -X POST https://apple-relay.example.com/apple` answers 400, and a `GET` 405.
   `tool/verify_production_secure_flow` (check `apple-web`) runs a real sign-in.

## The checks in front of the other two relays

`relayGuard` ([`lib/relay_guard.dart`](lib/relay_guard.dart)) lets a request through only when:

- it is a `POST` of `application/json` to the relay's path, at most 64 KiB (analytics: 128 KiB), within 10 seconds;
- its App Check token (`X-Firebase-AppCheck`) is valid;
- its Firebase ID token (`Authorization: Bearer`) is valid. The functions require one, the plain servers only check
  one that is sent (`REQUIRE_USER=true` makes the analytics server require it);
- the rate limits have room: per App Check token and per user 60 a minute, with a limit per app and in all. They
  count per instance.

Tokens are checked with `firebase_admin_sdk`, which needs no credential. `PROJECT_NUMBER` makes the App Check check
exact. It keeps Google's App Check keys for six hours, so after a key rotation valid tokens may be refused until
then. A disabled user's token passes until it expires, and App Check tokens can be replayed.

## Error reporting

For `ErrorReportingTransport.relay(url)` of
[`firebase_error_reporting_dart`](../../firebase_error_reporting/firebase_error_reporting_dart/). Enable the Error
Reporting API. A report's service must be in `ERROR_SERVICES` (`SERVICES` of the plain server, whose optional
`APP_SERVICES` ties each service to an app) and its version must look like a release (`1.4.0`); otherwise 422. The
relay rebuilds the report from the fields it trusts, cuts and cleans them, and takes the user from the verified ID
token. It answers 204, 400 or 422 (the client drops the report) or 503 (the client keeps it).

## Analytics

For `AnalyticsTransport.relay(url)` of [`firebase_analytics_dart`](../../firebase_analytics/firebase_analytics_dart/).
The Measurement Protocol API secret (Admin > Data streams > the stream > Measurement Protocol API secrets) stays on
the server. The app id of the App Check token must be in `ALLOWED_APP_IDS` (optional for the plain server). The relay
checks the shape of the body (a `client_id` and 1 to 25 events, at most 130,000 bytes) and does not rewrite it: the
body's `user_id` is not tied to the verified user. It answers 204, 400, 403, 413 or 503; the client keeps the events
on 403 and 503 and drops them on 400 and 413. Where users are anonymous, a refreshed App Check token starts a new
per-token budget, and the limit per app is what bounds one install. The plain server's `GA_REGION=eu` collects in the
EU.

## Production check

`tool/verify_production.dart` runs the real client and the error reporting relay (on 127.0.0.1, with a made-up App
Check token) against the Error Reporting API of a project of yours, and prints `PASS`, `FAIL`, `INCONCLUSIVE` or
`SKIPPED` for each check. Reports have the service `verify-kit` and the run tag as their version; at the end it
prints what to look for in the console.

```sh
export ER_PROJECT_ID=my-project
export ER_ACCESS_TOKEN="$(gcloud auth print-access-token)"   # an account with Error Reporting Writer
read -rs ER_API_KEY && export ER_API_KEY                      # optional: a key restricted to the API
read -rs ER_OTHER_API_KEY && export ER_OTHER_API_KEY          # optional: a key of another API, to be refused
dart run tool/verify_production.dart          # prints the plan, sends nothing
dart run tool/verify_production.dart --yes    # at most six reports
```

## Tests

`dart test` runs everything with fakes: no emulator, no request to Google or Apple.
