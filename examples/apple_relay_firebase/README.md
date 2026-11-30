# apple_relay_firebase

An optional wrapper that deploys the reference Sign in with Apple relay, [`examples/apple_relay`](../apple_relay/), as a
Cloud Functions for Firebase HTTP function in Dart. The relay itself has no Firebase dependency; this package adds
`package:firebase_functions` and nothing else ([`bin/server.dart`](bin/server.dart) registers the relay's handler as
the `onRequest` function `applerelay`).

**Dart in Cloud Functions for Firebase is experimental.** It needs the Firebase CLI 15.15.0 or later with the
`dartfunctions` experiment turned on, Dart 3.11 or later (for `package:firebase_functions` 0.8), and the Blaze plan.
Its `.env` needs `APPLE_SERVICES_ID` (the CLI asks for it otherwise, and `--non-interactive` refuses), and may set
`APPLE_RELAY_PATH` (`/apple` by default). `build_runner` is a dev dependency because the CLI runs it on deploy.
The steps are in [the relay's README](../apple_relay/README.md#3a-firebase-hosting-and-a-dart-function-experimental).

## Requests that stall

The relay gives a body 30 seconds to arrive (408), and a refusal (404, 405, 400, 413) waits for the rest of the body
for 2 seconds at most, and 2 more after it was sent while the client still sends. The function is deployed with
`timeoutSeconds: 60`, `concurrency: 80` and `maxInstances: 2`: at most 160 requests at a time, and a bound on the
cost. These bound a flood and do not remove the problem: one that fills them keeps real sign-ins out while it lasts.

**Not fixed, and not fixable from this package**: the runtime (`firebase_functions` 0.8.0) owns the server, and a
handler sees a request only once its header is complete and its path is not one of the runtime's.

- `/__/health` and `/__/quitquitquit` are answered by the runtime without reading the body, so a `POST` there that
  withholds its body holds its connection (measured: still open after 400 seconds). Anyone can reach them.
- A `Host` or a path that `package:shelf` cannot parse is refused before the handler, with the same result.
- A connection with no complete header, or idle after an answer, stays for up to 240 seconds (`dart:io`'s default).
- A client that does not read its answer is not cut.

What Cloud Run in front of it does with these (its request timeout, whether it buffers bodies) was not tested.
