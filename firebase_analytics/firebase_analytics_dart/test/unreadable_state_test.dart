// A stored state that cannot be read may hold an opt-out (decided 2026-12-25): the read is tried once more,
// then the client stays off, and writes nothing over the unread state, until a later read works or the app
// sets the user's choice again.

import 'dart:convert';

import 'package:firebase_analytics_dart/firebase_analytics_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

const String _measurementId = 'G-TEST1234';

int _apps = 0;

/// A store that can fail the reads of the state, of the queue, or answer text that is not a state.
class _Store implements AnalyticsStore {
  final Map<String, String> data = <String, String>{};

  /// How many of the next reads of the state throw; null for all of them.
  int? failingStateReads = 0;

  /// Whether the reads of every other key throw.
  bool failOtherReads = false;

  int stateReads = 0;

  String get stateKey => data.keys.singleWhere(_isState);

  Map<String, Object?> get state =>
      jsonDecode(data[stateKey]!) as Map<String, Object?>;

  static bool _isState(String key) => key.endsWith('/state');

  void failAllReads() {
    failingStateReads = null;
    failOtherReads = true;
  }

  void heal() {
    failingStateReads = 0;
    failOtherReads = false;
  }

  @override
  Future<String?> read(String key) async {
    if (_isState(key)) {
      stateReads++;
      final int? left = failingStateReads;
      if (left == null) {
        throw StateError('busy');
      }
      if (left > 0) {
        failingStateReads = left - 1;
        throw StateError('busy');
      }
    } else if (failOtherReads) {
      throw StateError('busy');
    }
    return data[key];
  }

  @override
  Future<void> write(String key, String? value) async {
    if (value == null) {
      data.remove(key);
    } else {
      data[key] = value;
    }
  }
}

class _Rig {
  _Rig()
    : app = FirebaseApp.withOptions(
        const FirebaseOptions(
          apiKey: 'key',
          appId: '1:123:web:abc',
          projectId: 'demo-test',
        ),
        name: 'unreadable-state-${_apps++}',
      );

  final FirebaseApp app;
  final _Store store = _Store();
  final List<Map<String, Object?>> bodies = <Map<String, Object?>>[];
  final List<AnalyticsWarning> warnings = <AnalyticsWarning>[];

  FirebaseAnalytics create() => FirebaseAnalytics(
    app,
    measurementId: _measurementId,
    transport: AnalyticsTransport.direct(apiSecret: 'secret'),
    store: store,
    options: const AnalyticsOptions(batchDelay: Duration.zero),
    onWarning: warnings.add,
    httpClient: MockClient((http.Request request) async {
      bodies.add(jsonDecode(request.body) as Map<String, Object?>);
      return http.Response('', 204);
    }),
  );

  /// One run of the app: [body], then an event, a flush and a close.
  Future<void> run(
    String event, [
    Future<void> Function(FirebaseAnalytics)? body,
  ]) async {
    final FirebaseAnalytics analytics = create();
    await body?.call(analytics);
    await analytics.logEvent(name: event);
    await analytics.flush();
    await analytics.close();
  }

  /// A first run that leaves a client id, the user `alice`, and the given switch and consent.
  Future<String> seed({
    bool? collectionEnabled,
    ConsentStatus? analyticsStorage,
  }) async {
    final FirebaseAnalytics analytics = create();
    final String id = (await analytics.appInstanceId)!;
    await analytics.setUserId(id: 'alice');
    if (collectionEnabled != null) {
      await analytics.setAnalyticsCollectionEnabled(collectionEnabled);
    }
    if (analyticsStorage != null) {
      await analytics.setConsent(analyticsStorage: analyticsStorage);
    }
    await analytics.close();
    expect(bodies, isEmpty);
    return id;
  }

  List<String> get sentNames => <String>[
    for (final Map<String, Object?> body in bodies)
      for (final Object? event in body['events']! as List<Object?>)
        (event! as Map<String, Object?>)['name']! as String,
  ];

  Iterable<StoreReadFailed> get stateReadFailures => warnings
      .whereType<StoreReadFailed>()
      .where((StoreReadFailed w) => w.item == StoredItem.state);
}

/// The calls that are not the user's choice about collection.
final Map<String, Future<void> Function(FirebaseAnalytics)> _notAChoice =
    <String, Future<void> Function(FirebaseAnalytics)>{
      'setConsent(adUserData: denied)': (FirebaseAnalytics a) =>
          a.setConsent(adUserData: ConsentStatus.denied),
      'setConsent(adStorage: granted, adPersonalization: granted)':
          (FirebaseAnalytics a) => a.setConsent(
            adStorage: ConsentStatus.granted,
            adPersonalization: ConsentStatus.granted,
          ),
      'setConsent()': (FirebaseAnalytics a) => a.setConsent(),
      'resetAnalyticsData()': (FirebaseAnalytics a) => a.resetAnalyticsData(),
    };

