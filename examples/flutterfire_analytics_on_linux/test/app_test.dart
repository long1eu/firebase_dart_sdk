// The app against a MockClient that answers as /g/collect does: what the
// official firebase_analytics calls put on the wire. Nothing leaves the
// process.

import 'package:firebase_analytics_dart_platform/firebase_analytics_dart_platform.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutterfire_analytics_on_linux/example_events.dart';
import 'package:flutterfire_analytics_on_linux/example_run.dart';
import 'package:flutterfire_analytics_on_linux/main.dart';
import 'package:flutterfire_analytics_on_linux/recording_client.dart';
import 'package:flutterfire_analytics_on_linux/settings.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  testWidgets('sends the example events with the run id over gtag', (
    WidgetTester tester,
  ) async {
    final List<http.Request> requests = <http.Request>[];
    const Settings settings = Settings(
      measurementId: 'G-TEST12345',
      runId: 'test-run-1',
    );
    final ExampleRun run = (await tester.runAsync(
      () => ExampleRun.start(
        settings: settings,
        client: RecordingClient(
          MockClient((http.Request request) async {
            requests.add(request);
            return http.Response('', 204);
          }),
        ),
        store: AnalyticsStore.memory(),
        useDartCore: true,
      ),
    ))!;
    await tester.pumpWidget(AnalyticsOnLinuxApp(run: run));
    expect(find.text('Sending...'), findsOneWidget);

    await tester.runAsync(run.send);
    await tester.pump();

    expect(run.error, isNull);
    expect(run.warnings.value, isEmpty);
    expect(run.status.value, RunStatus.sent);
    expect(find.text('Sent: every request accepted'), findsOneWidget);
    expect(find.textContaining('POST '), findsWidgets);

    // The wire: gtag's endpoint, the stream, no secret.
    expect(requests, isNotEmpty);
    for (final http.Request r in requests) {
      expect(r.url.path, '/g/collect');
      expect(r.url.queryParameters['tid'], 'G-TEST12345');
      expect(r.url.queryParameters, isNot(contains('api_secret')));
    }
    final List<SentEvent> events = run.sentEvents;
    expect(events.map((SentEvent e) => e.name), exampleEventNames);
    for (final SentEvent e in events) {
      expect(e.parameters['run_id'], 'test-run-1', reason: e.name);
    }
    expect(events.first.userProperties[runUserProperty], 'test-run-1');
    expect(events.first.parameters['_fv'], '1');
    expect(events.first.parameters['_ss'], '1');
    expect(events.first.parameters['page_title'], 'linux_example_home');
    expect(
      events.first.parameters['page_location'],
      endsWith('/linux_example_home'),
    );
    expect(events[2].parameters['method'], 'linux_example');
    final SentEvent debug = events.singleWhere(
      (SentEvent e) => e.name == 'linux_example_debug',
    );
    expect(debug.parameters['debug_mode'], 'true');
    expect(
      events
          .where((SentEvent e) => e.name != 'linux_example_debug')
          .map((SentEvent e) => e.parameters['debug_mode']),
      everyElement(isNull),
    );

    final Map<String, Object?> report = run.report();
    expect(report['succeeded'], isTrue);
    expect(report.toString(), isNot(contains('cid')));
    expect(await tester.runAsync(run.finish), 0);
    await tester.pumpWidget(const SizedBox());
  });

  group('Settings.parse', () {
    test('reads the arguments', () {
      final Settings s = Settings.parse(<String>[
        '--measurement-id=G-ABC123',
        '--run-id=gh-1-a1',
        '--exit-when-done',
        '--report=/tmp/r.json',
      ]);
      expect(s.measurementId, 'G-ABC123');
      expect(s.runId, 'gh-1-a1');
      expect(s.exitWhenDone, isTrue);
      expect(s.reportPath, '/tmp/r.json');
    });

    test('makes a run id when none is given', () {
      final Settings s = Settings.parse(<String>['--measurement-id=G-ABC123']);
      expect(s.runId, matches(RegExp(r'^local-[a-z0-9]{6}$')));
      expect(s.exitWhenDone, isFalse);
    });

    test('refuses a missing stream, an unknown argument, a long run id', () {
      expect(() => Settings.parse(const <String>[]), throwsArgumentError);
      expect(
        () => Settings.parse(<String>['--measurement-id=G-A1B2', '--nope']),
        throwsArgumentError,
      );
      expect(
        () => Settings.parse(<String>[
          '--measurement-id=G-A1B2',
          '--run-id=${'x' * 37}',
        ]),
        throwsArgumentError,
      );
    });
  });

  test('decodeGtagEvents reads one event per line', () {
    final List<SentEvent> events = decodeGtagEvents(
      'en=a&_fv=1&ep.x=1%202&up.p=q\r\nen=b&epn.n=3',
    );
    expect(events.map((SentEvent e) => e.name), <String>['a', 'b']);
    expect(events[0].parameters, <String, String>{'_fv': '1', 'x': '1 2'});
    expect(events[0].userProperties, <String, String>{'p': 'q'});
    expect(events[1].parameters, <String, String>{'n': '3'});
  });
}
