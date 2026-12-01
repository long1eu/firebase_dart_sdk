# cloud_functions

Three small HTTP functions on the **experimental** Dart runtime of Cloud Functions for Firebase (`bin/server.dart`):

| Function | What it does | Settings in `.env` |
| --- | --- | --- |
| `applesignin` | Sign in with Apple's `form_post` relay, at `/apple` | `APPLE_SERVICES_ID` |
| `analytics` | forwards GA4 events, at `/collect`; App Check and a signed-in user required | `PROJECT_NUMBER`, `GA_MEASUREMENT_ID`, `ALLOWED_APP_IDS` |
| `googletoken` | adds the client secret to a Google token request (code with PKCE, or refresh) | `GOOGLE_CLIENT_ID` |

A function without its settings answers 503. Secrets stay in Secret Manager; `.env` names the version of each:
`FIREBASE_SECRET_REF_GA_API_SECRET=<secret>:<version>` and `FIREBASE_SECRET_REF_GOOGLE_CLIENT_SECRET=<secret>:<version>`.

## Deploy

You need Dart 3.11, the Firebase CLI 15.15.0 or later and the Blaze plan. Change the service account in
`bin/server.dart` to one of your project. Then:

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
# with GA_API_SECRET exported (read -rs GA_API_SECRET && export GA_API_SECRET keeps it out of the shell history):
PROJECT_ID=my-project PROJECT_NUMBER=123456789012 GA_MEASUREMENT_ID=G-XXXXXXXXXX dart run bin/analytics_relay.dart
```

`dart compile exe` makes a native binary of each. The comment at the top of `bin/analytics_relay.dart`
lists every variable; Apple's also reads `APPLE_RELAY_PATH` (`/apple`), `PORT` (8080) and
`APPLE_RELAY_VERIFY_TOKENS` (`false`, for debugging only, turns the token check off). On Cloud Run set
`TRUSTED_PROXY_HOPS=1` for the analytics relay, `--timeout=30`, `--concurrency` and `--max-instances`, and give
each its own service account: the analytics relay needs only access to its secret, Apple's nothing.

For a local try of the analytics relay, `HOST=127.0.0.1 REQUIRE_APP_CHECK=false` accepts requests without App Check on a loopback host.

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

## The checks in front of the analytics relay

`relayGuard` ([`lib/relay_guard.dart`](lib/relay_guard.dart)) lets a request through only when:

- it is a `POST` of `application/json` to the relay's path, at most 128 KiB, within 10 seconds;
- its App Check token (`X-Firebase-AppCheck`) is valid;
- its Firebase ID token (`Authorization: Bearer`) is valid. The function requires one, the plain server only checks
  one that is sent (`REQUIRE_USER=true` makes it require one);
- the rate limits have room: per App Check token and per user 60 a minute, with a limit per app and in all. They
  count per instance.

Tokens are checked with `firebase_admin_sdk`, which needs no credential. `PROJECT_NUMBER` makes the App Check check
exact. It keeps Google's App Check keys for six hours, so after a key rotation valid tokens may be refused until
then. A disabled user's token passes until it expires, and App Check tokens can be replayed.

## Analytics

For `AnalyticsTransport.relay(url)` of [`firebase_analytics_dart`](../../firebase_analytics/firebase_analytics_dart/).
The Measurement Protocol API secret (Admin > Data streams > the stream > Measurement Protocol API secrets) stays on
the server. The app id of the App Check token must be in `ALLOWED_APP_IDS` (optional for the plain server). The relay
checks the shape of the body (a `client_id` and 1 to 25 events, at most 130,000 bytes) and does not rewrite it: the
body's `user_id` is not tied to the verified user. It answers 204, 400, 403, 413 or 503; the client keeps the events
on 403 and 503 and drops them on 400 and 413. Where users are anonymous, a refreshed App Check token starts a new
per-token budget, and the limit per app is what bounds one install. The plain server's `GA_REGION=eu` collects in the
EU.

## Tests

`dart test` runs everything with fakes: no emulator, no request to Google or Apple.
