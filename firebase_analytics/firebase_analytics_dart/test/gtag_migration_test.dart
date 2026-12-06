// Stores written by earlier versions, and stored fields that cannot be trusted, read by the gtag transport
// and by the Measurement Protocol transports.
//
// An earlier version (before the gtag transport) stored a queued event without `s` (its session facts) and
// without `x.a` (its ad_storage consent), and with a bool parameter as 1 or 0. Its state had no
// `sessionCount` and no `engagement`. The Measurement Protocol bodies expected below are what that version
// sent for the same store, byte for byte.
//
// The queue of an earlier version (the key `queue`) is not sent: its events do not say under which client
// id they were logged. The same fields can still be missing or malformed in an event of this version's
// queue, which names its client id (`ci`); those are read as before.
import 'dart:convert';
import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_analytics_dart/firebase_analytics_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

int _appCount = 0;

const String _measurementId = 'G-TEST000000';
const String _clientId = '1000000001.1700000000';

final DateTime _start = DateTime.utc(2026, 3, 1, 12);

/// A session that started a minute before the test, and the time of its last event.
final int _sessionId = _start.millisecondsSinceEpoch ~/ 1000 - 60;
final int _lastMicros = _start.microsecondsSinceEpoch - 60000000;

/// The state of an earlier version: a client in a session, ad_storage denied.
String _oldState({String extra = ''}) =>
    '{"v":1,"clientId":"$_clientId","consent":{"adStorage":false},'
    '"sessionId":$_sessionId,"lastEventMicros":$_lastMicros$extra}';

/// One event as an earlier version queued it, with [extra] added to the event.
String _oldEvent({String extra = '', String context = ''}) =>
    '{"n":"level_up","p":{"level":3,"premium":1,"name":"a b",'
    '"items":[{"item_id":"sku","price":2.5,"gift":1}],'
    '"session_id":$_sessionId,"engagement_time_msec":1200},"t":$_lastMicros,'
    '"x":{"u":"user-1","p":{"plan":"pro"},"c":{"ad_user_data":"DENIED"}$context}'
    '$extra}';

/// [_oldEvent] as this version stores it: with the client id it was logged under.
String _ownEvent({String extra = '', String context = ''}) =>
    _oldEvent(extra: ',"ci":"$_clientId"$extra', context: context);

/// What the earlier version sent for [_oldEvent] over a Measurement Protocol transport.
final String _oldBody =
    '{"client_id":"$_clientId","user_id":"user-1",'
    '"user_properties":{"plan":{"value":"pro"}},'
    '"consent":{"ad_user_data":"DENIED"},'
    '"events":[{"name":"level_up","params":{"level":3,"premium":1,"name":"a b",'
    '"items":[{"item_id":"sku","price":2.5,"gift":1}],'
    '"session_id":$_sessionId,"engagement_time_msec":1200},'
    '"timestamp_micros":$_lastMicros}]}';

class _Env {
  _Env(this.fa)
    : app = FirebaseApp.withOptions(
        const FirebaseOptions(
          apiKey: 'key',
          appId: '1:123:dart:abc',
          projectId: 'demo-test',
        ),
        name: 'analytics-migration-${_appCount++}',
      );

  final FakeAsync fa;
  final FirebaseApp app;
  final AnalyticsStore store = AnalyticsStore.memory();
  final List<http.Request> sent = <http.Request>[];
  final List<AnalyticsWarning> warnings = <AnalyticsWarning>[];
  int status = 204;

  String get stateKey => '${app.name}/$_measurementId/state';

  /// The queue as earlier versions stored it.
  String get queueKey => '${app.name}/$_measurementId/queue';

  /// The queue as this version stores it.
  String get currentQueueKey => '${app.name}/$_measurementId/queue2';

  /// Stores [state], [queue] under the key of earlier versions and [current] under the key of this one.
  void put({String? state, String? queue, String? current}) {
    if (state != null) {
      wait(store.write(stateKey, state));
    }
    if (queue != null) {
      wait(store.write(queueKey, queue));
    }
    if (current != null) {
      wait(store.write(currentQueueKey, current));
    }
  }

