// Who owns the stored queue: a client in use is never dispossessed, a second one is refused until the first
// is closed, and what a client was asked before its close is stored before the next one reads.

import 'dart:async';
import 'dart:convert';

import 'package:firebase_analytics_dart/firebase_analytics_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

const String _id = 'G-TEST1234';
int _n = 0;

/// Longer than the delay after which a client saves its queue.
const Duration _saved = Duration(milliseconds: 1300);

class _MapStore implements AnalyticsStore {
  _MapStore(this.values);

  final Map<String, String> values;

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String? value) async =>
      value == null ? values.remove(key) : values[key] = value;
}

FirebaseApp _app(String name) => FirebaseApp.withOptions(
  const FirebaseOptions(apiKey: 'k', appId: '1:1:web:a', projectId: 'p'),
  name: name,
);

Future<http.Response> _down(http.Request _) async => http.Response('', 503);

FirebaseAnalytics _make(
  FirebaseApp app,
  AnalyticsStore store,
  Future<http.Response> Function(http.Request) answer, {
  List<AnalyticsWarning>? warnings,
}) => FirebaseAnalytics.test(
  app,
  measurementId: _id,
  transport: AnalyticsTransport.relay(Uri.parse('https://r.example/c')),
  store: store,
  onWarning: (AnalyticsWarning w) => warnings?.add(w),
  options: const AnalyticsOptions(batchDelay: Duration(hours: 1)),
  httpClient: MockClient(answer),
);

bool _isInUse(Object? e) =>
    e is FirebaseAnalyticsException &&
    e.errorCode == AnalyticsErrorCode.clientInUse &&
    e.code == 'client-in-use';

final Matcher _inUse = throwsA(predicate(_isInUse, 'client-in-use'));

final Matcher _notDropped = throwsA(
  isA<FirebaseAnalyticsException>().having(
    (FirebaseAnalyticsException e) => e.errorCode,
    'errorCode',
    AnalyticsErrorCode.queueNotDropped,
  ),
);

