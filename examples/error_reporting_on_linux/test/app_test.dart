// The app against a MockClient that answers as Error Reporting does: which reports each button sends. Nothing leaves the
// process.

import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:error_reporting_on_linux/main.dart';
import 'package:error_reporting_on_linux/reporting.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_error_reporting_dart/firebase_error_reporting_dart.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

int _apps = 0;

FirebaseApp _app() => FirebaseApp.withOptions(
  const FirebaseOptions(
    apiKey: 'unused',
    appId: '1:0:linux:error-reporting-on-linux',
    projectId: 'demo-project',
  ),
  name: 'test-${_apps++}',
);

final Uri _endpoint = Uri.parse(
  'https://clouderrorreporting.googleapis.com/v1beta1/projects/demo-project/events:report?key=unused',
);

/// The app on a reporter whose requests go to [requests]. The reporter is made outside the fake clock of the
/// widget test, so its timers and requests run on the real one.
Future<ErrorReporter> _start(
  WidgetTester tester,
  List<http.Request> requests,
) async {
  final ErrorReporter reporter = (await tester.runAsync(
    () async => createReporter(
      app: _app(),
      version: '1.0.0',
      httpClient: MockClient((http.Request request) async {
        requests.add(request);
        return http.Response('{}', 200);
      }),
    ),
  ))!;
  await tester.pumpWidget(ErrorReportingApp(reporter: reporter));
  return reporter;
}

/// Lets work started on either clock finish: the page's handlers run on the fake one, the reporter's timers and
/// requests on the real one.
Future<void> _settle(WidgetTester tester) async {
  for (int i = 0; i < 10; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
  }
}

/// Waits for [future], which may need work on both clocks.
Future<void> _until(WidgetTester tester, Future<void> future) async {
  bool done = false;
  unawaited(future.whenComplete(() => done = true));
  for (int i = 0; i < 200 && !done; i++) {
    await _settle(tester);
  }
  expect(done, isTrue, reason: 'did not complete');
  await future;
}

/// Sends the queue, then ends the reporter and the page, so no timer outlives the test.
Future<void> _sendAndEnd(WidgetTester tester, ErrorReporter reporter) async {
  await _until(tester, reporter.flush());
  await _until(tester, reporter.close());
  await tester.pumpWidget(const SizedBox());
}

Map<String, Object?> _body(http.Request request) =>
    jsonDecode(request.body) as Map<String, Object?>;

void main() {
  testWidgets('a handled error goes to Error Reporting, with its reason', (
    WidgetTester tester,
  ) async {
    final List<http.Request> requests = <http.Request>[];
    final ErrorReporter reporter = await _start(tester, requests);
    await tester.tap(find.byKey(const Key('handled')));
    await _settle(tester);
    await _sendAndEnd(tester, reporter);

    final http.Request sent = requests.single;
    expect(sent.method, 'POST');
    expect(sent.url, _endpoint);
    final Map<String, Object?> body = _body(sent);
    expect(body['serviceContext'], <String, Object?>{
      'service': reportingService,
      'version': '1.0.0',
    });
    final String message = body['message']! as String;
    expect(message, startsWith('FormatException: '));
    expect(message, contains('(while reading the settings)'));
    // The V8 format, starting at the app's own frame.
    expect(
      message.split('\n')[1],
      startsWith('    at _HomePageState._recordHandled'),
    );
  });

  testWidgets('a fatal error is sent at once, marked [fatal]', (
    WidgetTester tester,
  ) async {
    final List<http.Request> requests = <http.Request>[];
    final ErrorReporter reporter = await _start(tester, requests);
    await tester.tap(find.byKey(const Key('fatal')));
    await _settle(tester);
    expect(requests, hasLength(1));
    expect(
      _body(requests.single)['message'],
      startsWith('StateError: [fatal] Bad state: the database is corrupt'),
    );
    await _sendAndEnd(tester, reporter);
  });

  testWidgets('the hooks report an error in a button and a future nobody awaits', (
    WidgetTester tester,
  ) async {
    final List<http.Request> requests = <http.Request>[];
    final ErrorReporter reporter = await _start(tester, requests);
    final FlutterExceptionHandler? flutterOnError = FlutterError.onError;
    final ErrorCallback? platformOnError = PlatformDispatcher.instance.onError;
    // presentError prints the error; the test only checks that it was reported.
    final DebugPrintCallback print = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {};
    try {
      installErrorHooks(reporter);
      await tester.tap(find.byKey(const Key('callback')));
      // The hook of the future is PlatformDispatcher.onError, which a widget test does not call by itself.
      PlatformDispatcher.instance.onError!(
        const FormatException('from a future nobody awaits'),
        StackTrace.current,
      );
      await _settle(tester);
    } finally {
      FlutterError.onError = flutterOnError;
      PlatformDispatcher.instance.onError = platformOnError;
      debugPrint = print;
    }
    await _sendAndEnd(tester, reporter);

    final List<String> messages = <String>[
      for (final http.Request r in requests) _body(r)['message']! as String,
    ];
    expect(messages, hasLength(2));
    expect(
      messages,
      contains(startsWith('StateError: Bad state: the note list is empty')),
    );
    expect(
      messages,
      contains(startsWith('FormatException: from a future nobody awaits')),
    );
    // A framework error carries Flutter's description of where it happened as the reason.
    expect(
      messages
          .firstWhere((String m) => m.startsWith('StateError'))
          .split('\n')
          .first,
      contains('(while handling a gesture)'),
    );
  });

  testWidgets('with reporting off, nothing is recorded or sent', (
    WidgetTester tester,
  ) async {
    final List<http.Request> requests = <http.Request>[];
    final ErrorReporter reporter = await _start(tester, requests);
    await tester.tap(find.byKey(const Key('collect')));
    await _settle(tester);
    await tester.pump();
    expect(reporter.isCollectionEnabled, isFalse);
    expect(
      tester.widget<SwitchListTile>(find.byKey(const Key('collect'))).value,
      isFalse,
    );
    await tester.tap(find.byKey(const Key('handled')));
    await _settle(tester);
    expect(reporter.pendingCount, 0);
    await _sendAndEnd(tester, reporter);
    expect(requests, isEmpty);
  });
}
