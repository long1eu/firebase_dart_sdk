// The app as it runs on Linux, against a stand-in relay on 127.0.0.1 that records what it receives and answers
// 200. Nothing goes to Google.
//
//   flutter test integration_test -d linux

import 'dart:convert';
import 'dart:io';

import 'package:error_reporting_on_linux/main.dart';
import 'package:error_reporting_on_linux/reporting.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_error_reporting_dart/firebase_error_reporting_dart.dart';
import 'package:firebase_error_reporting_dart/io.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late HttpServer relay;
  late List<Map<String, Object?>> received;
  late Directory queue;

  setUp(() async {
    received = <Map<String, Object?>>[];
    relay = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    relay.listen((HttpRequest request) async {
      final String body = await utf8.decodeStream(request);
      if (request.method == 'POST' && request.uri.path == '/errors') {
        received.add(jsonDecode(body) as Map<String, Object?>);
      }
      request.response.statusCode = 200;
      await request.response.close();
    });
    queue = await Directory.systemTemp.createTemp('error_reporting_on_linux');
  });

  tearDown(() async {
    await relay.close(force: true);
    await queue.delete(recursive: true);
  });

  testWidgets(
    'reports from each button reach the relay, and the queue is kept on disk',
    (WidgetTester tester) async {
      final ErrorReporter reporter = createReporter(
        app: FirebaseApp.withOptions(
          const FirebaseOptions(
            apiKey: 'unused',
            appId: '1:0:linux:error-reporting-on-linux',
            projectId: 'demo-project',
          ),
          name: 'integration',
        ),
        relay: Uri.parse('http://127.0.0.1:${relay.port}/errors'),
        version: '1.0.0',
        store: FileErrorReportingStore(queue),
      );
      final FlutterExceptionHandler? flutterOnError = FlutterError.onError;
      installErrorHooks(reporter);
      await tester.pumpWidget(ErrorReportingApp(reporter: reporter));

      await tester.tap(find.byKey(const Key('handled')));
      await tester.tap(find.byKey(const Key('callback')));
      // Not 'unawaited': in a test, an error nobody awaits fails the test (its zone catches it) before it reaches
      // PlatformDispatcher.onError. test/app_test.dart checks that hook.
      await tester.pump(const Duration(milliseconds: 100));
      // Waiting for the send delay, so the reports are in the file.
      expect(reporter.pendingCount, greaterThan(0));
      expect(
        File('${queue.path}/firebase_error_reporting.json').existsSync(),
        isTrue,
      );
      await tester.tap(find.byKey(const Key('send')));
      for (int i = 0; i < 100 && received.length < 2; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      FlutterError.onError = flutterOnError;

      final List<String> headers = <String>[
        for (final Map<String, Object?> report in received)
          (report['message']! as String).split('\n').first,
      ];
      expect(headers, hasLength(2));
      expect(headers, contains(startsWith('FormatException: ')));
      expect(
        headers,
        contains(startsWith('StateError: Bad state: the note list is empty')),
      );
      for (final Map<String, Object?> report in received) {
        expect(report['serviceContext'], <String, Object?>{
          'service': reportingService,
          'version': '1.0.0',
        });
      }
      expect(reporter.pendingCount, 0);
      await reporter.close();
    },
  );
}
