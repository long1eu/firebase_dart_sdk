# relay_guard

The checks every relay in this repository makes before it forwards a request with its own credentials. A relay
is a small server of yours: an app in users' hands sends it error reports (`firebase_error_reporting_dart`) or
analytics events, and the relay forwards them to a Google API with a credential the app must not hold. Without
checks anyone could use it to write into your project.

`relayGuard(verifier: ...)` is `package:shelf` middleware that lets a request through only when:

- it is a `POST` of `application/json`, to `path` when one is given, no larger than `maxBodyBytes` (64 KiB by
  default) whether the size is declared or streamed, and the body arrives within `bodyTimeout` (10 s);
- it has a valid App Check token in `X-Firebase-AppCheck` (unless `requireAppCheck: false`, for development);
- a Firebase ID token in `Authorization: Bearer`, when present, is valid; with `requireUser: true` it must be
  present;
- every rate limit has room, each a window of one minute: `maxPerCallerPerMinute` (60) per App Check token
  **and** per user, so many accounts behind one token do not multiply the budget; `maxPerAppPerMinute` (3000)
  per app; `maxPerMinute` (10000) in all. Without an App Check token the address counts instead of the token.
  Behind a proxy (Cloud Run's front end, a load balancer) the connection's address is the proxy's: set
  `trustedProxyHops` to the number of proxies that append to `X-Forwarded-For` (1 on Cloud Run), and the address
  is read that many entries from the right, so a caller cannot choose it. IPv6 counts per /64. The limits are
  per process: with several instances each counts on its own.

It answers 404, 405, 415, 413, 408, 400, 401, 429 (`Retry-After: 60`) or 503 (`Retry-After: 30`, when the keys
that check the tokens could not be fetched), with `Connection: close` and without saying why: the reason goes to
`log`. The handler behind it reads `callerOf(request)` (the verified app id and uid) and `bodyOf(request)`.

The checks themselves are `GuardChecks` (`lib/src/checks.dart`): functions of the method, the path, the headers, the
caller and the body, without shelf, streams, timers or a clock. `relayGuard` drives them; a server of another kind can.
A `Content-Type` that is none is 415.

With `readBody:` the server reads the body in the guard's place (after the tokens and the limits, as always): the
guard then leaves the stream of the request alone and has no deadline of its own. That is for
[`relay_function`](../relay_function/), which needs no `serveGuarded`.

Otherwise serve it with `serveGuarded(handler, address, port)` instead of `shelf_io.serve`: it destroys every connection
20 seconds after it was accepted, because a client that sends the headers and never the body would otherwise
hold the connection forever (`dart:io` reads the body before it writes any answer). On Cloud Run also set
`--timeout=30` and choose `--concurrency` and `--max-instances`.

Tokens are checked by a `CallerVerifier`. `AdminCallerVerifier(FirebaseApp app)` uses Google's
[`firebase_admin_sdk`](https://pub.dev/packages/firebase_admin_sdk): `app.appCheck().verifyToken` and
`app.auth().verifyIdToken`. Checking needs no credential, only the project id
(`FirebaseApp.initializeApp(options: AppOptions(projectId: ...))`); pass `projectNumber` to make the App Check
check exact (the verifier then also checks the issuer and audience against the number, which
`firebase_admin_sdk` does not). Each check is bounded by `timeout` (10 s), since `firebase_admin_sdk` fetches
the keys without a time limit. Only verdicts about the token or the user become `CallerRejected` (401);
anything else (keys that cannot be fetched, a timeout, the permission of the credential with `checkRevoked`)
reaches the guard as an error (503). `firebase_admin_sdk` skips the signature of ID tokens whenever
`FIREBASE_AUTH_EMULATOR_HOST` is set, so the verifier refuses to start with it set unless
`allowEmulator: true`. ID tokens of every tenant of the project are accepted, and without `checkRevoked` a
disabled user's token passes until it expires (at most an hour). Implement `CallerVerifier` yourself to use another library.

Before `firebase_admin_sdk` sees a token, the verifier checks its shape and refuses (401) anything else: at
most 8192 characters, three base64url segments, a header that is a JSON object with `alg` `RS256`, `typ` `JWT`
and a `kid` that is a non-empty string, and a payload that is a JSON object. `firebase_admin_sdk` 0.5.6 answers
some of these (a payload that is a string, a `kid` that is a number) with a `TypeError`, which would be a 503
anyone could cause, before any rate limit. A `TypeError` for a token whose signature held is still a 503: such
a token is Google's doing, not the caller's.

The verifier also stands between `firebase_admin_sdk` and its key fetches (with `http.runWithClient`, since
the library uses the top-level `http.get`): requests that need a key set at the same time share one fetch,
bounded by `timeout` and 1 MiB, and after a fetch that failed none is tried for 30 seconds (every token that
needs those keys is 503 until then). So an outage at Google costs one outbound request per 30 seconds, not one
per incoming request.

**Key rotation.** `firebase_admin_sdk` keeps the App Check keys for six hours and does not fetch them again
when a token names a key it does not know. After Google rotates the keys, valid App Check tokens signed with a
key published within those six hours may be refused (401) until the cached set runs out. The verifier uses the
library's check as it is; the behaviour is to be reported upstream, to `firebase_admin_sdk`.

It needs Dart 3.9 or later (`sdk: ^3.9.0`), the minimum of `firebase_admin_sdk`.

```
dart test        # no emulator needed
```

Used by [`error_reporting_relay`](../error_reporting_relay/) and [`analytics_relay`](../analytics_relay/). Not
done: App Check replay protection
(`consumeAppCheckToken`).