void main() {
  group('a first run', () {
    test('with an empty store collects, and reports nothing', () async {
      final _Rig rig = _Rig();
      await rig.run('first');
      expect(rig.sentNames, <String>['first']);
      expect(rig.warnings, isEmpty);
      expect(rig.store.stateReads, 1);
    });
  });

  group('a read that fails once', () {
    test('is tried again: the stored opt-out is read', () async {
      final _Rig rig = _Rig();
      await rig.seed(collectionEnabled: false);
      final String stored = rig.store.data[rig.store.stateKey]!;
      rig.store.failingStateReads = 1;
      rig.store.stateReads = 0;
      await rig.run('a');
      expect(rig.store.stateReads, 2);
      expect(rig.sentNames, isEmpty);
      expect(rig.stateReadFailures, isEmpty);
      expect(rig.store.data[rig.store.stateKey], stored);
    });

    test('is tried again: a client that collects goes on as before', () async {
      final _Rig rig = _Rig();
      final String id = await rig.seed();
      rig.store.failingStateReads = 1;
      await rig.run('a');
      expect(rig.sentNames, <String>['a']);
      expect(rig.bodies.single['client_id'], id);
      expect(rig.bodies.single['user_id'], 'alice');
      expect(rig.stateReadFailures, isEmpty);
    });
  });

  group('a read that keeps failing', () {
    test('collects, sends and saves nothing, and says so once', () async {
      final _Rig rig = _Rig();
      await rig.seed();
      final Map<String, String> stored = Map<String, String>.of(rig.store.data);
      rig.store.failAllReads();
      rig.store.stateReads = 0;
      await rig.run('a', (FirebaseAnalytics a) async {
        await a.setUserId(id: 'bob');
        await a.setUserProperty(name: 'plan', value: 'pro');
        await a.setDefaultEventParameters(<String, Object?>{'k': 'v'});
        expect(await a.sessionId, isNull);
      });
      expect(rig.store.stateReads, 2);
      expect(rig.sentNames, isEmpty);
      expect(rig.store.data, stored);
      expect(rig.stateReadFailures, hasLength(1));
      expect(
        rig.stateReadFailures.single.message,
        allOf(contains('opt-out'), contains('setAnalyticsCollectionEnabled')),
      );
      expect(rig.stateReadFailures.single.errorType, StateError);

      // The next run reads it again, and collects as before.
      rig.store.heal();
      await rig.run('b');
      expect(rig.sentNames, <String>['b']);
      expect(rig.bodies.single['user_id'], 'alice');
    });

    for (final MapEntry<String, Future<void> Function(FirebaseAnalytics)> call
        in _notAChoice.entries) {
      final bool reset = call.key.startsWith('reset');
      for (final bool optedOutByConsent in <bool>[false, true]) {
        final String how = optedOutByConsent
            ? 'a denied analytics storage'
            : 'a collection switch that is off';
        test('${call.key} does not lift $how', () async {
          final _Rig rig = _Rig();
          final String oldId = await rig.seed(
            collectionEnabled: optedOutByConsent ? null : false,
            analyticsStorage: optedOutByConsent ? ConsentStatus.denied : null,
          );
          final String stored = rig.store.data[rig.store.stateKey]!;

          rig.store.failAllReads();
          final FirebaseAnalytics second = rig.create();
          await call.value(second);
          // The store works again right after: the call was made, and decided, while it did not.
          rig.store.heal();
          await second.logEvent(name: 'secret_event');
          await second.flush();
          expect(await second.sessionId, isNull);
          await second.close();
          expect(rig.sentNames, isEmpty);
          if (reset) {
            // The reset is kept: a new state, with collection off.
            expect(rig.store.state['collectionEnabled'], false);
            expect(rig.store.state['clientId'], isNot(oldId));
            expect(rig.store.state['clientId'], isNotNull);
            expect(
              rig.store.data[rig.store.stateKey],
              isNot(contains('alice')),
            );
          } else {
            expect(rig.store.data[rig.store.stateKey], stored);
          }

          // After a restart, with a store that works: still off.
          await rig.run('later');
          expect(rig.sentNames, isEmpty);
          final FirebaseAnalytics third = rig.create();
          if (!optedOutByConsent || reset) {
            expect(rig.store.state['collectionEnabled'], false);
          }
          if (optedOutByConsent && !reset) {
            expect(await third.appInstanceId, isNull);
            expect(
              (await third.getConsent()).analyticsStorage,
              ConsentStatus.denied,
            );
          }
          if (reset) {
            // Neither the old client id nor the old user came back.
            final Object? id = rig.store.state['clientId'];
            expect(id, isNot(oldId));
            expect(rig.store.state.containsKey('userId'), isFalse);
          }
          await third.close();
        });
      }

      test(
        '${call.key}, when its own read works, carries on from the stored state',
        () async {
          for (final bool enabled in <bool>[false, true]) {
            final _Rig rig = _Rig();
            final String oldId = await rig.seed(collectionEnabled: enabled);
            // The two reads of the load fail, the one of the call works.
            rig.store.failingStateReads = 2;
            final FirebaseAnalytics second = rig.create();
            await second.setUserProperty(name: 'plan', value: 'pro');
            await second.logEvent(name: 'while_unread');
            await call.value(second);
            await second.logEvent(name: 'after');
            await second.flush();
            await second.close();
            expect(rig.stateReadFailures, hasLength(1));
            expect(rig.store.state['collectionEnabled'], enabled);
            expect(rig.sentNames, enabled ? <String>['after'] : isEmpty);
            if (reset) {
              expect(rig.store.state['clientId'], isNot(oldId));
              expect(rig.store.state.containsKey('userId'), isFalse);
              expect(rig.store.state.containsKey('userProperties'), isFalse);
            } else {
              // What was stored and what the app set meanwhile are both there.
              expect(rig.store.state['clientId'], oldId);
              expect(rig.store.state['userId'], 'alice');
              expect(rig.store.state['userProperties'], <String, Object?>{
                'plan': 'pro',
              });
            }
            if (call.key.contains('adUserData')) {
              expect(rig.store.state['consent'], <String, Object?>{
                'adUserData': false,
              });
            }
          }
        },
      );
    }

    test('a user set while unread wins over the stored one when a later read '
        'works', () async {
      final _Rig rig = _Rig();
      await rig.seed();
      rig.store.failingStateReads = 2;
      await rig.run('a', (FirebaseAnalytics a) async {
        await a.setUserId(id: 'bob');
        await a.setConsent(adUserData: ConsentStatus.granted);
      });
      expect(rig.sentNames, <String>['a']);
      expect(rig.bodies.single['user_id'], 'bob');
      expect(rig.store.state['userId'], 'bob');
    });

    test('setAnalyticsCollectionEnabled(true) is the choice: it collects, '
        'over a new state', () async {
      final _Rig rig = _Rig();
      final String oldId = await rig.seed(collectionEnabled: false);
      rig.store.failAllReads();
      await rig.run(
        'a',
        (FirebaseAnalytics a) => a.setAnalyticsCollectionEnabled(true),
      );
      expect(rig.sentNames, <String>['a']);
      expect(rig.bodies.single['client_id'], isNot(oldId));
      expect(rig.bodies.single.containsKey('user_id'), isFalse);
      rig.store.heal();
      expect(rig.store.state['collectionEnabled'], true);
      await rig.run('b');
      expect(rig.sentNames, <String>['a', 'b']);
    });

    test('setAnalyticsCollectionEnabled(true), when its own read works, keeps '
        'the stored denial of analytics storage', () async {
      final _Rig rig = _Rig();
      await rig.seed(analyticsStorage: ConsentStatus.denied);
      rig.store.failingStateReads = 2;
      await rig.run(
        'a',
        (FirebaseAnalytics a) => a.setAnalyticsCollectionEnabled(true),
      );
      expect(rig.sentNames, isEmpty);
      expect(rig.store.state['consent'], <String, Object?>{
        'analyticsStorage': false,
      });
    });

    test('setAnalyticsCollectionEnabled(false) is saved, and holds after a '
        'restart', () async {
      final _Rig rig = _Rig();
      await rig.seed();
      rig.store.failAllReads();
      await rig.run(
        'a',
        (FirebaseAnalytics a) => a.setAnalyticsCollectionEnabled(false),
      );
      rig.store.heal();
      expect(rig.store.state['collectionEnabled'], false);
      await rig.run('b');
      expect(rig.sentNames, isEmpty);
    });

    test('setConsent(analyticsStorage: granted) does not assume the switch was '
        'on', () async {
      final _Rig rig = _Rig();
      await rig.seed(collectionEnabled: false);
      rig.store.failAllReads();
      await rig.run(
        'a',
        (FirebaseAnalytics a) =>
            a.setConsent(analyticsStorage: ConsentStatus.granted),
      );
      rig.store.heal();
      expect(rig.sentNames, isEmpty);
      expect(rig.store.state['collectionEnabled'], false);
      expect(rig.store.state['consent'], <String, Object?>{
        'analyticsStorage': true,
      });

      await rig.run('b');
      expect(rig.sentNames, isEmpty);

      // The switch is what turns it on.
      await rig.run(
        'c',
        (FirebaseAnalytics a) => a.setAnalyticsCollectionEnabled(true),
      );
      expect(rig.sentNames, <String>['c']);
    });

    test('setConsent(analyticsStorage: granted), when its own read works, '
        'keeps the stored switch', () async {
      for (final bool enabled in <bool>[false, true]) {
        final _Rig rig = _Rig();
        final String id = await rig.seed(collectionEnabled: enabled);
        rig.store.failingStateReads = 2;
        await rig.run(
          'a',
          (FirebaseAnalytics a) =>
              a.setConsent(analyticsStorage: ConsentStatus.granted),
        );
        expect(rig.sentNames, enabled ? <String>['a'] : isEmpty);
        expect(rig.store.state['collectionEnabled'], enabled);
        expect(rig.store.state['clientId'], id);
      }
    });

    test('setConsent(analyticsStorage: denied) is saved, with the switch '
        'off', () async {
      final _Rig rig = _Rig();
      await rig.seed();
      rig.store.failAllReads();
      await rig.run(
        'a',
        (FirebaseAnalytics a) =>
            a.setConsent(analyticsStorage: ConsentStatus.denied),
      );
      rig.store.heal();
      expect(rig.sentNames, isEmpty);
      expect(rig.store.state['collectionEnabled'], false);
      expect(rig.store.state['consent'], <String, Object?>{
        'analyticsStorage': false,
      });
    });

    test('every further read that fails is reported', () async {
      final _Rig rig = _Rig();
      await rig.seed(collectionEnabled: false);
      rig.store.failAllReads();
      await rig.run('a', (FirebaseAnalytics a) async {
        await a.setConsent(adUserData: ConsentStatus.denied);
        await a.setConsent(adUserData: ConsentStatus.granted);
      });
      expect(rig.stateReadFailures, hasLength(3));
    });

    group('what the app sets meanwhile, however much', () {
      /// A stored state with granted advertising consents, the user `alice` and two user properties.
      Future<String> seedGranted(_Rig rig) async {
        final String id = await rig.seed();
        final FirebaseAnalytics analytics = rig.create();
        await analytics.setConsent(
          adUserData: ConsentStatus.granted,
          adPersonalization: ConsentStatus.granted,
        );
        await analytics.setUserProperty(name: 'removed', value: 'x');
        await analytics.setUserProperty(name: 'untouched', value: 'y');
        await analytics.setDefaultEventParameters(<String, Object?>{
          'removed': 'x',
        });
        await analytics.close();
        return id;
      }

      test('a consent denial and a cleared user survive hundreds of later '
          'changes', () async {
        final _Rig rig = _Rig();
        final String id = await seedGranted(rig);
        rig.store.failAllReads();
        final FirebaseAnalytics analytics = rig.create();
        await analytics.setConsent(adUserData: ConsentStatus.denied);
        await analytics.setUserId();
        for (int i = 0; i < 600; i++) {
          await analytics.setUserProperty(name: 'plan', value: 'v$i');
          await analytics.setDefaultEventParameters(<String, Object?>{
            'step': i,
          });
        }
        // A later read works: the stored state, with what the app chose meanwhile.
        rig.store.heal();
        await analytics.setConsent();
        await analytics.logEvent(name: 'after');
        await analytics.flush();
        await analytics.close();

        expect(rig.store.state['clientId'], id);
        expect(rig.store.state['consent'], <String, Object?>{
          'adUserData': false,
          'adPersonalization': true,
        });
        expect(rig.store.state.containsKey('userId'), isFalse);
        expect(
          (rig.store.state['userProperties']! as Map<String, Object?>)['plan'],
          'v599',
        );
        expect(
          (rig.store.state['defaultParameters']!
              as Map<String, Object?>)['step'],
          599,
        );
        expect(rig.sentNames, <String>['after']);
        expect(rig.bodies.single.containsKey('user_id'), isFalse);
        expect(rig.bodies.single['consent'], <String, Object?>{
          'ad_user_data': 'DENIED',
          'ad_personalization': 'GRANTED',
        });
      });

      test('a removal is not lost to make room: past the limit, the values of '
          'this run replace the stored ones', () async {
        final _Rig rig = _Rig();
        await seedGranted(rig);
        rig.store.failAllReads();
        final FirebaseAnalytics analytics = rig.create();
        await analytics.setUserProperty(name: 'removed', value: null);
        await analytics.setDefaultEventParameters(<String, Object?>{
          'removed': null,
        });
        for (int i = 0; i < 300; i++) {
          await analytics.setUserProperty(name: 'plan', value: 'v$i');
          await analytics.setDefaultEventParameters(<String, Object?>{
            'step': i,
          });
        }
        await analytics.setUserProperty(name: 'last', value: 'z');
        rig.store.heal();
        await analytics.setConsent();
        await analytics.close();

        expect(rig.store.state['userProperties'], <String, Object?>{
          'plan': 'v299',
          'last': 'z',
        });
        expect(rig.store.state['defaultParameters'], <String, Object?>{
          'step': 299,
        });
      });

      test('a few changes are applied one by one, in order, to the stored '
          'values', () async {
        final _Rig rig = _Rig();
        await seedGranted(rig);
        rig.store.failAllReads();
        final FirebaseAnalytics analytics = rig.create();
        await analytics.setUserProperty(name: 'plan', value: 'a');
        await analytics.setUserProperty(name: 'removed', value: null);
        await analytics.setUserProperty(name: 'plan', value: 'b');
        await analytics.setConsent(adUserData: ConsentStatus.denied);
        await analytics.setConsent(adUserData: ConsentStatus.granted);
        await analytics.setUserId(id: 'bob');
        await analytics.setUserId(id: 'carol');
        rig.store.heal();
        await analytics.setConsent(adStorage: ConsentStatus.denied);
        await analytics.close();

        expect(rig.store.state['userProperties'], <String, Object?>{
          'untouched': 'y',
          'plan': 'b',
        });
        expect(rig.store.state['defaultParameters'], <String, Object?>{
          'removed': 'x',
        });
        expect(rig.store.state['userId'], 'carol');
        expect(rig.store.state['consent'], <String, Object?>{
          'adUserData': true,
          'adPersonalization': true,
          'adStorage': false,
        });
      });
    });

    test('appInstanceId is null, and no client id is made up', () async {
      final _Rig rig = _Rig();
      final String id = await rig.seed();
      final Map<String, String> stored = Map<String, String>.of(rig.store.data);
      rig.store.failAllReads();
      final FirebaseAnalytics analytics = rig.create();
      expect(await analytics.appInstanceId, isNull);
      expect(await analytics.appInstanceId, isNull);
      expect(rig.store.data, stored);
      // Once a later read works, it is the stored one.
      rig.store.heal();
      await analytics.setConsent();
      expect(await analytics.appInstanceId, id);
      await analytics.close();
    });
  });

  group('a state that is not valid text', () {
    for (final String text in <String>[
      '{not json',
      '[]',
      '{"v":1,"collectionEnabled":"no"}',
      '{"v":1,"consent":{"analyticsStorage":0}}',
    ]) {
      for (final MapEntry<String, Future<void> Function(FirebaseAnalytics)> call
          in _notAChoice.entries) {
        test('$text: ${call.key} collects nothing', () async {
          final _Rig rig = _Rig();
          await rig.seed();
          final String key = rig.store.stateKey;
          rig.store.data[key] = text;
          await rig.run('a', call.value);
          expect(rig.sentNames, isEmpty);
          if (call.key.startsWith('reset')) {
            expect(rig.store.state['collectionEnabled'], false);
          } else {
            expect(rig.store.data[key], text);
          }
          await rig.run('b');
          expect(rig.sentNames, isEmpty);
        });
      }
    }
  });

  group('a queue that cannot be read', () {
    test('does not turn collection off when the state was read', () async {
      final _Rig rig = _Rig();
      final String id = await rig.seed();
      rig.store.failOtherReads = true;
      await rig.run('a');
      expect(rig.sentNames, <String>['a']);
      expect(rig.bodies.single['client_id'], id);
      expect(rig.stateReadFailures, isEmpty);
      expect(
        rig.warnings.whereType<StoreReadFailed>().map(
          (StoreReadFailed w) => w.item,
        ),
        everyElement(StoredItem.queue),
      );
    });

    test('does not turn collection on when the state says off', () async {
      final _Rig rig = _Rig();
      await rig.seed(collectionEnabled: false);
      rig.store.failOtherReads = true;
      await rig.run('a');
      expect(rig.sentNames, isEmpty);
      expect(rig.store.state['collectionEnabled'], false);
    });
  });
}
