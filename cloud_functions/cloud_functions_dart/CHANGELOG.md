## Unreleased

- `FirebaseFunctions`, `FirebaseFunctions.emulator` and `FirebaseFunctions.emulatorFromEnvironment` take
  `messagingToken`, a `Future<String?> Function()` that gives the FCM registration token. A call sends it in the
  `Firebase-Instance-ID-Token` header (the function's `request.instanceIdToken`), as the other SDKs do from their
  Messaging client. Best effort: null, an empty value, an error or no answer within 10 s sends no header and fails
  no call; the token is never logged.

## 0.1.2

- No change in the API. The README, the example and the tests use the new names of `firebase_auth_providers_dart`
  0.6.0 and `firebase_app_dart` 0.3.0 (`FirebaseAuth`, `IdTokenResult`).
- Requires firebase_app_dart ^0.3.0.

## 0.1.1

- Accepts `firebase_auth_providers_dart` 0.5.x (`^0.5.0`); 0.4.x is no longer allowed.

## 0.1.0

First release.

- `FirebaseFunctions` for a `FirebaseApp`: `httpsCallable(name)` and `httpsCallableFromUrl(url)`, with a region
  (default `us-central1`), a custom domain, a default timeout of 70 seconds, an injectable HTTP client, a warning
  sink and `close()`; `isClosed` tells whether it is closed, and a use after `close()` is a `StateError`. Names,
  regions, custom domains and URLs are validated; `http` is accepted only for loopback hosts and the configured
  emulator.
- The emulator: `FirebaseFunctions.emulator(app, host: '127.0.0.1', port: 5001)`, or
  `FirebaseFunctions.emulatorFromEnvironment(app)` for `FIREBASE_FUNCTIONS_EMULATOR_HOST` (null when it is not set,
  an `ArgumentError` when it is malformed). An emulator on a Cloud Workstations host (a name ending in
  `.cloudworkstations.dev`, as in Firebase Studio) is called over `https`, as the JS SDK does; every other emulator
  over `http`. `FirebaseFunctions.test(...)` takes a clock and a `host:port` string, for tests.
- `HttpsCallable.call<T>([data])` returns an `HttpsCallableResult<T>`; a response of another type fails the call with
  `internal`. `callAbortable<T>(data, abortTrigger: ...)` is the call that can be cancelled. A call has a timeout
  that covers the token fetch and aborts the request, and optionally a limited-use App Check token
  (`HttpsCallableOptions`).
- `HttpsCallable.stream([data])` for streaming callables (server-sent events): `CallableMessage` events and a last
  `CallableResult`, both with `data` on the sealed `CallableStreamEvent`; cancel the subscription to stop it. An idle
  timeout instead of a total one, a non-2xx or JSON answer handled like a unary response, an end without a result
  reported as `internal`, and `close()` aborting streams too.
- Requests carry the ID token of `app.authProvider` as `Authorization: Bearer` and the App Check token of
  `app.appCheckProvider` as `X-Firebase-AppCheck`, only to `https` hosts, the configured emulator and loopback. An
  Auth provider error fails the call; an App Check error never does. Redirects are refused.
- Values: JSON types, with whole doubles written as integers as JavaScript writes them, large integers as exact
  digits on 64-bit platforms, and `Int64Value` and `UInt64Value` wrappers decoded in responses as `int`. Non-finite
  numbers, `DateTime`, `BigInt`, non-string map keys and nesting beyond 512 levels are refused with an
  `ArgumentError`.
- Responses: the callable envelope decides the code, the HTTP status table covers answers without one; the server's
  message is sanitized and kept, its details are decoded. Response bodies are capped (32 MiB, errors 1 MiB).
- `FirebaseFunctionsException` (`final`) with `errorCode` (`FunctionsErrorCode`, the 16 canonical codes, `unknown`
  for any other), `details` and `httpStatus`; a transport failure is `unavailable`, a deadline `deadline-exceeded`,
  a cancel `cancelled`.
- Runs on the Dart VM and the web (dart2js and dart2wasm) with no `dart:io` in the library. Requires
  `firebase_app_dart` `^0.2.4` and `_firebase_transport_dart` `^0.1.2`.
- Examples (`example/`), a Functions emulator fixture (`tool/functions_emulator`) and a production verification kit
  (`tool/verify_production_functions`).
