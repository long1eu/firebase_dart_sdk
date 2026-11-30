// The queue belongs to the Firebase user signed in when its events were logged (issue #349): a relay
// request carries the ID token of the user signed in when it leaves, so the events of one user must not go
// out with another user's token, after a restart or within one run.

import 'dart:async';
import 'dart:convert';

import 'package:firebase_analytics_dart/firebase_analytics_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

const String _measurementId = 'G-TEST1234';

int _n = 0;

/// A signed-in user that tests can change; a null `uid` is nobody.
class _Auth extends AuthTokenProvider {
  _Auth(this.uid);

  @override
  String? uid;

  /// Completed by a test to let a pending token read finish; null answers at once.
  Completer<void>? gate;

  /// Completed at the first token read since it was last replaced.
  Completer<void> asked = Completer<void>();

  @override
  Future<GetTokenResult> getAccessToken({required bool forceRefresh}) async {
    if (!asked.isCompleted) {
      asked.complete();
    }
    await gate?.future;
    final String? user = uid;
    if (user == null) {
      throw FirebaseNoSignedInUserException('No user is signed in.');
    }
    return GetTokenResult('token-of-$user');
  }

  @override
  Stream<AuthTokenChange> get onTokenChanged => const Stream.empty();
}

/// One run of the program: an app named [name] with the given auth provider, over [store].
class _Run {
  _Run(this.name, this.store, _Auth? auth, {int status = 204}) {
    app = FirebaseApp.withOptions(
      const FirebaseOptions(apiKey: 'k', appId: '1:1:web:a', projectId: 'p'),
      name: name,
    );
    if (auth != null) {
      app.authProvider = auth;
    }
    analytics = FirebaseAnalytics.test(
      app,
      measurementId: _measurementId,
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
  final AnalyticsStore store;
  late final FirebaseApp app;
  late final FirebaseAnalytics analytics;
  final List<http.Request> requests = <http.Request>[];

  String get queueKey => '$name/$_measurementId/queue';

  /// Each request: the `Authorization` header (or `no token`), then the names of its events.
  List<String> get sent => <String>[
    for (final http.Request r in requests)
      '${r.headers['Authorization'] ?? 'no token'}: ${<String>[for (final Object? e in (jsonDecode(r.body) as Map<String, Object?>)['events']! as List<Object?>) (e! as Map<String, Object?>)['name']! as String].join(', ')}',
  ];

  Future<void> end() async {
    await analytics.close();
    await app.delete();
  }
}

/// Queues `level_up` for [uid] (null: nobody) in a run whose endpoint is down, and ends that run; returns
/// the store and the app name for the next run.
Future<(AnalyticsStore, String)> _leaveQueued(String? uid) async {
  final AnalyticsStore store = AnalyticsStore.memory();
  final _Run first = _Run('q-${_n++}', store, _Auth(uid), status: 503);
  await first.analytics.logEvent(name: 'level_up');
  await first.end();
  expect(await store.read(first.queueKey), contains('level_up'));
  return (store, first.name);
}

void main() {
  group('after a restart', () {
    test('another user does not send the events of the first', () async {
      final (AnalyticsStore store, String name) = await _leaveQueued('alice');
      final _Run second = _Run(name, store, _Auth('bob'));
      await second.analytics.flush();
      expect(second.sent, isEmpty);
      await second.analytics.logEvent(name: 'next');
      await second.analytics.flush();
      expect(second.sent, <String>['Bearer token-of-bob: next']);
      await second.end();
      expect(await store.read(second.queueKey), isNull);
    });

    test('the same user sends them', () async {
      final (AnalyticsStore store, String name) = await _leaveQueued('alice');
      final _Run second = _Run(name, store, _Auth('alice'));
      await second.analytics.flush();
      expect(second.sent, <String>['Bearer token-of-alice: level_up']);
      await second.end();
    });

    test('nobody signed in, then and now: sent without a token', () async {
      final (AnalyticsStore store, String name) = await _leaveQueued(null);
      final _Run second = _Run(name, store, _Auth(null));
      await second.analytics.flush();
      expect(second.sent, <String>['no token: level_up']);
      await second.end();
    });

    test('events of nobody are not sent once a user is signed in', () async {
      final (AnalyticsStore store, String name) = await _leaveQueued(null);
      final _Run second = _Run(name, store, _Auth('bob'));
      await second.analytics.flush();
      expect(second.sent, isEmpty);
      await second.end();
    });

    test(
      'an app without a token provider keeps the events of nobody',
      () async {
        final (AnalyticsStore store, String name) = await _leaveQueued(null);
        final _Run second = _Run(name, store, null);
        await second.analytics.flush();
        expect(second.sent.single, endsWith(': level_up'));
        await second.end();
      },
    );
  });

  group('a queue stored by an earlier version, which does not say for whom', () {
    /// The stored queue of [_leaveQueued] as an earlier version wrote it: without the user.
    Future<(AnalyticsStore, String)> oldFormat() async {
      final (AnalyticsStore store, String name) = await _leaveQueued('alice');
      final String key = '$name/$_measurementId/queue';
      final List<Object?> events =
          jsonDecode((await store.read(key))!) as List<Object?>;
      await store.write(
        key,
        jsonEncode(<Object?>[
          for (final Object? e in events)
            <String, Object?>{...(e! as Map<String, Object?>)}..remove('au'),
        ]),
      );
      return (store, name);
    }

    test('is dropped when a user is signed in', () async {
      final (AnalyticsStore store, String name) = await oldFormat();
      final _Run second = _Run(name, store, _Auth('alice'));
      await second.analytics.flush();
      expect(second.sent, isEmpty);
      await second.end();
      expect(await store.read(second.queueKey), isNull);
    });

    test('is sent, without a token, when nobody is signed in', () async {
      final (AnalyticsStore store, String name) = await oldFormat();
      final _Run second = _Run(name, store, _Auth(null));
      await second.analytics.flush();
      expect(second.sent, <String>['no token: level_up']);
      await second.end();
    });

    test('a stored user that is not a string matches nobody', () async {
      final (AnalyticsStore store, String name) = await _leaveQueued(null);
      final String key = '$name/$_measurementId/queue';
      await store.write(
        key,
        (await store.read(key))!.replaceAll('"au":""', '"au":null'),
      );
      final _Run second = _Run(name, store, _Auth(null));
      await second.analytics.flush();
      expect(second.sent, isEmpty);
      await second.end();
    });
  });

  group('within one run', () {
    test('a sign-in of another user drops the queued events', () async {
      final _Auth auth = _Auth('alice');
      final _Run run = _Run('q-${_n++}', AnalyticsStore.memory(), auth);
      await run.analytics.logEvent(name: 'level_up');
      auth.uid = 'bob';
      await run.analytics.flush();
      expect(run.sent, isEmpty);
      await run.analytics.logEvent(name: 'next');
      await run.analytics.flush();
      expect(run.sent, <String>['Bearer token-of-bob: next']);
      await run.end();
    });

    test(
      'an event of the new user is not sent with those of the old',
      () async {
        final _Auth auth = _Auth('alice');
        final _Run run = _Run('q-${_n++}', AnalyticsStore.memory(), auth);
        await run.analytics.logEvent(name: 'level_up');
        auth.uid = 'bob';
        await run.analytics.logEvent(name: 'next');
        expect(await run.analytics.queuedEventCount, 1);
        await run.analytics.flush();
        expect(run.sent.single, endsWith(': next'));
        await run.end();
      },
    );

    test('a user change while the token is read stops the request', () async {
      final _Auth auth = _Auth('alice')..gate = Completer<void>();
      final _Run run = _Run('q-${_n++}', AnalyticsStore.memory(), auth);
      await run.analytics.logEvent(name: 'level_up');
      // The app reads a token when the provider is installed; wait for the read of the request.
      auth.asked = Completer<void>();
      final Future<void> flushed = run.analytics.flush();
      await auth.asked.future;
      auth.uid = 'bob';
      auth.gate!.complete();
      await flushed;
      expect(run.sent, isEmpty);
      expect(await run.analytics.queuedEventCount, 0);
      await run.end();
    });
  });
}
