// Case X1 of tool/error_reporting_probe.md (at the root of the repository): A6's error, recorded by an
// ErrorReporter on ErrorReportingTransport.structuredLog, so the line is the one the transport writes. It prints the
// line and two ways to have a logging agent pass it to Error Reporting, and sends nothing.
//
//   cd firebase_error_reporting/firebase_error_reporting_dart
//   ER_PROJECT_ID=my-project dart run tool/probe_structured_line.dart

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_error_reporting_dart/firebase_error_reporting_dart.dart';

/// The service of the probe's events.
const String _service = 'error-reporting-probe';

/// A6's frames: the app frames of the probe, as Dart prints them.
const String _a6Stack = '''
#0      NoteRepository.load (package:probe_notes/src/repository.dart:42:7)
#1      NoteListModel.refresh (package:probe_notes/src/model.dart:88:12)
#2      NoteListPage.initState.<fn> (package:probe_notes/src/page.dart:31:5)
#3      main (package:probe_notes/main.dart:12:3)
''';

Future<void> main() async {
  final Random random = Random.secure();
  final String tag = List<String>.generate(
    6,
    (_) => 'abcdefghjkmnpqrstuvwxyz23456789'[random.nextInt(31)],
  ).join();
  final String projectId =
      Platform.environment['ER_PROJECT_ID'] ?? 'demo-project';
  final StringBuffer out = StringBuffer();
  final ErrorReporter reporter = ErrorReporter(
    FirebaseApp.withOptions(
      FirebaseOptions(
        apiKey: 'unused',
        appId: '1:0:dart:probe',
        projectId: projectId,
      ),
    ),
    service: _service,
    version: tag,
    transport: ErrorReportingTransport.structuredLog(sink: out),
    onDiagnostic: (ReporterDiagnostic d) => stderr.writeln(d.message),
  );
  await reporter.recordError(
    StateError('no element [probe $tag X1]'),
    StackTrace.fromString(_a6Stack),
  );
  await reporter.close();
  final String line = out.toString().trim();
  final String encoded = base64.encode(utf8.encode(line));
  stdout.writeln('''
Case X1, run tag $tag: A6's error, written by ErrorReportingTransport.structuredLog.

$line

Error Reporting takes such a line only from a logging agent that reads standard
output. Two ways to check it, both run by you in your project:

1. As on a server (the agent parses the special fields): a Cloud Run job that
   prints the line, then deleted.

   gcloud run jobs deploy er-probe-x1 --project "\$ER_PROJECT_ID" --region europe-west1 \\
     --image docker.io/library/busybox --command sh \\
     --args=-c,"echo $encoded | base64 -d"
   gcloud run jobs execute er-probe-x1 --project "\$ER_PROJECT_ID" --region europe-west1 --wait
   gcloud run jobs delete er-probe-x1 --project "\$ER_PROJECT_ID" --region europe-west1 --quiet

2. Quicker, without a deploy (the line becomes the jsonPayload as it is, so the
   special fields are not parsed; it checks the @type only):

   gcloud logging write error-reporting-probe --project "\$ER_PROJECT_ID" \\
     --payload-type=json --severity=ERROR '$line'

Expected: X1 in A6's group (with D1 and H1), titled with NoteRepository.load,
its trace shown as frames. Filter Error Reporting by the service $_service and
the version $tag.''');
}
