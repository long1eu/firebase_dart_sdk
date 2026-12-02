# firebase_error_reporting_dart

Unofficial pure-Dart reporter of Dart errors to
[Google Cloud Error Reporting](https://cloud.google.com/error-reporting), in the Google Cloud project behind a
Firebase app. For Windows and Linux apps, servers, command-line tools and the web, where FlutterFire's
`firebase_crashlytics` has no implementation.

**On Android, iOS and macOS, use the official Crashlytics plugin instead:** it also captures native crashes and
ANRs and symbolicates obfuscated builds. A Flutter app can use both: Crashlytics on mobile, this package on
desktop and the web. [docs/guides/crash_reporting.md](https://github.com/long1eu/firebase_dart_sdk/blob/main/docs/guides/crash_reporting.md)
compares the choices on each platform.

**Status: 0.1.1, an early release.** Install it with `dart pub add firebase_error_reporting_dart`. The design is in
[docs/error_reporting_spec.md](https://github.com/long1eu/firebase_dart_sdk/blob/main/docs/error_reporting_spec.md).

## What you get

Errors in the Error Reporting page of the Google Cloud console, grouped by type and stack, with counts, first
and last occurrence, a resolution status, and notifications for new and regressed errors. Error Reporting has no
charge of its own; reports become Cloud Logging entries, which count toward Logging ingestion. It keeps 30 days.

## Which transport

| Where the program runs | Transport | Credential in the program |
| --- | --- | --- |
| An app in users' hands (desktop, the web) | `ErrorReportingTransport.directWithApiKey(app.options.apiKey)` | the API key of its Firebase options |
| A server or a job on Cloud Run, Cloud Run functions, GKE or App Engine | `ErrorReportingTransport.structuredLog()`, a JSON line on standard output | none: the platform's logging agent writes |
| Any other server, job or tool you run | `ErrorReportingTransport.directWithCredentials(...)` | a service account or Application Default Credentials |

All of them go through the same queue, rate limit and store.

**The key in the app.** Whoever takes the key from the app can send reports into your project, and nothing else if
the key is restricted to the APIs the app needs. They can't read the reports.

A relay of your own, with `ErrorReportingTransport.relay(url)`, is for who wants App Check or sign-in in front: the
app sends each report there with its App Check token and the ID token of a signed-in user, and your server checks
them and forwards the report.

## Set up a project

1. Enable the Error Reporting API in the project of your Firebase app.
2. For an app in users' hands, add the Error Reporting API to the allowed APIs of the API key of its Firebase
   options (Google Cloud console, **APIs & Services**, **Credentials**, the key, **API restrictions**). For a
   server or a tool you run, give its service account the role Error Reporting Writer
   (`roles/errorreporting.writer`).

## Report from an app: with its Firebase API key

```dart
import 'dart:io';

import 'package:firebase_error_reporting_dart/firebase_error_reporting_dart.dart';
import 'package:firebase_error_reporting_dart/io.dart';

final ErrorReporter reporter = ErrorReporter(
  app,
  service: 'notes-desktop',
  version: '1.4.0',
  transport: ErrorReportingTransport.directWithApiKey(app.options.apiKey),
  store: FileErrorReportingStore(Directory.systemTemp),
);
```

`service` is what the console groups and filters by; `version` is the release (`1.4.0`), not a build number,
because Error Reporting keeps at most 10,000 pairs of a version and an error group. Use a directory of your app
for the store (from `path_provider` in Flutter), so reports that could not be sent survive a restart. In a
browser use `ErrorReportingStore.localStorage()`.

With the key of the app's options, an API key limited to an Android or Apple app works when the app's `FirebaseOptions` name it: [guide](https://github.com/long1eu/firebase_dart_sdk/blob/main/docs/guides/api_keys.md).

## Report from a server or a tool: directly

```dart
import 'dart:convert';
import 'dart:io';

import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';

final OAuthTokenProvider credentials = OAuthTokenProvider.serviceAccount(
  jsonDecode(File(Platform.environment['SERVICE_ACCOUNT_KEY_FILE']!).readAsStringSync()),
  scopes: const <String>['https://www.googleapis.com/auth/cloud-platform'],
);
final ErrorReporter reporter = ErrorReporter(
  app,
  service: 'billing-worker',
  version: '2.0.1',
  transport: ErrorReportingTransport.directWithCredentials(credentials),
);
```

On Google Cloud, `applicationDefaultCredentials(scopes: ...)` from `package:firebase_auth_providers_dart/adc.dart`
gives the tokens of the service's own account. Never put a service account key in an app.

## Report from a server on Google Cloud: structured logs

On Cloud Run, Cloud Run functions, GKE and App Engine, the platform's logging agent reads standard output and
passes JSON lines to Cloud Logging. A line with the `@type` of a `ReportedErrorEvent` goes on to Error Reporting,
so the program needs no credential and makes no request:

```dart
import 'dart:io';

final ErrorReporter reporter = ErrorReporter(
  app,
  service: 'billing-api',
  version: '2.0.1',
  transport: ErrorReportingTransport.structuredLog(
    labels: const <String, String>{'region': 'europe-west1'},
  ),
);

// In a request handler: link the entry to the request's trace.
Future<void> handle(HttpRequest request) async {
  try {
    // ...
  } on Object catch (error, stack) {
    await reporter.recordError(
      error,
      stack,
      trace: TraceContext.tryParseCloudTraceContext(request.headers.value('x-cloud-trace-context')) ??
          TraceContext.tryParseTraceparent(request.headers.value('traceparent')),
    );
  }
}
```

Each event is one line:

- `severity`: `ERROR`, or `CRITICAL` for a fatal error;
- `message`: the formatted error and stack;
- the `@type`, `eventTime`, `serviceContext` and `context` of a `ReportedErrorEvent`;
- `time`;
- `logging.googleapis.com/trace`, `spanId` and `trace_sampled` when the event has a trace and the app's options a
  `projectId`;
- `logging.googleapis.com/labels`.

The formats are Google's
[structured logging](https://docs.cloud.google.com/logging/docs/structured-logging) and
[Error Reporting log entries](https://docs.cloud.google.com/error-reporting/docs/formatting-error-messages).

Events go through the same queue as the other transports, without the send delay, and `recordError` completes
once the line is written: `await reporter.recordError(error, stack, fatal: true)` and then `exit(1)` loses nothing.
Only with a file store in a directory that outlives the process (a VM, a mounted volume) is a queue left by a crash
written, in order and with its original times, when the next process starts. On Cloud Run and Cloud Run functions
an instance's files go with it, so there the queue lives as long as the process. `stdout` and `stderr` are written
synchronously and never flushed, so the program's own writes to them keep working. A line longer than about 4 KB
can interleave with another process's output on a shared pipe.

**Elsewhere the lines reach nothing**: on a machine without such an agent they are only lines on standard output,
so use `directWithCredentials` there. Not available on the web (`UnsupportedError`).

## Capture errors

```dart
await reporter.runGuarded(() async {
  // The program: errors that escape it, and errors of work it starts and nobody awaits, are reported.
});
```

```dart
try {
  await File('notes.json').readAsString();
} on FileSystemException catch (error, stack) {
  await reporter.recordError(error, stack, reason: 'while loading the notes');
}
```

In Flutter, set the two hooks yourself before `runApp`, as with Crashlytics:

```dart flutter
FlutterError.onError = (details) {
  FlutterError.presentError(details);
  reporter.recordError(details.exception, details.stack, reason: details.context?.toString(), fatal: true);
};
PlatformDispatcher.instance.onError = (error, stack) {
  reporter.recordError(error, stack, fatal: true);
  return true;
};
```

`fatal: true` sends the report at once and marks the header `[fatal]`. Errors of other isolates:
`reporter.watchIsolate(isolate)` from `io.dart`, until the subscription it returns is cancelled. Before a program exits, `await reporter.close()` sends what is
queued (for up to 10 seconds) and keeps the rest in the store for the next run.

## Users, requests and privacy

```dart
await reporter.setUser('user-7f3a');
await reporter.recordError(
  StateError('order not found'),
  StackTrace.current,
  httpRequest: HttpRequestContext(method: 'GET', url: Uri.parse('/orders/42'), responseStatusCode: 404),
);
await reporter.setCollectionEnabled(false);
```

- No user is sent until `setUser`; the console shows it to everyone with access to the project, so send an
  opaque id. A relay of yours can set the user from the verified ID token instead.
- The request's URL and referrer are sent without their query, fragment and user info, which often hold tokens,
  whatever set them (`recordError`, `beforeSend`, or a queue saved by an older version). A URL still longer than
  2,048 characters is left out, since a URL cannot be cut safely.
- `beforeSend` sees each report before it is queued and can change it (`copyWith`, `withoutUser()`,
  `withoutHttpRequest()`) or drop it by returning null: remove e-mail addresses or file paths (`file:///Users/...`)
  from messages.
- `setCollectionEnabled(false)` stops recording, drops the queue and is saved. An app that must not report
  without consent passes `options: ErrorReporterOptions(collectionEnabledByDefault: false)` and turns collection
  on after consent; if the saved
  state cannot be read, the reporter starts with the default.

```dart
final ErrorReporter scrubbing = ErrorReporter(
  app,
  service: 'notes-desktop',
  transport: ErrorReportingTransport.directWithApiKey(app.options.apiKey),
  beforeSend: (ErrorEvent event) => event.copyWith(
    message: event.message.replaceAll(RegExp(r'[\w.+-]+@[\w-]+\.[\w.]+'), '<email>'),
  ),
);
```

## How it behaves

- Reports are queued (at most 100; the oldest go first; none older than 30 days) and sent one at a time, two
  seconds after they are recorded, on `flush()` and `close()`, or at once when fatal.
- A rate limit keeps a loop of errors from using up the project's quota: 30 reports a minute, and 5 a minute of
  the same error at the same place. The next report of a kind says how many like it were dropped.
- Error Reporting titles a group with the top frame of the trace and groups by the top frames as sent. So the
  frames of `dart:` and `package:flutter` above the first frame of your code are left out (the header says
  `[2 library frames omitted above]`), and the console titles and groups the error by your code. The order of
  the frames is kept, and a trace of library frames only is sent whole. Add the libraries your app builds on,
  or keep every frame:

  ```dart
  final ErrorReporter reporter = ErrorReporter(
    app,
    service: 'notes-desktop',
    transport: ErrorReportingTransport.directWithApiKey(app.options.apiKey),
    options: const ErrorReporterOptions(
      libraryFramePrefixes: <String>{...defaultLibraryFramePrefixes, 'package:bloc/'},
      // or `<String>{}` to send every frame
    ),
  );
  ```

- Network errors, 408, 429 and 5xx are retried with backoff (never sooner than `Retry-After`); a report that
  fails ten times in a row is dropped. Through a relay, 401 and 403 pause the queue for five minutes. Other
  refusals drop the report. Problems go to `onDiagnostic` as a `ReporterDiagnostic` (a kind and a line of text;
  by default `dart:developer`'s `log`); the reporter never throws into your code.
- `ErrorReporterOptions` holds the limits above, the message format, the default of the collection switch and
  the send delay.
- Each recorded report saves the queue to the store. With a file store, a loop that awaits one `recordError`
  after another writes the file once per report; record in bulk without awaiting each call.
- `ErrorReportingTransport` is an interface: implement `send(event, context)` to deliver reports elsewhere or to
  fake delivery in a test, answering `Delivered`, `RetryLater`, `Dropped` or `Cancelled`.
  `context.reportedErrorEvent(event)` gives the `ReportedErrorEvent` JSON to send, and `context.wanted` says
  whether the reporter still wants the event. Only the built-in `structuredLog` transport makes `recordError` wait
  for the write.

## Limits

- Dart errors only: no native crashes, no ANRs.
- Error Reporting parses no Dart stack traces. The frames are rewritten into the V8 format
  (`MessageFormat.v8`, the default) or sent as Dart prints them with a `reportLocation` (`MessageFormat.dart`).
  A run of `tool/error_reporting_probe.dart` (docs/error_reporting_spec.md, section 11.1) showed that the
  console parses the V8 format and groups it by error type and top frames, while the Dart format is shown as
  text. A `reportLocation` changes neither the group nor the title of a parsed trace. A fatal and a non-fatal
  copy of one error share a group; the `[fatal]` in the header tells them apart.
- No symbolication of obfuscated builds: build without `--obfuscate` when readable reports matter.
- On the web in a release build, `dart2js` shortens type names: pass `typeName:` to `recordError` for errors
  you record yourself, and expect the top frame of many errors to be the throw helper of `dart2js`.
- One reporter per store: two processes on one file, or two browser tabs on one `localStorage` key, overwrite
  each other's queue and switch.
- The API is `v1beta1`, and Error Reporting keeps 30 days.
