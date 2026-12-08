# _firebase_transport_dart

Internal request helpers shared by the `firebase_*_dart` packages of this repository. This package is shared by those
packages, not for application code: it can change between versions, and the products that use it do not expose its types
or exceptions in their own API. It follows pub's version rules: a change that can break a dependent's compile or
behaviour bumps the second number (0.1.x to 0.2.0); an addition bumps the third.

The package works on every platform, in the browser too. It is on pub.dev.

## What it holds

- **Hosts.** The rules for loopback hosts, emulator hosts and the URLs that may carry tokens.
- **Tokens.** One source of Auth and App Check tokens per attempt, bound to the origin they were fetched for.
- **Headers.** The names of the Firebase request headers and checks of header values.
- **Failures.** One sealed family, `TransportError`: `TransportException`, `CapExceededException`,
  `TokenFetchException` and the `SseException`s. A `switch` over it is exhaustive.
- **Status mapping.** The gRPC status codes (`RpcStatus.code`), their Firebase exception codes
  (`RpcStatus.firebaseCode`) and the mapping from HTTP statuses, failures and error bodies.
- **Capped send and read.** Sending a request and reading a response with a limit on the bytes read.
- **Bounded numbers, a JSON depth guard and a one-time log.**
- **Server-sent events.** `SseDecoder`, a `StreamTransformer` from the body's bytes to `SseEvent`s with limits on event
  and stream size; a malformed or too large body ends the stream with an `SseException` as its error.
- **WebSockets.** `platformWsConnector` opens a `WsChannel` of whole text frames. On the VM the upgrade is made by
  hand: it sends the caller's headers, follows no redirect, turns compression off, bounds one inbound message by its
  bytes and the upgrade by 30 s, and takes `HTTPS_PROXY` and `NO_PROXY` for `wss` targets (never for loopback or
  `ws`). In a browser no header is sent, so `wsConnectorSendsHeaders` is false. A `WsConnectException` never holds
  the URL; a refused upgrade keeps its HTTP status. `package:_firebase_transport_dart/ws_io.dart` (VM only) gives
  `ioWsConnector` with its test parameters.
- **Tests.** `package:_firebase_transport_dart/testing.dart` has `fakeRequestTokens`; the main library has no test hooks
  of its own for tokens.

The main library lists its exports by owner (failures, hosts, tokens and headers, capped send and read, guarded values,
WebSockets, the runtime), each with an explicit `show`.

## Rules

**Rule L (loopback).** After lowercasing and removing one pair of surrounding brackets, a host is loopback when it is
`localhost`; or four dot-separated parts, each 1 to 3 ASCII digits with value at most 255 and either `0` or starting with 1 to 9 (so `127.0.0.09` is not loopback), the first being `127`; or it
contains `:` and parses as the IPv6 address `::1`. Nothing else is loopback: not `*.localhost`, not `0.0.0.0`, not
`::ffff:127.0.0.1`, not a name that resolves to a loopback address, not a name with a trailing dot.

**Rule E (emulator host).** `EmulatorHost.parse` accepts `host:port` or `[ipv6]:port`. The port must be 1 to 65535. A
bracketed host must be an IPv6 address. A host equal to, or ending with a dot and one of, a list of production domains
(`googleapis.com`, `google.com`, `cloudfunctions.net`, `run.app`, `firebaseio.com`, `firebasedatabase.app`,
`firebaseapp.com`, `web.app`, `appspot.com`, `firebasestorage.app`, `googleusercontent.com`, `hosted.app`,
`firebase.com`, `goog`, `gstatic.com`, `googleapis.cn`, `recaptcha.net`, `crashlytics.com`, `app-measurement.com`,
`google-analytics.com`) is refused. A text with a scheme, a path, user info, `%`, `_` or whitespace is refused. A host
that starts or ends with `.`, or has an empty label, is refused. A host whose last label is a number (all digits, or
`0x` and hexadecimal digits) must be an IPv4 address of four decimal parts without leading zeros: `2130706433`,
`0x7f.1`, `0177.0.0.1` and `127.1`, which a resolver reads as `127.0.0.1`, are refused. The error message names the
rule that failed and never repeats any part of the input. The list of domains is a best effort and may grow in any
release: a production service behind a custom domain or an IP address passes it, and then only the application's
explicit configuration protects. There is no way to opt out: an emulator hosted under a refused domain needs another
name or its IP address.

**Rule T (tokens).** `mayCarryTokens` is true only when the URL has a non-empty host and empty user info, and: the
scheme is `https` or `wss`; or the scheme is `http` or `ws` and the host is loopback; or the scheme is `http` or `ws`,
an emulator is given and it owns the URL. Every other URL is false.

## Limits

- The package does not resolve names. `localhost` is trusted as loopback even if the machine's hosts file points it
  elsewhere.
- A provider that ignores the limited-use contract and returns its session token cannot be detected by a caller.
- Tokens sent to a configured emulator travel in clear text, also when the emulator is on another machine.
- A body left before its end (cut at a cap, cancelled, aborted or timed out) is not read further by the package: it
  cancels its subscription to the body, and `sendCapped` and `sendStreaming` also complete the request's abort future
  (`readCapped` only cancels, and a body of `sendStreaming` aborts its request when that subscription is cancelled).
  Whether the connection closes is the client's part. With `http.Client()` on the VM (`IOClient`), `dart:io` closes it:
  `test/abandoned_body_io_test.dart` checks that a server sending without end writes less than 16 MiB after the call
  returns, then fails to write within a second. How much gets through first depends on the platform's socket buffers.
  A custom client that ignores the abort and keeps reading the body after its listener cancels would hold the socket
  and the bandwidth until it is closed.
- Limited-use tokens cost one mint per attempt. Each attempt, each retry and each stream reconnect asks the provider
  for a new token, and the token is never kept. A mint is an attestation round trip and counts against the project's
  App Check quota. Concurrent requests are not coalesced: ten calls in flight are ten mints. When the caller's wait
  ends before the mint does, the minted token is discarded. A product's deadline for the whole call includes the mint.
  Applications should ask for limited-use tokens only on calls whose backend consumes them.
