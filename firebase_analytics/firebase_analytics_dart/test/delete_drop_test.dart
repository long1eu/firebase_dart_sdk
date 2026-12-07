// What a closed client leaves in the STORE when its app is deleted: the queue is saved before, and the store
// itself is read, since what is sent later also depends on the signed-in user. The user is the same in both
// runs, so that nothing but the drop keeps the events from going out again.

import 'dart:async';

import 'package:firebase_analytics_dart/firebase_analytics_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

const String _id = 'G-TEST1234';
int _n = 0;

class _Auth extends AuthTokenProvider {
  @override
  String? get uid => 'alice';

  @override
  Future<IdTokenResult> getAccessToken({required bool forceRefresh}) async =>
      IdTokenResult('token');

  @override
  Stream<AuthTokenChange> get onTokenChanged => const Stream.empty();
}

class _Store implements AnalyticsStore {
  final Map<String, String> values = <String, String>{};

  /// Writes of keys that end with this fail.
  String? failWrite;

  /// The stored queue, whatever the key the version uses.
  List<String> get queues => <String>[
    for (final MapEntry<String, String> e in values.entries)
      if (e.key.contains('/queue')) e.value,
  ];

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String? value) async {
    final String? failing = failWrite;
    if (failing != null && key.endsWith(failing)) {
      throw StateError('disk full');
    }
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

class _Run {
  _Run(this.name, this.store, {this.status = 503}) {
    app = FirebaseApp.withOptions(
      const FirebaseOptions(apiKey: 'k', appId: '1:1:web:a', projectId: 'p'),
      name: name,
    )..authProvider = _Auth();
    addTearDown(() => app.delete());
    analytics = FirebaseAnalytics.test(
      app,
      measurementId: _id,
      transport: AnalyticsTransport.relay(Uri.parse('https://r.example/c')),
      store: store,
      onWarning: (_) {},
      httpClient: MockClient((http.Request r) async {
        requests.add(r);
        return http.Response('', status);
      }),
    );
  }

  final String name;
  final _Store store;
  int status;
  late final FirebaseApp app;
  late final FirebaseAnalytics analytics;
  final List<http.Request> requests = <http.Request>[];

  Iterable<http.Request> withEvent(String event) =>
      requests.where((http.Request r) => r.body.contains('"$event"'));
}

/// A run whose queue, with `old`, is in the store.
Future<_Run> _saved({_Store? store}) async {
  final _Run run = _Run('drop-${_n++}', store ?? _Store());
  await run.analytics.logEvent(name: 'old');
  await run.analytics.flush();
  expect(run.store.queues.join(), contains('"old"'), reason: 'saved before');
  run.requests.clear();
  return run;
}

Future<void> _expectNextRunClean(_Run before) async {
  final _Run next = _Run(before.name, before.store, status: 204);
  await next.analytics.logEvent(name: 'new');
  await next.analytics.flush();
  expect(next.withEvent('old'), isEmpty);
  expect(next.withEvent('new'), hasLength(1));
  await next.analytics.close();
  await next.app.delete();
}

/// Keeps a failure of [closing] from being unhandled.
Future<Object?> _errorOf(Future<void> closing) async {
  try {
    await closing;
    return null;
  } on Object catch (e) {
    return e;
  }
}

void main() {
  for (final (String mode, Future<void> Function(FirebaseAnalytics) drop)
      in <(String, Future<void> Function(FirebaseAnalytics))>[
        ('flush: false', (FirebaseAnalytics a) => a.close(flush: false)),
        (
          'keepUnsent: false',
          (FirebaseAnalytics a) => a.close(keepUnsent: false),
        ),
      ]) {
    group('close($mode) and the delete of the app:', () {
      test('control, no delete', () async {
        final _Run run = await _saved();
        await drop(run.analytics);
        expect(run.store.queues, isEmpty);
        await run.app.delete();
        await _expectNextRunClean(run);
      });

      test('close, then delete', () async {
        final _Run run = await _saved();
        final Future<void> closing = drop(run.analytics);
        unawaited(run.app.delete());
        await closing;
        expect(run.store.queues, isEmpty);
        await _expectNextRunClean(run);
      });

      test('delete, then close, before onDeleteApp is delivered', () async {
        final _Run run = await _saved();
        unawaited(run.app.delete());
        await drop(run.analytics);
        expect(run.store.queues, isEmpty);
        await _expectNextRunClean(run);
      });

      test('delete, then close, while the client closes by itself', () async {
        final _Run run = await _saved();
        unawaited(run.app.delete());
        expect(
          run.analytics.flush(),
          completes,
        ); // Finds the app deleted: the client closes.
        await drop(run.analytics);
        expect(run.store.queues, isEmpty);
        await _expectNextRunClean(run);
      });

      test('delete, then close, after the client closed by itself', () async {
        final _Run run = await _saved();
        unawaited(run.app.delete());
        await run.analytics.close();
        await drop(run.analytics);
        expect(run.store.queues, isEmpty);
        await _expectNextRunClean(run);
      });

      for (final bool deleted in <bool>[false, true]) {
        test('a write that fails fails the close, '
            '${deleted ? 'after a self-close, ' : ''}'
            'a later close retries, and the next client does not read the '
            'queue', () async {
          final _Run run = await _saved();
          if (deleted) {
            unawaited(run.app.delete());
            await run.analytics.close();
          }
          run.store.failWrite = '/queue2';
          // The key of earlier versions, so that this runs there too.
          if (run.store.values.containsKey('${run.name}/$_id/queue')) {
            run.store.failWrite = '/queue';
          }
          expect(await _errorOf(drop(run.analytics)), isA<Exception>());
          expect(await _errorOf(drop(run.analytics)), isA<Exception>());
          expect(run.store.queues, isNotEmpty);
          run.store.failWrite = null;
          await drop(run.analytics);
          expect(run.store.queues, isEmpty);
          await run.app.delete();
          await _expectNextRunClean(run);
        });
      }

      test('the next client, while the store still fails', () async {
        final _Run run = await _saved();
        run.store.failWrite = '/queue2';
        expect(await _errorOf(drop(run.analytics)), isA<Exception>());
        await run.app.delete();
        await _expectNextRunClean(run);
        await _expectNextRunClean(run);
        expect(run.store.queues, isNotEmpty);
        // And once the store works again, the next client removes it.
        run.store.failWrite = null;
        final _Run healed = _Run(run.name, run.store, status: 204);
        await healed.analytics.flush();
        expect(run.store.queues, isEmpty);
        // The first client has nothing left to remove: not what a later one stored.
        healed.status = 503;
        await healed.analytics.logEvent(name: 'kept');
        await healed.analytics.flush();
        await drop(run.analytics);
        expect(run.store.queues.join(), contains('"kept"'));
        await healed.analytics.close();
        await healed.app.delete();
      });

      test('only the key of the earlier version cannot be removed', () async {
        final _Run run = await _saved();
        run.store.values['${run.name}/$_id/queue'] = run.store.queues.single;
        run.store.values.remove('${run.name}/$_id/queue2');
        run.store.failWrite = '/queue';
        expect(await _errorOf(drop(run.analytics)), isA<Exception>());
        await run.app.delete();
        await _expectNextRunClean(run);
      });

      test(
        'an earlier drop does not count for what was queued since',
        () async {
          final _Run run = await _saved();
          await run.analytics.resetAnalyticsData();
          await run.analytics.logEvent(name: 'kept');
          await run.analytics.close();
          await run.app.delete();
          final _Run next = _Run(run.name, run.store);
          expect(await next.analytics.queuedEventCount, 1);
          expect(await _errorOf(drop(run.analytics)), isA<Exception>());
          await next.analytics.close();
        },
      );

      test('a closed client does not drop the queue that another client took '
          'over, and says so', () async {
        final _Run run = await _saved();
        await run.analytics.close();
        await run.app.delete();
        final _Run next = _Run(run.name, run.store);
        await next.analytics.logEvent(name: 'kept');
        await next.analytics.flush();
        expect(await _errorOf(drop(run.analytics)), isA<Exception>());
        expect(run.store.queues.join(), contains('"kept"'));
        await next.analytics.close();
      });
    });
  }

  for (final bool first in <bool>[true, false]) {
    test('a relay gets the queue when the app is deleted '
        '${first ? 'right after' : 'before'} the close', () async {
      final _Run run = await _saved();
      run.status = 204;
      final Future<void> closing;
      if (first) {
        closing = run.analytics.close(keepUnsent: false);
        unawaited(run.app.delete());
      } else {
        unawaited(run.app.delete());
        closing = run.analytics.close(keepUnsent: false);
      }
      await closing;
      expect(run.withEvent('old'), hasLength(1));
      expect(
        run.requests.single.headers,
        containsPair('X-Firebase-GMPID', '1:1:web:a'),
      );
      expect(run.store.queues, isEmpty);
    });
  }

  test('a call made before the delete is saved after it', () async {
    final _Run run = _Run('drop-${_n++}', _Store());
    final Future<void> set = run.analytics.setUserId(id: 'u1');
    unawaited(run.app.delete());
    await run.analytics.close();
    await set;
    expect(run.store.values['${run.name}/$_id/state'], contains('u1'));
  });

  test('a deleted app is not usable through the client', () async {
    final _Run run = await _saved();
    run.status = 204;
    unawaited(run.app.delete());
    expect(run.analytics.logEvent(name: 'late'), throwsStateError);
    expect(run.analytics.logScreenView(screenName: 'late'), throwsStateError);
    await run.analytics.close();
    expect(await run.store.read('x'), isNull);
    expect(run.withEvent('late'), isEmpty);
    expect(run.withEvent('page_view'), isEmpty);
    expect(run.requests, hasLength(1));
    await run.analytics.flush();
    expect(run.requests, hasLength(1));
  });
}