  FirebaseAnalytics create({AnalyticsTransport? transport, int seed = 7}) =>
      FirebaseAnalytics.test(
        app,
        measurementId: _measurementId,
        transport:
            transport ?? AnalyticsTransport.gtag(measurementId: _measurementId),
        store: store,
        onWarning: warnings.add,
        httpClient: MockClient((http.Request request) async {
          sent.add(request);
          return http.Response('', status);
        }),
        clock: () => _start.add(fa.elapsed),
        random: Random(seed),
      );

  /// The parameters of each event of every request sent, in order.
  List<Map<String, String>> get events => <Map<String, String>>[
    for (final http.Request request in sent)
      if (request.body.isEmpty)
        request.url.queryParameters
      else
        for (final String line in request.body.split('\r\n'))
          <String, String>{
            ...request.url.queryParameters,
            ...Uri.splitQueryString(line),
          },
  ];

  T wait<T>(Future<T> future) {
    bool done = false;
    late T value;
    Object? error;
    StackTrace? stack;
    future.then(
      (T v) {
        value = v;
        done = true;
      },
      onError: (Object e, StackTrace s) {
        error = e;
        stack = s;
        done = true;
      },
    );
    fa.flushMicrotasks();
    if (!done) {
      fail('The future did not complete.');
    }
    if (error != null) {
      Error.throwWithStackTrace(error!, stack!);
    }
    return value;
  }

  /// Sends what is queued and closes.
  void drain(FirebaseAnalytics analytics) {
    wait(analytics.close());
  }
}

void _fakeTest(String name, void Function(_Env env) body) {
  test(name, () {
    fakeAsync((FakeAsync fa) {
      final _Env env = _Env(fa);
      body(env);
      env.wait(env.app.delete());
    });
  });
}

/// What an earlier version leaves of a stored queue when it writes it back: no `s`, no `x.a`, and each
/// bool parameter as 1 or 0 (it normalized parameters on reading).
String _downgradeQueue(String text) {
  final List<Object?> events = jsonDecode(text) as List<Object?>;
  Object? bools(Object? value) => switch (value) {
    true => 1,
    false => 0,
    final List<Object?> list => <Object?>[
      for (final Object? v in list) bools(v),
    ],
    final Map<Object?, Object?> map => <Object?, Object?>{
      for (final MapEntry<Object?, Object?> e in map.entries)
        e.key: bools(e.value),
    },
    _ => value,
  };
  return jsonEncode(<Object?>[
    for (final Object? e in events)
      <String, Object?>{
        for (final MapEntry<String, Object?> entry
            in (e! as Map<String, Object?>).entries)
          if (entry.key != 's')
            entry.key: switch (entry.key) {
              'p' => bools(entry.value),
              'x' => <String, Object?>{
                for (final MapEntry<String, Object?> c
                    in (entry.value! as Map<String, Object?>).entries)
                  if (c.key != 'a') c.key: c.value,
              },
              _ => entry.value,
            },
      },
  ]);
}

/// What an earlier version leaves of a stored state: no `sessionCount` and no `engagement`.
String _downgradeState(String text) {
  final Map<String, Object?> state = jsonDecode(text) as Map<String, Object?>;
  return jsonEncode(<String, Object?>{
    for (final MapEntry<String, Object?> e in state.entries)
      if (e.key != 'sessionCount' && e.key != 'engagement') e.key: e.value,
  });
}

