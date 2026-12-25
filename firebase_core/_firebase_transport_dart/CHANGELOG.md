## Unreleased

- Security: the VM WebSocket connector refuses a fragmented message whose frame claims close to 2^63 bytes. The
  lengths of the frames of one message were added before the comparison with the limit, so a frame claiming 2^63-1
  bytes after another made the sum negative and the message passed `maxMessageBytes` unbounded. The length is now
  compared with the room left, and the channel closes with 1009 as for any message over the limit.

## 0.1.5

- New: the WebSocket connector, moved from `firebase_database_dart` without a change of behaviour, for every
  product that holds a socket open. The main library exports `WsChannel`, `WsEvent` and its subtypes,
  `WsConnector`, `WsConnectFailure`, `WsConnectException`, `platformWsConnector` and `wsConnectorSendsHeaders`;
  `package:_firebase_transport_dart/ws_io.dart` (VM only) exports `ioWsConnector` and `IoWsChannel`. On the VM the
  upgrade is made by hand with the caller's headers, follows no redirect, turns compression off, bounds one inbound
  message by its bytes and the whole upgrade by 30 s, and honours `HTTPS_PROXY` and `NO_PROXY` for `wss` targets
  (never for loopback or `ws`); in a browser the headers are not sent and a close code the browser refuses becomes
  1000. No exception holds the URL; a refused upgrade keeps its HTTP status.
- New dependencies: `crypto` (the upgrade's accept check) and `web` (the browser's WebSocket).
- `RequestTokens.authUserId`: the id of the Firebase user the Auth token names (its `user_id` claim, or `sub` when
  the token has a `firebase` claim), read without verifying the token; null for a token that names no Firebase user
  (not a JWT, or a JWT with a `sub` only, as the ID token of a Google service account). A product compares it with
  the user a request was made for, because an Auth provider answers a token request for whoever is signed in when
  it answers. `withoutAuth()` gives tokens whose `authUserId` is null.

## 0.1.4

- No change in the API: the token source reads the `IdTokenResult` of `firebase_app_dart` 0.3.0 (was
  `GetTokenResult`).
- Requires firebase_app_dart ^0.3.0.

## 0.1.3

- Security: rule E (`EmulatorHost`) refuses more production hosts: `googleusercontent.com`, `hosted.app`,
  `firebase.com`, `goog`, `gstatic.com`, `googleapis.cn`, `recaptcha.net`, `crashlytics.com`, `app-measurement.com`,
  `google-analytics.com`, and the subdomains of each. The list may grow in any release.
- Security: rule E refuses a host that a resolver reads as an IPv4 address in another spelling than four decimal
  parts: `2130706433`, `0x7f.1`, `0177.0.0.1`, `127.1`, `127.0.0.01`. They were accepted as names, so the host that
  was checked was not the host that was connected to. The new message is `emulator host: not an IPv4 address`.
  Migration: write the address as `127.0.0.1`.
- Auth, Storage and Realtime Database now use rule E for their emulator host too (they had parsers of their own).

## 0.1.2

- New: `EmulatorHost.isCloudWorkstation` and `EmulatorHost.httpScheme`. An emulator on a Cloud Workstations host (a
  name ending in `.cloudworkstations.dev`, as in Firebase Studio) is reached over `https`, as `isCloudWorkstation` of
  the JS SDK decides; rule E still refuses production hosts.
- `TokenSource` no longer warns that tokens travel in clear text to a remote emulator reached over `https`.

## 0.1.1

- The constraint on `firebase_app_dart` is `^0.2.4` instead of `^0.2.3`, the version this package is developed and
  tested with.
- README: the package is on pub.dev.

## 0.1.0

First version. Internal request helpers shared by the `firebase_*_dart` packages of this repository. Not for
application code.

### Changes before the first release

These came after the first draft below and before 0.1.0 was published, so they are all in 0.1.0; the callers in this
repository are updated.

- **`TransportError`** is a new sealed family. `TransportException`, `CapExceededException` and `TokenFetchException`
  extend it (same names, same members), and so does the new sealed `SseException`. Migration: catch `TransportError` for
  "any failure of the package", and `switch` over it without a default.