void main() {
  late Map<String, String> disk;
  late AnalyticsStore store;
  late String name;
  late FirebaseApp app;

  setUp(() {
    disk = <String, String>{};
    store = _MapStore(disk);
    name = 'own-${_n++}';
    app = _app(name);
    addTearDown(() async {
      try {
        await app.delete();
      } on Object {
        // Deleted by the test.
      }
    });
  });

  String all() => jsonEncode(disk);
  String queue() => disk['$name/$_id/queue2'] ?? '';
  String state() => disk['$name/$_id/state'] ?? '';

  group('a second client while the first is in use', () {
    test('is refused with client-in-use and writes nothing; the first goes on; '
        'once the first is closed the second reads the queue', () async {
      final List<AnalyticsWarning> warnings = <AnalyticsWarning>[];
      final FirebaseAnalytics x = _make(app, store, _down, warnings: warnings);
      await x.logEvent(name: 'first');
      await Future<void>.delayed(_saved);
      final String before = all();
      final FirebaseAnalytics y = _make(app, store, _down);
      await expectLater(y.sessionId, _inUse);
      await expectLater(y.logEvent(name: 'refused'), _inUse);
      await expectLater(y.resetAnalyticsData(), _inUse);
      await expectLater(
        y.setConsent(analyticsStorage: ConsentStatus.denied),
        _inUse,
      );
      await expectLater(y.setAnalyticsCollectionEnabled(false), _inUse);
      await y.flush();
      expect(all(), before, reason: 'the refused client wrote nothing');
      await x.logEvent(name: 'later');
      await Future<void>.delayed(_saved);
      expect(queue(), contains('later'));
      expect(warnings.whereType<StoreWriteFailed>(), isEmpty);
      await x.close();
      expect(queue(), contains('later'));
      // The first is closed: the second, still open, now reads the queue.
      expect(await y.queuedEventCount, 2);
      await y.logEvent(name: 'third');
      await y.close();
      expect(
        queue(),
        allOf(
          contains('first'),
          contains('later'),
          contains('third'),
          isNot(contains('refused')),
        ),
      );
    });

    test('every call throws it; flush and setAppActive do nothing; a stored '
        'opt-out stays as it is, also after its close', () async {
      final FirebaseAnalytics x = _make(app, store, _down);
      await x.setAnalyticsCollectionEnabled(false);
      final String before = all();
      final FirebaseAnalytics y = _make(app, store, _down);
      final Map<String, Future<Object?> Function()> calls =
          <String, Future<Object?> Function()>{
            'logEvent': () => y.logEvent(name: 'e'),
            'logScreenView': () => y.logScreenView(screenName: 's'),
            'setUserId': () => y.setUserId(id: 'u'),
            'setUserProperty': () => y.setUserProperty(name: 'p', value: 'v'),
            'setExperimentProperties': () => y.setExperimentProperties(
              <String, String?>{'firebase_exp_1': '2'},
            ),
            'setDefaultEventParameters': () =>
                y.setDefaultEventParameters(<String, Object?>{'a': 1}),
            'setConsent': () =>
                y.setConsent(analyticsStorage: ConsentStatus.granted),
            'getConsent': () => y.getConsent(),
            'setAnalyticsCollectionEnabled': () =>
                y.setAnalyticsCollectionEnabled(true),
            'resetAnalyticsData': () => y.resetAnalyticsData(),
            'appInstanceId': () => y.appInstanceId,
            'sessionId': () => y.sessionId,
          };
      for (final MapEntry<String, Future<Object?> Function()> call
          in calls.entries) {
        final Object? out = await call.value().then<Object?>(
          (Object? value) => 'returned $value',
          onError: (Object e) => _isInUse(e) ? 'client-in-use' : e,
        );
        expect(out, 'client-in-use', reason: call.key);
      }
      await y.flush();
      y
        ..setAppActive(false)
        ..setAppActive(true);
      await Future<void>.delayed(_saved);
      expect(all(), before);
      expect(y.isClosed, isFalse);
      await y.close();
      expect(all(), before);
      expect(state(), contains('"collectionEnabled":false'));
      await x.close();
    });

    // A client that does not own the stored queue writes no state. The calls are refused before they come to
    // the write, so this passes also without the two checks of `_saveState` (kept as defence in depth).
    for (final (String how, Future<void> Function(FirebaseAnalytics) close)
        in <(String, Future<void> Function(FirebaseAnalytics))>[
          ('close()', (FirebaseAnalytics y) => y.close()),
          (
            'close(flush: false)',
            (FirebaseAnalytics y) => y.close(flush: false),
          ),
          (
            'close(keepUnsent: false)',
            (FirebaseAnalytics y) => y.close(keepUnsent: false),
          ),
        ]) {
      for (final int gap in <int>[0, 1, 3, 8]) {
        test('state calls that are not awaited, then $how, gap $gap: the '
            'state of the first stays as it was', () async {
          final FirebaseAnalytics x = _make(app, store, _down);
          await x.setUserId(id: 'owner');
          await x.logEvent(name: 'first');
          // Saves the queue: the endpoint is down.
          await x.flush();
          expect(queue(), contains('first'));
          final String before = all();
          final FirebaseAnalytics y = _make(app, store, _down);
          final List<Future<Object?>> calls = <Future<Object?>>[
            y.setUserId(id: 'intruder'),
            y.resetAnalyticsData(),
            y.setAnalyticsCollectionEnabled(false),
            y.setConsent(analyticsStorage: ConsentStatus.denied),
            y.logEvent(name: 'refused'),
            y.appInstanceId,
          ];
          final List<Future<Object?>> outcomes = <Future<Object?>>[
            for (final Future<Object?> call in calls)
              call.then<Object?>((_) => 'done', onError: (Object e) => e),
          ];
          for (int i = 0; i < gap; i++) {
            await null;
          }
          await close(y).then<void>((_) {}, onError: (Object _) {});
          for (final Object? outcome in await Future.wait(outcomes)) {
            expect(outcome, isNot('done'));
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
          expect(all(), before);
          expect(await x.appInstanceId, isNotNull);
          await x.close();
          expect(state(), contains('"owner"'));
        });
      }
    }

    test('closed with a drop: queue-not-dropped, the store is left alone and '
        'the first goes on', () async {
      final FirebaseAnalytics x = _make(app, store, _down);
      await x.logEvent(name: 'first');
      await Future<void>.delayed(_saved);
      final String before = all();
      final FirebaseAnalytics y = _make(app, store, _down);
      await expectLater(y.sessionId, _inUse);
      await expectLater(y.close(flush: false), _notDropped);
      expect(all(), before);
      await x.logEvent(name: 'later');
      await x.close();
      expect(queue(), allOf(contains('first'), contains('later')));
    });

    test('never used and closed with a drop: the same', () async {
      final FirebaseAnalytics x = _make(app, store, _down);
      await x.logEvent(name: 'first');
      await Future<void>.delayed(_saved);
      final String before = all();
      final FirebaseAnalytics y = _make(app, store, _down);
      await expectLater(y.close(flush: false), _notDropped);
      await expectLater(y.close(keepUnsent: false), _notDropped);
      expect(all(), before);
      await x.close();
      expect(queue(), contains('first'));
    });

    test('made, refused and closed; the first then resets: the next run sends '
        'nothing from before the reset, under the new id only', () async {
      int status = 503;
      final List<String> sent = <String>[];
      Future<http.Response> answer(http.Request request) async {
        if (status == 204) {
          sent.add(request.body);
        }
        return http.Response('', status);
      }

      final FirebaseAnalytics x = _make(app, store, answer);
      await x.logEvent(name: 'before_reset');
      await Future<void>.delayed(_saved);
      final FirebaseAnalytics y = _make(app, store, answer);
      await expectLater(y.sessionId, _inUse);
      await y.close();
      final String? oldId = await x.appInstanceId;
      await x.resetAnalyticsData();
      final String? newId = await x.appInstanceId;
      expect(newId, isNot(oldId));
      expect(queue(), isEmpty);
      await x.close();
      await app.delete();
      status = 204;
      final FirebaseApp again = _app(name);
      addTearDown(again.delete);
      final FirebaseAnalytics z = _make(again, _MapStore(disk), answer);
      await z.logEvent(name: 'after');
      await z.flush();
      expect(sent.join(), isNot(contains('before_reset')));
      expect(
        sent.join(),
        allOf(contains('after'), contains(newId!), isNot(contains(oldId!))),
      );
      await z.close();
    });

    test('of two refused clients, the first to call after the owner closed '
        'gets the queue and the other stays refused', () async {
      final FirebaseAnalytics x = _make(app, store, _down);
      await x.logEvent(name: 'x1');
      await Future<void>.delayed(_saved);
      final FirebaseAnalytics y = _make(app, store, _down);
      final FirebaseAnalytics z = _make(app, store, _down);
      await expectLater(y.sessionId, _inUse);
      await expectLater(z.sessionId, _inUse);
      final Future<void> closing = x.close();
      final Future<void> ofZ = z.logEvent(name: 'z1');
      final Future<void> ofY = y.logEvent(name: 'y1');
      await ofZ;
      await expectLater(ofY, _inUse);
      await closing;
      await z.close();
      await y.logEvent(name: 'y2');
      await y.close();
      expect(
        queue(),
        allOf(
          contains('x1'),
          contains('z1'),
          contains('y2'),
          isNot(contains('y1')),
        ),
      );
    });

    test('which of two wins is decided by the first call, not by '
        'construction', () async {
      final FirebaseAnalytics x = _make(app, store, _down);
      final FirebaseAnalytics y = _make(app, store, _down);
      await y.logEvent(name: 'y1');
      await expectLater(x.logEvent(name: 'x1'), _inUse);
      await y.close();
      await x.logEvent(name: 'x2');
      await x.close();
      expect(
        queue(),
        allOf(contains('y1'), contains('x2'), isNot(contains('x1'))),
      );
    });
  });

  // An event logged less than a save delay (1 s) before a hand-over is in the memory of the first client
  // only, and is lost when that client cannot send it: here the test waits for the save first. That is a
  // loss, as on the versions before; "both events in the store" does not mean nothing is lost at a hand-over.
  for (final bool awaited in <bool>[true, false]) {
    for (final int turns in <int>[0, 1, 3]) {
      test('the app is deleted (awaited: $awaited) and the next client is used '
          '$turns turns later: it takes over at once', () async {
        final FirebaseAnalytics x = _make(app, store, _down);
        await x.logEvent(name: 'a1');
        await Future<void>.delayed(_saved);
        final Future<void> deleted = app.delete();
        if (awaited) {
          await deleted;
        }
        for (int i = 0; i < turns; i++) {
          await null;
        }
        final FirebaseApp next = _app(name);
        addTearDown(next.delete);
        final FirebaseAnalytics y = _make(next, store, _down);
        await y.logEvent(name: 'b1');
        await y.close();
        expect(queue(), allOf(contains('a1'), contains('b1')));
      });
    }
  }

  group('a call that is not awaited, then close, then the next client', () {
    // The turns of the microtask queue between the call and the close: the call is at another point of its
    // work each time.
    for (final int gap in <int>[0, 1, 2, 3, 5, 8]) {
      for (final bool sameTurn in <bool>[true, false]) {
        final String when = sameTurn ? 'at once' : 'a turn later';
        test('resetAnalyticsData, gap $gap, the next $when: the new id is '
            'stored and nothing from before goes out', () async {
          final List<String> sent = <String>[];
          final FirebaseAnalytics x = _make(app, store, _down);
          await x.logEvent(name: 'before_reset');
          await Future<void>.delayed(_saved);
          final String oldId = (await x.appInstanceId)!;
          expect(queue(), contains('before_reset'));
          Object? error;
          final Future<void> reset = x.resetAnalyticsData().catchError((
            Object e,
          ) {
            error = e;
          });
          for (int i = 0; i < gap; i++) {
            await null;
          }
          final Future<void> closing = x.close();
          if (!sameTurn) {
            await null;
          }
          final FirebaseAnalytics y = _make(app, store, (
            http.Request request,
          ) async {
            sent.add(request.body);
            return http.Response('', 204);
          });
          await y.logEvent(name: 'after_reset');
          final String idOfY = (await y.appInstanceId)!;
          await reset;
          await closing;
          await y.flush();
          await y.close();
          expect(error, isNull);
          expect(idOfY, isNot(oldId));
          expect(state(), allOf(contains(idOfY), isNot(contains(oldId))));
          expect(sent.join(), contains('after_reset'));
          expect(sent.join(), isNot(contains('before_reset')));
          expect(sent.join(), isNot(contains(oldId)));
        });

        test('setAnalyticsCollectionEnabled(false), gap $gap, the next $when: '
            'the opt-out is stored and the next client collects '
            'nothing', () async {
          final List<String> sent = <String>[];
          final FirebaseAnalytics x = _make(app, store, _down);
          await x.logEvent(name: 'before');
          await Future<void>.delayed(_saved);
          Object? error;
          final Future<void> off = x
              .setAnalyticsCollectionEnabled(false)
              .catchError((Object e) {
                error = e;
              });
          for (int i = 0; i < gap; i++) {
            await null;
          }
          final Future<void> closing = x.close();
          if (!sameTurn) {
            await null;
          }
          final FirebaseAnalytics y = _make(app, store, (
            http.Request request,
          ) async {
            sent.add(request.body);
            return http.Response('', 204);
          });
          await y.logEvent(name: 'after_opt_out');
          await off;
          await closing;
          await y.flush();
          await y.close();
          expect(error, isNull);
          expect(state(), contains('"collectionEnabled":false'));
          expect(sent, isEmpty);
          expect(queue(), isEmpty);
        });
      }
    }

    test('setConsent(denied) and a user id, on a client that was never used '
        'before', () async {
      final FirebaseAnalytics x = _make(app, store, _down);
      unawaited(x.setUserId(id: 'u1'));
      unawaited(x.setConsent(analyticsStorage: ConsentStatus.denied));
      unawaited(x.close());
      final FirebaseAnalytics y = _make(app, store, _down);
      expect(
        (await y.getConsent()).analyticsStorage,
        ConsentStatus.denied,
        reason: 'y read what x was asked before its close',
      );
      await y.logEvent(name: 'e');
      await y.close();
      expect(
        state(),
        allOf(contains('"analyticsStorage":false'), contains('"u1"')),
      );
      expect(queue(), isEmpty);
    });

    test('a call made after the close throws, and is not stored', () async {
      final FirebaseAnalytics x = _make(app, store, _down);
      await x.sessionId;
      unawaited(x.close());
      await expectLater(x.setUserId(id: 'late'), throwsStateError);
      final FirebaseAnalytics y = _make(app, store, _down);
      await y.sessionId;
      await y.close();
      expect(state(), isNot(contains('late')));
    });
  });

  test('setDefaultEventParameters reads its map when it is called: a default '
      'removed there stays removed when the map changes after', () async {
    final List<String> sent = <String>[];
    final FirebaseAnalytics x = _make(app, store, (http.Request request) async {
      sent.add(request.body);
      return http.Response('', 204);
    });
    await x.setDefaultEventParameters(<String, Object?>{
      'plan': 'alice_plan',
      'kept': 'k',
    });
    final Map<String, Object?> map = <String, Object?>{'plan': null};
    final Future<void> set = x.setDefaultEventParameters(map);
    map['plan'] = 'x';
    map['kept'] = null;
    await set;
    await x.logEvent(name: 'e');
    await x.flush();
    expect(sent.join(), isNot(contains('alice_plan')));
    expect(sent.join(), isNot(contains('"plan"')));
    expect(sent.join(), contains('"kept":"k"'));
    await x.close();
  });
}
