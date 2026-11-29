## Unreleased

### Breaking (unreleased API)

The package has never been published, so these change the 0.1.0 API in place.

- `HttpsCallableResult<T>` and `call<T>()`: `data` is a `T`. A response of another type fails the call with
  `internal` instead of a `TypeError` at the caller's cast. Migration: `call<Map<String, Object?>>()` replaces
  `result.data! as Map<String, Object?>`; without `T` the type is `dynamic`.
- `HttpsCallable.call` and `.stream` take `data` and `abortTrigger` as named parameters (an optional positional and a
  named parameter cannot be mixed). Migration: `call(x, trigger)` becomes `call(data: x, abortTrigger: trigger)`,
  `call()` and `stream()` are unchanged.
- `CallableStreamEvent.data` is declared once on the sealed base, so a payload is read without a `switch`.
- `FirebaseFunctions.emulator(app, host:, port:, ...)` replaces the `emulatorHost: 'host:port'` string of the main
  constructor, which is removed; the emulator has no custom domain there. `emulatorHost` (the field) becomes
  `emulatorAddress`, a `(host:, port:)` record, and `emulatorHostFromEnvironment` becomes `emulatorFromEnvironment`,
  a `(host:, port:)` record that throws an `ArgumentError` for a malformed variable. Migration:
  `FirebaseFunctions(app, emulatorHost: '127.0.0.1:5001')` becomes `FirebaseFunctions.emulator(app)`.
- `FirebaseFunctions.isClosed` is public (it was `@internal`). A use after `close()` is a `StateError` everywhere: a
  stream made before `close()` and listened to afterwards now emits it as an error event instead of `cancelled`; a
  call in flight when the instance closes still ends `cancelled`.
- `HttpsCallable.internal` and the `@internal` members of `FirebaseFunctions` (`httpClient`, `startCall`,
  `tokensFor`, `bareUnauthorized`, `abortedBeforeSend`) are removed; the plumbing lives in a `CallEngine` that is not
  exported. `HttpsCallable` has no public constructor.
- `FirebaseFunctionsException.cause` is removed; it was always null.
- Removed what the previous change had only deprecated: `firebaseFunctionsExceptionCodes` (use
  `FunctionsErrorCode.values`) and the `elapsed` parameter of the main constructor (use `FirebaseFunctions.test`).

### Added

- `FunctionsErrorCode` and `FirebaseFunctionsException.errorCode`: the 16 canonical codes as an enum, with
  `unknown` for a code the package does not know. `FirebaseFunctionsException` is `final`, so the new member breaks
  no implementer.
- `FirebaseFunctions.test(...)` takes the clock and a `host:port` string for the emulator, for tests.
- `HttpsCallableResult.data` documents that `Int64Value` and `UInt64Value` arrive as `int`.

## 0.1.0

- `FirebaseFunctions` for a `FirebaseApp`: `httpsCallable(name)` and `httpsCallableFromUrl(url)`, with a region
  (default `us-central1`), a custom domain, an emulator host (`emulatorHostFromEnvironment` reads
  `FIREBASE_FUNCTIONS_EMULATOR_HOST`), a default timeout of 70 seconds, an injectable HTTP client, a warning
  sink and `close()`. Names, regions, custom domains and URLs are validated; `http` is accepted only for
  loopback hosts and the configured emulator.
- `HttpsCallable.call(data, abortTrigger)` returns an `HttpsCallableResult`. A call has a timeout that covers
  the token fetch and aborts the request, a cancellation future, and optionally a limited-use App Check token
  (`HttpsCallableOptions`).
- Requests carry the ID token of `app.authProvider` as `Authorization: Bearer` and the App Check token of
  `app.appCheckProvider` as `X-Firebase-AppCheck`, only to `https` hosts, the configured emulator and
  loopback. An Auth provider error fails the call; an App Check error never does. Redirects are refused.
- Values: JSON types, with whole doubles written as integers as JavaScript writes them, large integers as
  exact digits on 64-bit platforms, and `Int64Value` and `UInt64Value` wrappers decoded in responses. Non-finite
  numbers, `DateTime`, `BigInt`, non-string map keys and nesting beyond 512 levels are refused with an
  `ArgumentError`.
- Responses: the callable envelope decides the code, the HTTP status table covers answers without one; the
  server's message is sanitized and kept, its details are decoded. Response bodies are capped (32 MiB, errors
  1 MiB).
- `FirebaseFunctionsException` with the 16 codes (`firebaseFunctionsExceptionCodes`), `details`, `httpStatus`;
  a transport failure is `unavailable`, a deadline `deadline-exceeded`, a cancel `cancelled`.
- `HttpsCallable.stream(data, abortTrigger)` for streaming callables (server-sent events): `CallableMessage`
  events and a last `CallableResult`; an idle timeout instead of a total one, a non-2xx or JSON answer handled
  like a unary response, an end without a result reported as `internal`, and `close()` aborting streams too.
- Runs on the Dart VM and the web (dart2js and dart2wasm) with no `dart:io` in the library.
- Examples (`example/`), a Functions emulator fixture (`tool/functions_emulator`) and a production verification
  kit (`tool/verify_production_functions`).