- **`SseDecoder` is a `StreamTransformer<List<int>, SseEvent>`** (`response.stream.transform(SseDecoder(...))`) instead of
  a push parser with `add` and `close`. `SseItem` is gone. `SseMalformed`, `SseEventTooLarge` and `SseStreamTooLarge` are
  now `SseException`s that end the stream as its error, after the events before them; `SseMalformed.truncated` tells a
  body that ended inside an event from invalid bytes (it replaces the `close()` call). Migration: listen to the
  transformed stream, and handle `SseException` in `onError`.
- **`RequestTokens.headersFor` is `takeHeaders`** (it still works once; the name says it consumes the tokens).
- **`RequestTokens.forTesting` is removed.** Tests use `fakeRequestTokens(...)` from
  `package:_firebase_transport_dart/testing.dart`; the main library no longer carries a test factory.
- **`RpcStatus.kebab` is `firebaseCode`**, and `RpcStatus.code` is the gRPC number (0 to 16), so
  `RpcStatus.fromCode(status.code)` round-trips.
- **`rpcStatusOfFailure`** maps `SseException` to `RpcStatus.internal` (it was `unknown` when these were not exceptions).
- **The main library lists its exports by owner with explicit `show` lists.** Nothing public is dropped; a new public name
  in a source file now has to be added to the barrel.

- `SseEvent` gets `==`, `hashCode` and `toString` (the data is left out of the text).
- `RequestTokens.withoutAuth()`: the same tokens without the Auth token, for an attempt that must go out for no user;
  the original counts as used.
- `TransportException.statusCode`: the HTTP status of a `redirected` refusal (null for the other failures). A
  `sendCapped(acceptNotModified: true)` caller gets a 304 Not Modified from the request's origin as a `CappedResponse`
  with an empty body; every other 3xx is still refused. `sendStreaming`'s `headersDeadline` and `readCapped`'s
  `deadline` are `required Duration?`: an explicit null means no deadline, for a caller with its own watchdog, and then
  a `cancel` future is required (without one the call throws `ArgumentError` before it sends or reads). `readCapped`
  takes an optional `cancel` future, which ends the read with `TransportFailure.cancelled`. An accepted 304 also
  completes the request's abort future, so its connection is released whatever the client does with the body.
- `sendCapped`, `sendStreaming` and `readCapped` take `redact`: values the request carries outside its URL query and
  headers (an id in a path segment, a field of the body) that are redacted from a client error's detail too, as
  written and percent-decoded, when they have four characters or more. Before, a message that quoted only such a value
  kept it.

### First draft

- Hosts: `isLoopbackHost` (rule L), `isHostLabel` and `EmulatorHost` (rule E). Rule L: a host is loopback only when it is
  `localhost`, a `127.x.x.x` address or the IPv6 `::1`; rule E: an emulator host is `host:port` and never a production
  domain.
- Tokens: `TokenSource`, `RequestTokens` and the token rules (rule T: tokens go only to `https` or `wss` hosts, which
  includes production, to the configured emulator, or to a loopback host); one failure rule for Auth and App Check tokens.
- Headers: `FirebaseHeaders`, `AuthHeaderStyle` and the header value checks.
- Status mapping: `RpcStatus` and `RpcErrorBody`.
- Capped send and read: `sendCapped`, `sendStreaming` and `readCapped` with `CappedResponse`, `TransportException` and
  `CapExceededException`. A body left before its end has its subscription cancelled (and, in `sendCapped` and
  `sendStreaming`, its request aborted); with `IOClient` the connection then closes, which a test against a server
  sending without end checks.
- Bounded numbers, a JSON depth guard and a one-time log: `parseBoundedInt`, `decodeGuardedBytes`,
  `decodeGuardedText` and `LogOnce`.
- Server-sent events: `SseDecoder`.

Limits: the package does not resolve names, a provider that returns its session token as a limited-use token cannot be
detected, tokens sent to an emulator travel in clear text, and each limited-use token costs one mint per attempt (see the
README).