void main() {
  group('the queue of an earlier version', () {
    for (final (String name, AnalyticsTransport transport)
        in <(String, AnalyticsTransport)>[
          ('gtag', AnalyticsTransport.gtag(measurementId: _measurementId)),
          ('direct', AnalyticsTransport.direct(apiSecret: 's')),
          (
            'relay',
            AnalyticsTransport.relay(
              Uri.parse('https://relay.example/collect'),
            ),
          ),
        ]) {
      _fakeTest('over $name: dropped, removed and reported; the next event '
          'goes under the stored client id', (_Env env) {
        env.put(state: _oldState(), queue: '[${_oldEvent()},${_oldEvent()}]');
        final FirebaseAnalytics analytics = env.create(transport: transport);
        expect(env.wait(analytics.queuedEventCount), 0);
        env.fa.elapse(const Duration(seconds: 2));
        expect(env.wait(env.store.read(env.queueKey)), isNull);
        expect(env.wait(env.store.read(env.currentQueueKey)), isNull);
        expect(env.sent, isEmpty);
        expect(
          env.warnings
              .whereType<StoredEventsDropped>()
              .map((StoredEventsDropped w) => w.count)
              .toList(),
          <int>[2],
        );
        env.wait(analytics.logEvent(name: 'next'));
        env.drain(analytics);
        final http.Request request = env.sent.single;
        final String all = '${request.url}\n${request.body}';
        expect(all, isNot(contains('level_up')));
        expect(all, allOf(contains('next'), contains(_clientId)));
      });
    }
  });

  group('an event of this queue without the fields of this version', () {
    _fakeTest('goes over gtag under the stored ad_storage denial', (_Env env) {
      env.put(state: _oldState(), current: '[${_ownEvent()}]');
      final FirebaseAnalytics analytics = env.create();
      env.drain(analytics);
      final Map<String, String> event = env.events.single;
      expect(event['en'], 'level_up');
      // The event did not record ad_storage: the consent in force now holds, and it is denied.
      expect(event['gcs'], 'G101');
      expect(event['gcd'], '13u3t3u2t5l1');
      expect(event['dma_cps'], '-');
      expect(event['npa'], '0');
      // Nothing is known of its session but its id: no sct, no session marks, and engaged as before.
      expect(event['sid'], '$_sessionId');
      expect(event.containsKey('sct'), isFalse);
      expect(event['seg'], '1');
      for (final String key in <String>['_fv', '_ss', '_nsi']) {
        expect(event.containsKey(key), isFalse, reason: key);
      }
      // A bool stored as 1 is a number now.
      expect(event['epn.premium'], '1');
      expect(event['epn.level'], '3');
      expect(event['ep.name'], 'a b');
      expect(event['pr1'], 'idsku~pr2.5~k0gift~v01');
      expect(event['_et'], '1200');
      expect(event['uid'], 'user-1');
      expect(event['up.plan'], 'pro');
      expect(event['cid'], _clientId);
      expect(env.warnings, isEmpty);
    });

    _fakeTest('takes a grant made since, not the denial of its time', (
      _Env env,
    ) {
      env.put(state: _oldState(), current: '[${_ownEvent()}]');
      final FirebaseAnalytics analytics = env.create();
      env.wait(analytics.setConsent(adStorage: ConsentStatus.granted));
      env.drain(analytics);
      expect(env.events.single['gcs'], 'G111');
      expect(env.events.single['gcd'], '13v3t3u2t5l1');
    });

    for (final (String name, AnalyticsTransport transport, String url)
        in <(String, AnalyticsTransport, String)>[
          (
            'direct',
            AnalyticsTransport.direct(apiSecret: 's'),
            'https://www.google-analytics.com/mp/collect?measurement_id=$_measurementId&api_secret=s',
          ),
          (
            'relay',
            AnalyticsTransport.relay(
              Uri.parse('https://relay.example/collect'),
            ),
            'https://relay.example/collect?measurement_id=$_measurementId',
          ),
        ]) {
      _fakeTest('goes over $name as the earlier version sent it, without '
          'its client id label', (_Env env) {
        env.put(state: _oldState(), current: '[${_ownEvent()}]');
        final FirebaseAnalytics analytics = env.create(transport: transport);
        env.drain(analytics);
        final http.Request request = env.sent.single;
        expect(request.url.toString(), url);
        expect(request.body, _oldBody);
      });
    }

    _fakeTest('with a malformed s goes with its session unknown', (_Env env) {
      env.put(
        state: _oldState(),
        current:
            '[${_ownEvent(extra: ',"s":"x"')},'
            '${_ownEvent(extra: ',"s":{"n":-1,"s":true}')},'
            '${_ownEvent(extra: ',"s":{"n":2,"e":"yes"}')}]',
      );
      final FirebaseAnalytics analytics = env.create();
      env.drain(analytics);
      expect(env.events, hasLength(3));
      for (final Map<String, String> event in env.events) {
        expect(event['en'], 'level_up');
        expect(event.containsKey('sct'), isFalse);
        expect(event.containsKey('_ss'), isFalse);
        expect(event['seg'], '1');
      }
      expect(env.warnings, isEmpty);
    });

    _fakeTest('with a malformed x.a goes with its ad_storage unknown', (
      _Env env,
    ) {
      env.put(
        state: _oldState(),
        current:
            '[${_ownEvent(context: ',"a":"no"')},'
            '${_ownEvent(context: ',"a":1')}]',
      );
      final FirebaseAnalytics analytics = env.create();
      env.drain(analytics);
      expect(env.events, hasLength(2));
      for (final Map<String, String> event in env.events) {
        // Unknown: the stored denial in force now.
        expect(event['gcs'], 'G101');
      }
    });

    _fakeTest('with x.a null kept an ad_storage that was never set', (
      _Env env,
    ) {
      env.put(
        state: _oldState(),
        current: '[${_ownEvent(context: ',"a":null')}]',
      );
      final FirebaseAnalytics analytics = env.create();
      env.drain(analytics);
      expect(env.events.single['gcs'], 'G111');
      expect(env.events.single['gcd'], '13t3t3u2t5l1');
    });
  });

  group('a state stored by an earlier version', () {
    _fakeTest('with a client id and no session: the client id stays, and the '
        'next event is its first visit', (_Env env) {
      // The earlier version made a client id without a session only for a client that had logged no
      // event (one that read appInstanceId, or was reset).
      env.put(state: '{"v":1,"clientId":"$_clientId","consent":{}}');
      final FirebaseAnalytics analytics = env.create();
      env.wait(analytics.logEvent(name: 'e'));
      env.drain(analytics);
      final Map<String, String> event = env.events.single;
      expect(event['cid'], _clientId);
      expect(event['_fv'], '1');
      expect(event['_ss'], '1');
      expect(event['sct'], '1');
      expect(event['seg'], '0');
      expect(env.warnings, isEmpty);
    });

    _fakeTest('within its session: not a new client, and engaged as before', (
      _Env env,
    ) {
      env.put(state: _oldState());
      final FirebaseAnalytics analytics = env.create();
      env.wait(analytics.logEvent(name: 'e'));
      // A new session after the timeout follows the rule again.
      env.fa.elapse(const Duration(minutes: 31));
      env.wait(analytics.logEvent(name: 'f'));
      env.drain(analytics);
      final List<Map<String, String>> events = env.events;
      expect(events[0]['sid'], '$_sessionId');
      expect(events[0]['sct'], '1');
      expect(events[0]['seg'], '1');
      expect(events[0].containsKey('_fv'), isFalse);
      expect(events[0].containsKey('_ss'), isFalse);
      expect(events[1]['sct'], '2');
      expect(events[1]['_ss'], '1');
      expect(events[1]['seg'], '0');
    });

    for (final String count in <String>['"3"', '-1', '1.5', '1e999', 'true']) {
      _fakeTest('with sessionCount $count: repaired, and not a new client', (
        _Env env,
      ) {
        env.put(state: _oldState(extra: ',"sessionCount":$count'));
        final FirebaseAnalytics analytics = env.create();
        env.wait(analytics.logEvent(name: 'e'));
        env.drain(analytics);
        final Map<String, String> event = env.events.single;
        expect(event['cid'], _clientId);
        expect(event['sct'], '1');
        expect(event.containsKey('_fv'), isFalse);
        expect(
          env.warnings.whereType<StoredStateRepaired>().map(
            (StoredStateRepaired w) => w.field,
          ),
          <StoredStateField>[StoredStateField.session],
        );
      });
    }

    for (final String engagement in <String>[
      '"x"',
      '{"ms":-1,"v":0}',
      '{"ms":20000,"v":0}',
      '{"ms":1,"v":3}',
      '{"ms":1,"v":0,"k":1}',
    ]) {
      _fakeTest('with engagement $engagement: repaired, and engaged as '
          'before', (_Env env) {
        env.put(
          state: _oldState(extra: ',"sessionCount":1,"engagement":$engagement'),
        );
        final FirebaseAnalytics analytics = env.create();
        env.wait(analytics.logEvent(name: 'e'));
        env.drain(analytics);
        expect(env.events.single['seg'], '1');
        expect(
          env.warnings.whereType<StoredStateRepaired>().map(
            (StoredStateRepaired w) => w.field,
          ),
          <StoredStateField>[StoredStateField.session],
        );
      });
    }
  });

  test('a downgrade then an upgrade: what the earlier version queued is '
      'dropped, and the events of this one that name the client id are '
      'sent', () {
    fakeAsync((FakeAsync fa) {
      // This version queues an event and keeps its state; the endpoint is down, so the event stays queued.
      final _Env first = _Env(fa)..status = 503;
      final FirebaseAnalytics writer = first.create();
      first.wait(writer.setConsent(adStorage: ConsentStatus.denied));
      first.wait(
        writer.logEvent(name: 'e', parameters: <String, Object>{'flag': true}),
      );
      first.drain(writer);
      final String queue = first.wait(first.store.read(first.currentQueueKey))!;
      final String state = first.wait(first.store.read(first.stateKey))!;
      final String clientId =
          (jsonDecode(state) as Map<String, Object?>)['clientId']! as String;
      expect(queue, contains('"ci":"$clientId"'));
      expect(state, contains('"sessionCount":1'));
      expect(state, contains('"engagement":'));
      first.wait(first.app.delete());

      // The earlier version runs: it writes the state back without the new fields, does not know the key of
      // this version's queue, and queues an event of its own under its key. Then this version runs again, a
      // minute later.
      fa.elapse(const Duration(minutes: 1));
      final _Env second = _Env(fa);
      final String old =
          '[${_downgradeQueue(queue).replaceAll('"n":"e"', '"n":"of_old"')
          // The earlier version knew no label.
          .replaceAll(',"ci":"$clientId"', '').substring(1)}';
      expect(old, allOf(contains('of_old'), isNot(contains('"ci"'))));
      second.put(state: _downgradeState(state), queue: old, current: queue);
      final FirebaseAnalytics reader = second.create();
      second.wait(reader.logEvent(name: 'next'));
      second.drain(reader);
      final List<Map<String, String>> events = second.events;
      expect(events.map((Map<String, String> e) => e['en']), <String>[
        'e',
        'next',
      ]);
      expect(events[0]['cid'], clientId);
      expect(events[0]['gcs'], 'G101');
      // The next event, in the same session: the same client, not a first visit, engaged as before.
      expect(events[1]['cid'], clientId);
      expect(events[1]['sid'], events[0]['sid']);
      expect(events[1]['seg'], '1');
      expect(events[1]['gcs'], 'G101');
      expect(events[1].containsKey('_fv'), isFalse);
      expect(
        second.warnings
            .whereType<StoredEventsDropped>()
            .map((StoredEventsDropped w) => w.count)
            .toList(),
        <int>[1],
      );
      expect(second.warnings, hasLength(1));
      expect(second.wait(second.store.read(second.queueKey)), isNull);
      second.wait(second.app.delete());
    });
  });
}
