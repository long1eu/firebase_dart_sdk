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
