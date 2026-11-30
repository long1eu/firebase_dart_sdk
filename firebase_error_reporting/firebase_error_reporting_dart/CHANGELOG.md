## Unreleased

- An `ErrorReporter` closes itself when its `firebase_app_dart` app is deleted (`FirebaseApp.onDeleteApp`), as the other
  clients of this repository do: nothing more is sent with the providers that app still holds. The events not sent yet
  are saved to the store and not flushed; before, the reporter went on sending for the deleted app.
- An `ErrorReporter` made on a `firebase_app_dart` app that is deleted already is closed from the start: nothing is
  sent. Before, it never closed, as the app's `onDeleteApp` emits nothing once the app is deleted.
- The constraint on `firebase_app_dart` is `^0.2.4` instead of `^0.2.3`, the version this package is developed and
  tested with.
- The answer of a refused event no longer shows part of a secret where two secrets overlap in it: the covered
  ranges are marked first and replaced after, as in the transport's redaction. Each whitespace-separated part of a
  header value and the percent-decoded forms are redacted too, and control characters are removed from the answer.
- The loopback rule of `mayCarryTokens` is the transport's: no leading-zero parts, and `::1` in any spelling.

Breaking changes (the package is not published yet):

- **`ErrorReportingTransport` is an `abstract interface class`.** A program may implement it, for another
  destination or a fake in a test:
  - its method is `send(ErrorEvent event, TransportContext context)`, where the context holds the app, the HTTP
    client and the `serviceContext`, says whether the event is still `wanted`, and builds its JSON with
    `reportedErrorEvent(event)`;
  - the results `SendResult`, `Delivered`, `RetryLater`, `Dropped` and `Cancelled` are exported.
- **`ErrorReportingTransport.direct({credentials, apiKey})` is replaced** by
  `ErrorReportingTransport.directWithCredentials(credentials)` and `ErrorReportingTransport.directWithApiKey(key)`.
- **`ErrorReporterOptions` holds the tuning:** `messageFormat`, `libraryFramePrefixes`,
  `collectionEnabledByDefault`, `maxQueueLength`, `maxEventsPerMinute`, `maxSimilarEventsPerMinute` and
  `sendDelay`.
  - `ErrorReporter` takes it as `options:`, in place of those parameters, and exposes it as `options`.
  - The limits `maxEventAge`, `maxAttemptsPerEvent`, `maxUserLength` and `maxRequestFieldLength` are private.
- **The deprecated `clock` and `random` parameters of the main constructor are removed:** `ErrorReporter.test`
  carries them.
- **`onDiagnostic` receives a `ReporterDiagnostic`**, a `ReporterDiagnosticKind` with a line of text, instead of
  a `String`.
- **`ErrorEvent`:**
  - the `fingerprint` argument and field are removed (the rate limit computes its own);
  - `copyWith` loses its `clear*` flags; `withoutUser()`, `withoutHttpRequest()`, `withoutReportLocation()` and
    `withoutTrace()` remove a field;
  - `toReportJson`, `toStoreJson` and `fromStoreJson` are removed, as are the JSON methods of `SourceLocation`,
    `HttpRequestContext` and `TraceContext`: the wire formats live in unexported code, and a custom transport uses
    `TransportContext.reportedErrorEvent`;
  - `==` no longer compares a fingerprint.
- **`HttpRequestContext.url` and `referrer` are `Uri`s, and the class has a `copyWith`.** They are sent without
  their query, fragment and user info, which often hold tokens. They are stripped when the error is recorded, so
  neither `beforeSend` nor the store sees them. The serializers of the API body and of the stores strip them
  again, for a `beforeSend` that changed the event and a queue saved by an older version. A URL still over 2,048
  characters is left out instead of cut. `withoutRemoteIp()` drops the client's address.
- **`ErrorReportingState.queue` is unmodifiable.** The constructor copies the list, so it is no longer `const`,
  and `ErrorReportingState.empty` is a `final`.
