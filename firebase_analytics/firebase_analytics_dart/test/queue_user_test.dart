// Each queued event belongs to the Firebase user signed in when it was logged (issue #349). Over a relay
// that carries ID tokens, a request carries the token of that user only: the events of nobody go without a
// token, and those of another user wait until that user signs in again, after a restart or within a run.

import 'dart:async';
import 'dart:convert';

import 'package:firebase_analytics_dart/firebase_analytics_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

const String _measurementId = 'G-TEST1234';
final Uri _relay = Uri.parse('https://r.example/c');

int _n = 0;

/// A Firebase ID token of [uid] in the form a JWT has: GetTokenResult reads its `sub` and `firebase`.
String _jwt(String uid) {
  String part(Map<String, Object> json) =>
      base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
  return '${part(<String, Object>{'alg': 'none'})}.'
      '${part(<String, Object>{
        'sub': uid,
        'firebase': <String, Object>{'sign_in_provider': 'password'},
      })}.sig';
}

/// A signed-in user that tests can change; a null `uid` is nobody.
class _Auth extends AuthTokenProvider {
  _Auth(this._uid);

  String? _uid;

  /// When set, the next read of [uid] answers this once.
  String? _nextRead;
  bool throwOnRead = false;

  /// The token given for a uid; a plain string by default.
  String Function(String uid) tokenFor = (String uid) => 'token-of-$uid';

  /// Run once the token is chosen, before it is returned: a user change in the middle of the read.
  void Function()? afterToken;

  /// Completed by a test to let a pending token read finish; null answers at once.
  Completer<void>? gate;

  /// Completed at the first token read since it was last replaced.
  Completer<void> asked = Completer<void>();

  set uid(String? value) => _uid = value;

  @override
  String? get uid {
    if (throwOnRead) {
      throw StateError('no uid');
    }
    final String? once = _nextRead;
    if (once != null) {
      _nextRead = null;
      return once;
    }
    return _uid;
  }

  @override
  Future<GetTokenResult> getAccessToken({required bool forceRefresh}) async {
    if (!asked.isCompleted) {
      asked.complete();
    }
    await gate?.future;
    final String? user = _uid;
    if (user == null) {
      throw FirebaseNoSignedInUserException('No user is signed in.');
    }
    final GetTokenResult result = GetTokenResult(tokenFor(user));
    afterToken?.call();
    afterToken = null;
    return result;
  }

  @override
  Stream<AuthTokenChange> get onTokenChanged => const Stream.empty();
}

class _AppCheck extends AppCheckTokenProvider {
  @override
  Future<AppCheckTokenResult> getToken({required bool forceRefresh}) async =>
      AppCheckTokenResult('app-check');

  @override
  Stream<AppCheckTokenResult> get onTokenChanged => const Stream.empty();
}

class _Host implements FirebaseAppHost {
  @override
  bool isCurrent = true;
}

/// A memory store whose reads of the key that ends with [failRead] fail.
class _Store implements AnalyticsStore {
  final AnalyticsStore _inner = AnalyticsStore.memory();
  String? failRead;

  @override
  Future<String?> read(String key) async {
    final String? failing = failRead;
    if (failing != null && key.endsWith(failing)) {
      throw StateError('busy');
    }
    return _inner.read(key);
  }

  @override
  Future<void> write(String key, String? value) => _inner.write(key, value);
}

/// One run of the program: an app named [name] with the given auth provider, over [store].
class _Run {
  _Run(
    this.name,
    this.store,
    _Auth? auth, {
    this.status = 204,
    AnalyticsTransport? transport,
    FirebaseAppHost? host,
    DateTime Function()? clock,
  }) {
    app = FirebaseApp.withOptions(
      const FirebaseOptions(apiKey: 'k', appId: '1:1:web:a', projectId: 'p'),
      name: name,
      host: host,
    );
    if (auth != null) {
      app.authProvider = auth;
    }
    app.appCheckProvider = _AppCheck();
    analytics = FirebaseAnalytics.test(
      app,
      measurementId: _measurementId,
      transport: transport ?? AnalyticsTransport.relay(_relay),
      store: store,
      clock: clock,
      onWarning: warnings.add,
      httpClient: MockClient((http.Request r) async {
        requests.add(r);
        return http.Response('', answer?.call(r) ?? status);
      }),
    );
  }

