# cloud_functions

One small HTTP function on the **experimental** Dart runtime of Cloud Functions for Firebase (`bin/server.dart`):

| Function | What it does | Setting in `.env` |
| --- | --- | --- |
| `applesignin` | Sign in with Apple's `form_post` relay, at `/apple` | `APPLE_SERVICES_ID` |

Without its setting it answers 503.

## Deploy

You need Dart 3.11, the Firebase CLI 15.15.0 or later and the Blaze plan. Change the service account in
`bin/server.dart` to one of your project. Then:

```sh
firebase experiments:enable dartfunctions
firebase deploy --only functions:dart
```

**Limits.** The function is public. The runtime waits for a request body that never comes, so one client can hold
connections until the timeout; `timeoutSeconds`, `concurrency` and `maxInstances` bound what that costs, not the
downtime.

## Run Apple's relay as a plain server

The relay is a `package:shelf` handler in `lib/`, and runs on any `https` host without Cloud Functions. TLS is the
host's.

```sh
APPLE_SERVICES_ID=com.example.app.web dart run bin/apple_relay.dart
```

It listens on `127.0.0.1`, and on Cloud Run (`K_SERVICE` is set) on every interface. In a container anywhere else set
`HOST=0.0.0.0`: `HOST` is the address to listen on. The relay has no sign-in, so whoever reaches that address can post
to it. (`bin/server.dart` is different: `firebase_functions` always listens on every interface.)

`dart compile exe` makes a native binary. It also reads `APPLE_RELAY_PATH` (`/apple`), `PORT` (8080) and
`APPLE_RELAY_VERIFY_TOKENS` (`false`, for debugging only, turns the token check off). On Cloud Run set `--timeout=30`,
`--concurrency` and `--max-instances`, and give it a service account of its own, which needs no role.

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
   `revokeTokenWithAuthorizationCode` also needs the OAuth code flow configuration (team ID, key ID, private key). Apple's key goes only
   there, never into the relay or the app.
4. **Check it:** `curl -i -X POST https://apple-relay.example.com/apple` answers 400, and a `GET` 405.
   `tool/verify_production_secure_flow` (check `apple-web`) runs a real sign-in.

## Tests

`dart test` runs everything with fakes: no emulator, no request to Google or Apple.
