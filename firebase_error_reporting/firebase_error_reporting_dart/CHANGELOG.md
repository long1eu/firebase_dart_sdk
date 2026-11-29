## Unreleased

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
- `ErrorReporter.test(...)` carries the test seams (`clock`, `random`). The same parameters of the main
  constructor are deprecated and still work. `httpClient` stays a supported parameter of the main constructor
  (a proxy, custom TLS).
- `HttpRequestContext.toString` prints the URL without its query and fragment.
- `HttpRequestContext` has a `toString`; `ErrorReportingState` has `==`, `hashCode` and `toString`.
- The docs of `ErrorReportingTransport.send` no longer link to types the library does not export.
- In the V8 format, the `dart:` and `package:flutter` frames above the first frame of the program's own code are
  left out, and the header says how many: Error Reporting titles and groups by the top frames as sent. The
  `libraryFramePrefixes` option of `ErrorReporter` adds other libraries, or keeps every frame when empty
  (`defaultLibraryFramePrefixes` is the default).
- An error without stack frames gets a placeholder `reportLocation`. The API refuses an event whose message holds
  no stack trace it parses and that has no location, so such errors were dropped.
- The README and the docs of `MessageFormat` give what a probe run against the real API showed: the V8
  format is parsed and stays the default.
- The README: setup, the relay and direct transports, capturing errors, users and privacy, behaviour and
  limits. Its Dart snippets are compiled by `test/readme_snippets_test.dart`.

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