  final String name;
  final AnalyticsStore store;
  int status;
  int Function(http.Request)? answer;
  late final FirebaseApp app;
  late final FirebaseAnalytics analytics;
  final List<http.Request> requests = <http.Request>[];
  final List<AnalyticsWarning> warnings = <AnalyticsWarning>[];

  String get queueKey => '$name/$_measurementId/queue2';
  String get legacyQueueKey => '$name/$_measurementId/queue';

  /// Each answered request: the `Authorization` header (or `no token`), then the names of its events.
  List<String> get sent => <String>[
    for (final http.Request r in requests)
      '${r.headers['Authorization'] ?? 'no token'}: ${<String>[for (final Object? e in (jsonDecode(r.body) as Map<String, Object?>)['events']! as List<Object?>) (e! as Map<String, Object?>)['name']! as String].join(', ')}',
  ];

  Future<void> end() async {
    await analytics.close();
    await app.delete();
  }
}

/// Logs [events] for [uid] (null: nobody) in a run whose endpoint is down, and ends that run; returns the
/// store and the app name for the next run.
Future<(AnalyticsStore, String)> _leaveQueued(
  String? uid, {
  List<String> events = const <String>['level_up'],
  AnalyticsStore? store,
  String? name,
}) async {
  final AnalyticsStore s = store ?? AnalyticsStore.memory();
  final _Run first = _Run(name ?? 'q-${_n++}', s, _Auth(uid), status: 503);
  for (final String e in events) {
    await first.analytics.logEvent(name: e);
  }
  await first.end();
  return (s, first.name);
}

