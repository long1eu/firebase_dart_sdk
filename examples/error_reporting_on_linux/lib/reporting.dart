import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_error_reporting_dart/firebase_error_reporting_dart.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// The name the window and the page show. The app runs on Linux and Windows.
const String appTitle = 'Error Reporting on the desktop';

/// The `serviceContext.service` of the reports.
const String reportingService = 'error-reporting-on-linux';

/// What the reporter said, newest last, for the page to show. It never holds a credential.
final ValueNotifier<List<String>> diagnostics = ValueNotifier<List<String>>(
  const <String>[],
);

/// Creates the reporter of the app: reports go to Error Reporting with the API key of [app]'s options, the queue
/// is kept in [store].
///
/// [httpClient] is for tests.
ErrorReporter createReporter({
  required FirebaseApp app,
  required String version,
  ErrorReportingStore? store,
  http.Client? httpClient,
}) => ErrorReporter(
  app,
  service: reportingService,
  // The release, not a build number: Error Reporting keeps at most 10,000 pairs of a version and a group.
  version: version,
  transport: ErrorReportingTransport.directWithApiKey(app.options.apiKey),
  store: store,
  httpClient: httpClient,
  onDiagnostic: (ReporterDiagnostic diagnostic) {
    final String line = diagnostic.message;
    debugPrint('error reporting: $line');
    diagnostics.value = <String>[...diagnostics.value.take(49), line];
  },
);

/// Sends the errors Flutter catches to [reporter]: errors of the framework (a build, a layout, a gesture
/// callback) and errors nobody handles (a future nobody awaits).
///
/// Crashlytics' guide marks both fatal. This app keeps running after them, so they are not: `fatal: true` would
/// send the report at once and put `[fatal]` in its header, which is for an error that ends the program.
void installErrorHooks(ErrorReporter reporter) {
  FlutterError.onError = (FlutterErrorDetails details) {
    FlutterError.presentError(details);
    reporter.recordError(
      details.exception,
      details.stack,
      reason: details.context?.toDescription(),
    );
  };
  PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
    reporter.recordError(error, stack);
    return true;
  };
}