- **`watchIsolate` returns a `StreamSubscription<void>`;** cancelling it stops watching the isolate.
- `RetryLater` and `Dropped` have `==`, `hashCode` and `toString`.
- `ErrorReporter.trackedKinds`, a test seam, is no longer on the public class.

Other changes:

- `ErrorReportingTransport.structuredLog({sink, labels, traceProjectId})` writes each event as one JSON line on
  standard output, in Cloud Logging's structured-logging format, with the `@type` of a `ReportedErrorEvent`.
  - On Cloud Run, Cloud Run functions, GKE and App Engine the logging agent passes the line to Error Reporting, so
    the program holds no credential.
  - `severity` is `ERROR`, or `CRITICAL` for a fatal error.
  - Events go through the queue without the send delay, and `recordError` completes once the line is written.
  - A queue left by a crash is written by the next process only where the store's directory outlives the process.
  - `stdout` and `stderr` are never flushed, so the program's own writes to them keep working.
  - The transport throws `UnsupportedError` on the web.
- `TraceContext` (`tryParseCloudTraceContext`, `tryParseTraceparent`) and `recordError(trace:)`: the
  structured-log transport links the entry to the request's trace. The trace is kept in the store, and the other
  transports do not send it.
- `ErrorReporter.test(...)` carries the test seams (`clock`, `random`). `httpClient` stays a supported
  parameter of the main constructor (a proxy, custom TLS).
- `HttpRequestContext.toString` prints the URL without its query and fragment.
- `HttpRequestContext` has a `toString`; `ErrorReportingState` has `==`, `hashCode` and `toString`.
- In the V8 format, the `dart:` and `package:flutter` frames above the first frame of the program's own code are
  left out, and the header says how many: Error Reporting titles and groups by the top frames as sent. The
  `libraryFramePrefixes` option adds other libraries, or keeps every frame when empty
  (`defaultLibraryFramePrefixes` is the default).
- An error without stack frames gets a placeholder `reportLocation`. The API refuses an event whose message holds
  no stack trace it parses and that has no location, so such errors were dropped.
- The README and the docs of `MessageFormat` give what a probe run against the real API showed: the V8
  format is parsed and stays the default.
- The README: setup, the relay and direct transports, capturing errors, users and privacy, behaviour and
  limits. Its Dart snippets are compiled by `test/readme_snippets_test.dart`.
- Documentation: the example relay is in `examples/cloud_functions` (it was `examples/error_reporting_relay`).

## 0.1.0-dev.2

Fixes from an independent review:

- A `Retry-After` shorter than the backoff no longer shortens it (`Retry-After: 0` made a request loop), and
  an error recorded while a send is in flight no longer cuts a backoff short.
- Saves are serialised and coalesced, and the file store writes a temporary file of its own for each save:
  concurrent saves corrupted the file. Nothing is saved before the store was read, so `close()` during a slow
  load no longer erases the saved state.
- The file store saves without the oldest events when the state passes 8 MiB, so it never writes a file it
  refuses to read; `context.user` and the fields of `HttpRequestContext` are capped.
- Line breaks and control characters in the header become a visible `\n` or a space, so an error message can no
  longer forge stack frames.
- The fingerprint of the rate limit holds the start of the description (on the web many errors share the top
  frame), and the first virtual address of an obfuscated trace; the limiter forgets old kinds.
- The relay re-checks the collection switch right before sending; token providers time out after 10 s; a
  configured provider that fails, a token a header cannot hold, and a 401 or 403 from the relay pause the queue
  instead of dropping events. An event that fails ten times in a row is dropped.
- A request is aborted at its 30-second deadline. Refusal bodies are logged without the credentials of the
  request. A number JSON cannot hold no longer blocks the queue. A throwing `onDiagnostic` is ignored.
- `recordError(typeName:)`; `recordErrorText` with an empty stack no longer adds the reporter's own stack.

## 0.1.0-dev.1

- First version, not published: `ErrorReporter` with the relay and direct transports, the V8 and Dart
  message formats, memory, `localStorage` and file stores, a rate limit, retries with backoff, `beforeSend`,
  `runGuarded` and `watchIsolate`.