void main() {
  group('after a restart', () {
    test('another user does not send the events of the first, which wait '
        'for their user', () async {
      final (AnalyticsStore store, String name) = await _leaveQueued('alice');
      final _Run bob = _Run(name, store, _Auth('bob'));
      await bob.analytics.logEvent(name: 'next');
      await bob.analytics.flush();
      expect(bob.sent, <String>['Bearer token-of-bob: next']);
      expect(bob.warnings.whereType<EventsHeldForUser>().single.count, 1);
      await bob.end();
      expect(await store.read(bob.queueKey), contains('"au":"alice"'));

      final _Run alice = _Run(name, store, _Auth('alice'));
      await alice.analytics.flush();
      expect(alice.sent, <String>['Bearer token-of-alice: level_up']);
      await alice.end();
    });

    test('the same user sends them', () async {
      final (AnalyticsStore store, String name) = await _leaveQueued('alice');
      final _Run second = _Run(name, store, _Auth('alice'));
      await second.analytics.flush();
      expect(second.sent, <String>['Bearer token-of-alice: level_up']);
      await second.end();
    });

    test('a provider that restores its user after the client loaded', () async {
      final (AnalyticsStore store, String name) = await _leaveQueued('alice');
      final _Auth auth = _Auth(null);
      final _Run second = _Run(name, store, auth);
      expect(await second.analytics.queuedEventCount, 1);
      await second.analytics.flush();
      expect(second.sent, isEmpty);
      auth.uid = 'alice';
      await second.analytics.flush();
      expect(second.sent, <String>['Bearer token-of-alice: level_up']);
      await second.end();
    });

    test('events of nobody go without a token while a user is signed in, '
        'with App Check', () async {
      final (AnalyticsStore store, String name) = await _leaveQueued(null);
      final _Run second = _Run(name, store, _Auth('bob'));
      await second.analytics.flush();
      expect(second.sent, <String>['no token: level_up']);
      expect(
        second.requests.single.headers['X-Firebase-AppCheck'],
        'app-check',
      );
      await second.end();
    });

    test('a restart after a user change: each user sends their own', () async {
      final AnalyticsStore store = AnalyticsStore.memory();
      final String name = 'q-${_n++}';
      final _Auth auth = _Auth('alice');
      final _Run first = _Run(name, store, auth, status: 503);
      await first.analytics.logEvent(name: 'of_alice');
      auth.uid = 'bob';
      await first.analytics.logEvent(name: 'of_bob');
      await first.end();
      expect(
        first.sent.where((String s) => s.contains('of_alice')),
        everyElement(startsWith('Bearer token-of-alice:')),
      );

      final _Run bob = _Run(name, store, _Auth('bob'));
      await bob.analytics.flush();
      expect(bob.sent, <String>['Bearer token-of-bob: of_bob']);
      await bob.end();
      final _Run alice = _Run(name, store, _Auth('alice'));
      await alice.analytics.flush();
      expect(alice.sent, <String>['Bearer token-of-alice: of_alice']);
      await alice.end();
    });
  });

  group('a queue stored by an earlier version, which does not say for whom', () {
    Future<(AnalyticsStore, String)> oldFormat() async {
      final (AnalyticsStore store, String name) = await _leaveQueued('alice');
      final String key = '$name/$_measurementId/queue2';
      final String queue = (await store.read(key))!;
      await store.write(key, null);
      // An earlier version kept the same list under `queue`; one written after a downgrade may even hold
      // a user, which is not trusted there.
      await store.write('$name/$_measurementId/queue', queue);
      return (store, name);
    }

    test('goes without a token while a user is signed in, and moves to the '
        'new key', () async {
      final (AnalyticsStore store, String name) = await oldFormat();
      final _Run second = _Run(name, store, _Auth('alice'), status: 503);
      await second.analytics.flush();
      expect(second.sent, <String>['no token: level_up']);
      await second.end();
      expect(await store.read(second.legacyQueueKey), isNull);
      expect(await store.read(second.queueKey), contains('level_up'));
      expect(await store.read(second.queueKey), isNot(contains('"au"')));
    });

    test('a stored user that is not a string is not known: no token', () async {
      final (AnalyticsStore store, String name) = await _leaveQueued('alice');
      final String key = '$name/$_measurementId/queue2';
      await store.write(
        key,
        (await store.read(key))!.replaceAll('"au":"alice"', '"au":7'),
      );
      final _Run second = _Run(name, store, _Auth('alice'));
      await second.analytics.flush();
      expect(second.sent, <String>['no token: level_up']);
      await second.end();
    });
  });

  group('within one run', () {
    test('a sign-in of another user holds the queued events until the first '
        'returns', () async {
      final _Auth auth = _Auth('alice');
      final _Run run = _Run('q-${_n++}', AnalyticsStore.memory(), auth);
      await run.analytics.logEvent(name: 'level_up');
      auth.uid = 'bob';
      await run.analytics.flush();
      expect(run.sent, isEmpty);
      await run.analytics.logEvent(name: 'next');
      await run.analytics.flush();
      expect(run.sent, <String>['Bearer token-of-bob: next']);
      expect(await run.analytics.queuedEventCount, 1);
      auth.uid = 'alice';
      await run.analytics.flush();
      expect(run.sent.last, 'Bearer token-of-alice: level_up');
      await run.end();
    });

    test('a user change between a failed request and the retry', () async {
      final _Auth auth = _Auth('alice');
      final _Run run = _Run(
        'q-${_n++}',
        AnalyticsStore.memory(),
        auth,
        status: 503,
      );
      await run.analytics.logEvent(name: 'level_up');
      await run.analytics.flush();
      expect(run.sent, <String>['Bearer token-of-alice: level_up']);
      auth.uid = 'bob';
      run.status = 204;
      await run.analytics.flush();
      expect(run.sent, hasLength(1));
      await run.end();
    });

    test('the flush of close after a user change sends nothing of the old '
        'user', () async {
      final _Auth auth = _Auth('alice');
      final AnalyticsStore store = AnalyticsStore.memory();
      final _Run run = _Run('q-${_n++}', store, auth);
      await run.analytics.logEvent(name: 'level_up');
      auth.uid = 'bob';
      await run.end();
      expect(run.sent, isEmpty);
      expect(await store.read(run.queueKey), contains('"au":"alice"'));
    });

    test('A, then B during the token read, then A again: not sent with B\'s '
        'token', () async {
      final _Auth auth = _Auth('alice')..gate = Completer<void>();
      final _Run run = _Run('q-${_n++}', AnalyticsStore.memory(), auth);
      await run.analytics.logEvent(name: 'level_up');
      // The app reads a token when the provider is installed; wait for the read of the request.
      auth.asked = Completer<void>();
      final Future<void> flushed = run.analytics.flush();
      await auth.asked.future;
      // Bob's token, then Alice again at once: only the read right after the token sees Bob.
      auth
        ..uid = 'bob'
        ..afterToken = () {
          auth
            .._nextRead = 'bob'
            ..uid = 'alice';
        };
      auth.gate!.complete();
      await flushed;
      expect(run.sent, isEmpty);
      expect(await run.analytics.queuedEventCount, 1);
      await run.end();
    });

    test('a Firebase ID token of another user than the uid says', () async {
      final _Auth auth = _Auth('alice')..tokenFor = (String _) => _jwt('bob');
      final _Run run = _Run('q-${_n++}', AnalyticsStore.memory(), auth);
      await run.analytics.logEvent(name: 'level_up');
      await run.analytics.flush();
      expect(run.sent, isEmpty);
      auth.tokenFor = _jwt;
      await run.analytics.flush();
      expect(run.sent, <String>['Bearer ${_jwt('alice')}: level_up']);
      await run.end();
    });

    test('a uid that throws: a warning, and events without a token', () async {
      final _Auth auth = _Auth('alice')..throwOnRead = true;
      final _Run run = _Run('q-${_n++}', AnalyticsStore.memory(), auth);
      await run.analytics.logEvent(name: 'a');
      await run.analytics.logEvent(name: 'b');
      await run.analytics.flush();
      expect(run.sent, <String>['no token: a, b']);
      expect(run.warnings.whereType<UserUnreadable>(), hasLength(1));
      await run.end();
    });
  });

  test('a sign-out while the token is read holds the event', () async {
    final _Auth auth = _Auth('alice')..gate = Completer<void>();
    final _Run run = _Run('q-${_n++}', AnalyticsStore.memory(), auth);
    await run.analytics.logEvent(name: 'a');
    auth.asked = Completer<void>();
    final Future<void> flushed = run.analytics.flush();
    await auth.asked.future;
    auth.uid = null;
    auth.gate!.complete();
    await flushed;
    expect(run.sent, isEmpty);
    expect(await run.analytics.queuedEventCount, 1);
    await run.end();
  });

  test('nobody, then a user while the request is made, then nobody: no '
      'token', () async {
    final _Auth auth = _Auth(null);
    final _Run run = _Run('q-${_n++}', AnalyticsStore.memory(), auth);
    await run.analytics.logEvent(name: 'a');
    auth
      ..uid = 'alice'
      ..asked = Completer<void>();
    await run.analytics.flush();
    auth.uid = null;
    expect(auth.asked.isCompleted, isFalse, reason: 'no token is read');
    expect(run.sent, <String>['no token: a']);
    await run.end();
  });

  test('the events of nobody that a relay refuses do not hold back those of '
      'the user, and are retried later', () async {
    final _Auth auth = _Auth(null);
    final _Run run = _Run('q-${_n++}', AnalyticsStore.memory(), auth);
    run.answer = (http.Request r) =>
        r.headers.containsKey('Authorization') ? 204 : 401;
    await run.analytics.logEvent(name: 'of_nobody');
    auth.uid = 'alice';
    await run.analytics.logEvent(name: 'of_alice');
    await run.analytics.flush();
    expect(run.sent, <String>[
      'no token: of_nobody',
      'Bearer token-of-alice: of_alice',
    ]);
    expect(await run.analytics.queuedEventCount, 1);
    await run.end();
  });

  test('held events do not count towards a full batch', () async {
    final _Auth auth = _Auth('alice');
    final _Run run = _Run('q-${_n++}', AnalyticsStore.memory(), auth);
    for (int i = 0; i < 24; i++) {
      await run.analytics.logEvent(name: 'a');
    }
    auth.uid = 'bob';
    await run.analytics.logEvent(name: 'b');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(run.sent, isEmpty, reason: 'b waits for the batch delay');
    await run.end();
  });

  test('a held event expires after 72 hours, with the warning', () async {
    final (AnalyticsStore store, String name) = await _leaveQueued('alice');
    final _Run later = _Run(
      name,
      store,
      _Auth('bob'),
      clock: () => DateTime.now().add(const Duration(hours: 73)),
    );
    await later.analytics.flush();
    expect(later.warnings.whereType<EventsExpired>(), hasLength(1));
    expect(await later.analytics.queuedEventCount, 0);
    await later.end();
  });

  group('held events and the closes that drop', () {
    /// A run of Bob that read a held event of Alice and one of the earlier format from [store].
    Future<_Run> holding({
      _Store? store,
      FirebaseAppHost? host,
      String? uid = 'bob',
    }) async {
      final _Store s = store ?? _Store();
      final (_, String name) = await _leaveQueued('alice', store: s);
      final String queue = (await s.read('$name/$_measurementId/queue2'))!;
      await s.write('$name/$_measurementId/queue', queue);
      return _Run(name, s, _Auth(uid), status: 503, host: host);
    }

    Future<void> expectDropped(_Run run) async {
      expect(await run.store.read(run.queueKey), isNull);
      expect(await run.store.read(run.legacyQueueKey), isNull);
    }

    test('close(flush: false), nothing read before', () async {
      final _Run run = await holding();
      await run.analytics.close(flush: false);
      expect(run.sent, isEmpty);
      await expectDropped(run);
    });

    test('close(keepUnsent: false)', () async {
      final _Run run = await holding();
      await run.analytics.close(keepUnsent: false);
      await expectDropped(run);
    });

    test('close(keepUnsent: false) while the app is deleted', () async {
      final _Run run = await holding();
      await run.analytics.queuedEventCount;
      final Future<void> closing = run.analytics.close(keepUnsent: false);
      await run.app.delete();
      await closing;
      await expectDropped(run);
    });

    test('close() keeps them', () async {
      final _Run run = await holding();
      await run.analytics.close();
      expect(await run.store.read(run.queueKey), contains('"au":"alice"'));
    });

    test('an app deleted with no host keeps them, and keeps what was not '
        'saved yet', () async {
      final _Run run = await holding();
      await run.analytics.logEvent(name: 'unsaved');
      await run.app.delete();
      await run.analytics.close();
      expect(await run.store.read(run.queueKey), contains('"au":"alice"'));
      expect(await run.store.read(run.queueKey), contains('unsaved'));
    });

    test(
      'an app that outlived its host drops them when it is deleted',
      () async {
        final _Host host = _Host();
        final _Run run = await holding(host: host);
        await run.analytics.queuedEventCount;
        host.isCurrent = false;
        await run.app.delete();
        await run.analytics.close();
        await expectDropped(run);
      },
    );

    for (final bool done in <bool>[false, true]) {
      test('a client that closed by itself, then close(flush: false) '
          '(${done ? 'after' : 'during'} the first close)', () async {
        final _Run run = await holding();
        await run.app.delete();
        // The event of onDeleteApp.
        await Future<void>.delayed(Duration.zero);
        expect(run.analytics.isClosed, isTrue);
        if (done) {
          await run.analytics.close();
          expect(await run.store.read(run.queueKey), isNotNull);
        }
        await run.analytics.close(flush: false);
        await expectDropped(run);
      });
    }

    for (final String key in <String>['state', 'queue', 'queue2']) {
      test('close(flush: false) when "$key" could not be read', () async {
        final _Store store = _Store();
        final _Run run = await holding(store: store);
        store.failRead = '/$key';
        await run.analytics.close(flush: false);
        store.failRead = null;
        await expectDropped(run);
      });
    }

    test('resetAnalyticsData', () async {
      final _Run run = await holding();
      await run.analytics.resetAnalyticsData();
      await expectDropped(run);
      await run.end();
    });
  });

  group('a transport that carries no ID token has no rules per user', () {
    for (final (String label, AnalyticsTransport transport)
        in <(String, AnalyticsTransport)>[
          ('direct', AnalyticsTransport.direct(apiSecret: 's')),
          ('gtag', AnalyticsTransport.gtag(measurementId: _measurementId)),
        ]) {
      test(label, () async {
        final _Auth auth = _Auth('alice');
        final _Run run = _Run(
          'q-${_n++}',
          AnalyticsStore.memory(),
          auth,
          transport: transport,
        );
        await run.analytics.logEvent(name: 'of_alice');
        auth.uid = 'bob';
        await run.analytics.logEvent(name: 'of_bob');
        await run.analytics.flush();
        expect(await run.analytics.queuedEventCount, 0);
        expect(run.requests, hasLength(1));
        expect(
          run.requests.single.headers.containsKey('Authorization'),
          isFalse,
        );
        expect(run.warnings, isEmpty);
        await run.end();
      });

      test('$label: a refusal ends the pass', () async {
        final _Run run = _Run(
          'q-${_n++}',
          AnalyticsStore.memory(),
          _Auth('alice'),
          transport: transport,
          status: 403,
        );
        await run.analytics.logEvent(name: 'a');
        await run.analytics.flush();
        expect(run.requests, hasLength(1));
        await run.end();
      });
    }
  });
}
