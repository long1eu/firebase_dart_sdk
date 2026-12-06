// The app against a MockClient that answers as Installations, Remote Config
// (with an experiment) and /g/collect do. Nothing leaves the process.

import 'dart:convert';
import 'dart:math';

import 'package:firebase_analytics_dart_platform/firebase_analytics_dart_platform.dart';
import 'package:firebase_remote_config_dart_platform/firebase_remote_config_dart_platform.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutterfire_ab_testing_on_linux/ab_run.dart';
import 'package:flutterfire_ab_testing_on_linux/main.dart';
import 'package:flutterfire_ab_testing_on_linux/recording_client.dart';
import 'package:flutterfire_ab_testing_on_linux/settings.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const Map<String, String> _defines = <String, String>{
  'API_KEY': 'AIzaSyDart00000000000000000000000000000',
  'APP_ID': '1:1234567890:web:0123456789abcdef',
  'PROJECT_ID': 'demo-abt',
  'SENDER_ID': '1234567890',
  'MEASUREMENT_ID': 'G-TEST12345',
};

void main() {
  testWidgets('takes part in the experiment: the variant from the server, '
      'the experiment and the FID on the wire', (WidgetTester tester) async {
    final List<http.Request> requests = <http.Request>[];
    String? fid;
    final MockClient backend = MockClient((http.Request request) async {
      requests.add(request);
      final Uri url = request.url;
      if (url.host == 'firebaseinstallations.googleapis.com') {
        final Map<String, Object?> token = <String, Object?>{
          'token': 'auth-token',
          'expiresIn': '604800s',
        };
        if (url.pathSegments.last == 'installations') {
          fid =
              (jsonDecode(request.body) as Map<String, Object?>)['fid']
                  as String?;
          return http.Response(
            jsonEncode(<String, Object?>{
              'fid': fid,
              'refreshToken': 'refresh-token',
              'authToken': token,
            }),
            200,
            headers: <String, String>{'content-type': 'application/json'},
          );
        }
        return http.Response(jsonEncode(token), 200);
      }
      if (url.host == 'firebaseremoteconfig.googleapis.com') {
        final Map<String, Object?> body =
            jsonDecode(request.body) as Map<String, Object?>;
        expect(body['custom_signals'], <String, Object?>{demoSignal: '1'});
        expect(body['app_id'], _defines['APP_ID']);
        return http.Response(
          jsonEncode(<String, Object?>{
            'entries': <String, String>{
              variantParameter: 'variant_a',
              goalRateParameter: '0.7',
            },
            'experimentDescriptions': <Object?>[
              <String, Object?>{'experimentId': '_exp_42', 'variantId': '1'},
            ],
            'state': 'UPDATE',
            'templateVersion': '3',
          }),
          200,
          headers: <String, String>{
            'content-type': 'application/json',
            'etag': 'etag-3',
          },
        );
      }
      if (url.path == '/g/collect') {
        return http.Response('', 204);
      }
      return http.Response('not found', 404);
    });
    final Settings settings = Settings.parse(<String>[
      '--run-id=test-run-1',
    ], defines: _defines);

    final AbRun run = (await tester.runAsync(
      () => AbRun.start(
        settings: settings,
        client: RecordingClient(backend),
        analyticsStore: AnalyticsStore.memory(),
        remoteConfigStore: MemoryKeyValueStore(),
        useDartCore: true,
        // The first draw, 0.0..., is below 0.7: the goal is logged.
        random: _FixedRandom(0.1),
      ),
    ))!;
    await tester.pumpWidget(AbTestingOnLinuxApp(run: run));
    expect(find.text('Running...'), findsOneWidget);

    await tester.runAsync(run.run);
    await tester.pump();

    expect(run.error, isNull);
    expect(run.warnings.value, isEmpty);
    expect(run.activated, isTrue);
    expect(run.variant, 'variant_a');
    expect(run.variantSource, 'valueRemote');
    expect(run.goalRate, 0.7);
    expect(run.goalLogged, isTrue);
    expect(run.connector!.experiments, <String, String?>{
      'firebase_exp_42': '1',
    });
    expect(run.status.value, RunStatus.done);
    expect(find.text('Variant: variant_a (valueRemote)'), findsOneWidget);

    // The wire: gtag's endpoint, the stream, the FID of the Remote Config
    // fetch as _fid, ep.origin=firebase, and the experiment as a user property.
    final List<http.Request> collect = <http.Request>[
      for (final http.Request r in requests)
        if (r.url.path == '/g/collect') r,
    ];
    expect(collect, isNotEmpty);
    expect(fid, isNotNull);
    for (final http.Request r in collect) {
      expect(r.url.queryParameters['tid'], 'G-TEST12345');
      expect(r.url.queryParameters['_fid'], fid);
    }
    final List<SentEvent> events = run.sentEvents;
    expect(events.map((SentEvent e) => e.name), <String>[
      startEvent,
      experimentStateEvent,
      variantEvent,
      goalEvent,
    ]);
    for (final SentEvent e in events) {
      expect(e.parameters['run_id'], 'test-run-1', reason: e.name);
      expect(e.parameters['origin'], 'firebase', reason: e.name);
    }
    expect(events[2].parameters['variant'], 'variant_a');
    expect(run.experimentPropertiesSent, <String, String>{
      'firebase_exp_42': '1',
    });
    expect(run.fidSentEverywhere, isTrue);

    final Map<String, Object?> report = run.report();
    expect(report['succeeded'], isTrue);
    expect(report['variant'], 'variant_a');
    expect(report['experimentsReceived'], <String, String?>{
      'firebase_exp_42': '1',
    });
    final String text = jsonEncode(report);
    expect(text, isNot(contains(fid!)));
    expect(text, isNot(contains('cid')));
    expect(text, isNot(contains('AIzaSyDart00000000000000000000000000000')));
    expect(await tester.runAsync(run.finish), 0);
    await tester.pumpWidget(const SizedBox());
  });

  group('Settings.parse', () {
    test('reads the defines and the arguments', () {
      final Settings s = Settings.parse(<String>[
        '--run-id=mbp-1-i1',
        '--exit-when-done',
        '--report=/tmp/r.json',
        '--debug-mode',
      ], defines: _defines);
      expect(s.appId, _defines['APP_ID']);
      expect(s.measurementId, 'G-TEST12345');
      expect(s.runId, 'mbp-1-i1');
      expect(s.exitWhenDone, isTrue);
      expect(s.debugMode, isTrue);
      expect(s.reportPath, '/tmp/r.json');
    });

    test('makes a run id when none is given', () {
      final Settings s = Settings.parse(const <String>[], defines: _defines);
      expect(s.runId, matches(RegExp(r'^local-[a-z0-9]{6}$')));
      expect(s.exitWhenDone, isFalse);
    });

    test('refuses missing options, an unknown argument, a long run id', () {
      expect(
        () =>
            Settings.parse(const <String>[], defines: const <String, String>{}),
        throwsArgumentError,
      );
      expect(
        () => Settings.parse(<String>['--nope'], defines: _defines),
        throwsArgumentError,
      );
      expect(
        () =>
            Settings.parse(<String>['--run-id=${'x' * 37}'], defines: _defines),
        throwsArgumentError,
      );
    });
  });

  test('decodeGtagEvents reads one event from the query, several from the '
      'body', () {
    expect(
      decodeGtagEvents(<String, String>{
        'en': 'a',
        'ep.x': '1',
        'up.firebase_exp_abt_1': '0',
      }, '').single.userProperties,
      <String, String>{'firebase_exp_abt_1': '0'},
    );
    expect(
      decodeGtagEvents(
        const <String, String>{},
        'en=a&epn.n=2\r\nen=b',
      ).map((SentEvent e) => e.name),
      <String>['a', 'b'],
    );
  });
}

/// A [Random] whose doubles are all [value].
class _FixedRandom implements Random {
  _FixedRandom(this.value);

  final double value;

  @override
  double nextDouble() => value;

  @override
  bool nextBool() => false;

  @override
  int nextInt(int max) => 0;
}
