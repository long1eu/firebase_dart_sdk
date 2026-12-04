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

// README.md#report-from-an-app-with-its-firebase-api-key/1
Future<void> readme_report_from_an_app_with_its_firebase_api_key_1() async {
  final ErrorReporter reporter = ErrorReporter(
    app,
    service: 'notes-desktop',
    version: '1.4.0',
    transport: ErrorReportingTransport.directWithApiKey(app.options.apiKey),
    store: FileErrorReportingStore(Directory.systemTemp),
  );
}

// README.md#report-from-a-server-or-a-tool-directly/1
Future<void> readme_report_from_a_server_or_a_tool_directly_1() async {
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

// README.md#report-from-a-server-on-google-cloud-structured-logs/1
Future<void> readme_report_from_a_server_on_google_cloud_structured_logs_1() async {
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

// README.md#capture-errors/1
Future<void> readme_capture_errors_1() async {
  await reporter.runGuarded(() async {
    // The program: errors that escape it, and errors of work it starts and nobody awaits, are reported.
  });
}

// README.md#capture-errors/2
Future<void> readme_capture_errors_2() async {
  try {
    await File('notes.json').readAsString();
  } on FileSystemException catch (error, stack) {
    await reporter.recordError(error, stack, reason: 'while loading the notes');
  }
}

// README.md#users-requests-and-privacy/1
Future<void> readme_users_requests_and_privacy_1() async {
  await reporter.setUser('user-7f3a');
  await reporter.recordError(
    StateError('order not found'),
    StackTrace.current,
    httpRequest: HttpRequestContext(method: 'GET', url: Uri.parse('/orders/42'), responseStatusCode: 404),
  );
  await reporter.setCollectionEnabled(false);
}

// README.md#users-requests-and-privacy/2
Future<void> readme_users_requests_and_privacy_2() async {
  final ErrorReporter scrubbing = ErrorReporter(
    app,
    service: 'notes-desktop',
    transport: ErrorReportingTransport.directWithApiKey(app.options.apiKey),
    beforeSend: (ErrorEvent event) => event.copyWith(
      message: event.message.replaceAll(RegExp(r'[\w.+-]+@[\w-]+\.[\w.]+'), '<email>'),
    ),
  );
}

// README.md#how-it-behaves/1
Future<void> readme_how_it_behaves_1() async {
    final ErrorReporter reporter = ErrorReporter(
      app,
      service: 'notes-desktop',
      transport: ErrorReportingTransport.directWithApiKey(app.options.apiKey),
      options: const ErrorReporterOptions(
        libraryFramePrefixes: <String>{...defaultLibraryFramePrefixes, 'package:bloc/'},
        // or `<String>{}` to send every frame
      ),
    );
}
