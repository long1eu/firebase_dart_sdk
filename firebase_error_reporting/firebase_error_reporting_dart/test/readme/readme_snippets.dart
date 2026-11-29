// GENERATED from README.md by test/readme_snippets_test.dart. Do not edit: change the README and
// regenerate (see that file).
//
// This file is only analyzed, never run.

// ignore_for_file: type=lint, unused_local_variable, unused_import
// ignore_for_file: unused_element

import 'dart:convert';
import 'dart:io';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:firebase_error_reporting_dart/firebase_error_reporting_dart.dart';
import 'package:firebase_error_reporting_dart/io.dart';

late FirebaseApp app;
late ErrorReporter reporter;

// README.md:47
Future<void> readmeLine47() async {
  final ErrorReporter reporter = ErrorReporter(
    app,
    service: 'notes-desktop',
    version: '1.4.0',
    transport: ErrorReportingTransport.relay(Uri.parse('https://relay.example.com/errors')),
    store: FileErrorReportingStore(Directory.systemTemp),
  );
}

// README.md:69
Future<void> readmeLine69() async {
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
}

// README.md:98
Future<void> readmeLine98() async {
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
}

// README.md:152
Future<void> readmeLine152() async {
  await reporter.runGuarded(() async {
    // The program: errors that escape it, and errors of work it starts and nobody awaits, are reported.
  });
}

// README.md:158
Future<void> readmeLine158() async {
  try {
    await File('notes.json').readAsString();
  } on FileSystemException catch (error, stack) {
    await reporter.recordError(error, stack, reason: 'while loading the notes');
  }
}

// README.md:185
Future<void> readmeLine185() async {
  await reporter.setUser('user-7f3a');
  await reporter.recordError(
    StateError('order not found'),
    StackTrace.current,
    httpRequest: HttpRequestContext(method: 'GET', url: Uri.parse('/orders/42'), responseStatusCode: 404),
  );
  await reporter.setCollectionEnabled(false);
}

// README.md:208
Future<void> readmeLine208() async {
  final ErrorReporter scrubbing = ErrorReporter(
    app,
    service: 'notes-desktop',
    transport: ErrorReportingTransport.relay(Uri.parse('https://relay.example.com/errors')),
    beforeSend: (ErrorEvent event) => event.copyWith(
      message: event.message.replaceAll(RegExp(r'[\w.+-]+@[\w-]+\.[\w.]+'), '<email>'),
    ),
  );
}

// README.md:231
Future<void> readmeLine231() async {
    final ErrorReporter reporter = ErrorReporter(
      app,
      service: 'notes-desktop',
      transport: ErrorReportingTransport.relay(Uri.parse('https://relay.example.com/errors')),
      options: const ErrorReporterOptions(
        libraryFramePrefixes: <String>{...defaultLibraryFramePrefixes, 'package:bloc/'},
        // or `<String>{}` to send every frame
      ),
    );
}
