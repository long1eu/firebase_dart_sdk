// No event goes out with, or labelled as, a user other than the one signed in when the app called log; and a
// client that is over does not touch the stored queue of the client after it. The switches of user come
// without awaiting the call before, and at every point where the client waits.

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_analytics_dart/firebase_analytics_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

const String _id = 'G-TEST1234';
int _n = 0;

String _jwt(String uid) {
  String part(Map<String, Object> json) =>
      base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
  return '${part(<String, Object>{'alg': 'none'})}.'
      '${part(<String, Object>{
        'sub': uid,
        'firebase': <String, Object>{'sign_in_provider': 'password'},
      })}.sig';
}

String _opaque(String uid) => 'token-of-$uid';

/// Where a client waits, in the order a request meets them.
enum _At {
  /// The App Check token is read.
  appCheck,

  /// The ID token was asked for, and the provider has not chosen it.
  asked,

  /// The provider has chosen the token, and has not returned it.
  chosen,

  /// The token is there; the client waits for its turn, behind a store write.
  turn,

  /// The request is on the wire.
  wire,
}

/// Stops the run at the points given, one after the other.
class _Stops {
  final Map<_At, Completer<void>> reached = <_At, Completer<void>>{};
  final Map<_At, Completer<void>> release = <_At, Completer<void>>{};

  void stopAt(_At at) {
    reached[at] = Completer<void>();
    release[at] = Completer<void>();
  }

  Future<void> pass(_At at) async {
    final Completer<void>? here = reached[at];
    if (here != null && !here.isCompleted) {
      here.complete();
    }
    await release[at]?.future;
  }

  void go(_At at) {
    if (!release[at]!.isCompleted) {
      release[at]!.complete();
    }
  }
}

class _Auth extends AuthTokenProvider {
  _Auth(this.user, {this.stops});

  String? user;
  String Function(String uid) token = _jwt;
  final _Stops? stops;

  /// Whether the requests stop at the points; off while the app asks for the first token.
  bool armed = false;

  @override
  String? get uid => user;

  @override
  Future<IdTokenResult> getAccessToken({required bool forceRefresh}) async {
    if (armed) {
      await stops?.pass(_At.asked);
    }
    final String? uid = user;
    if (uid == null) {
      throw FirebaseNoSignedInUserException('No user is signed in.');
    }
    final IdTokenResult result = IdTokenResult(token(uid));
    if (armed) {
      await stops?.pass(_At.chosen);
    }
    return result;
  }

  @override
  Stream<AuthTokenChange> get onTokenChanged => const Stream.empty();
}

/// A provider without users, as OAuthTokenProvider: a token and no uid.
class _ServiceAccount extends AuthTokenProvider {
  @override
  String? get uid => null;

  @override
  Future<IdTokenResult> getAccessToken({required bool forceRefresh}) async =>
      IdTokenResult('service-account-token');

  @override
  Stream<AuthTokenChange> get onTokenChanged => const Stream.empty();
}

class _AppCheck extends AppCheckTokenProvider {
  _AppCheck(this.stops);
  final _Stops? stops;

  @override
  Future<AppCheckTokenResult> getToken({required bool forceRefresh}) async {
    await stops?.pass(_At.appCheck);
    return AppCheckTokenResult('app-check');
  }

  @override
  Stream<AppCheckTokenResult> get onTokenChanged => const Stream.empty();
}

class _Store implements AnalyticsStore {
  _Store([Map<String, String>? values]) : values = values ?? <String, String>{};
  final Map<String, String> values;

  /// The next write of a key that ends with this waits for [gate].
  String? hold;
  String? holdRead;
  Completer<void> gate = Completer<void>();
  Completer<void> held = Completer<void>();
  String? failWrite;
  int reads = 0;

  Future<void> _wait() {
    held.complete();
    return gate.future;
  }

  void holdWrites(String key) {
    hold = key;
    gate = Completer<void>();
    held = Completer<void>();
  }

  @override
  Future<String?> read(String key) async {
    reads++;
    if (holdRead != null && key.endsWith(holdRead!)) {
      holdRead = null;
      await _wait();
    }
    return values[key];
  }

  @override
  Future<void> write(String key, String? value) async {
    if (hold != null && key.endsWith(hold!)) {
      hold = null;
      await _wait();
    }
    if (failWrite != null && key.endsWith(failWrite!)) {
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
  _Run(
    this.name,
    this.store,
    AuthTokenProvider auth, {
    _Stops? stops,
    this.status = 204,
    FirebaseApp? on,
    bool fixed = false,
  }) {
    app =
        on ??
        FirebaseApp.withOptions(
          const FirebaseOptions(
            apiKey: 'k',
            appId: '1:1:web:a',
            projectId: 'p',
          ),
          name: name,
        );
    app.authProvider = auth;
    app.appCheckProvider = _AppCheck(stops);
    addTearDown(() => app.delete());
    analytics = FirebaseAnalytics.test(
      app,
      measurementId: _id,
      transport: AnalyticsTransport.relay(Uri.parse('https://r.example/c')),
      options: const AnalyticsOptions(batchDelay: Duration(hours: 1)),
      store: store,
      onWarning: warnings.add,
      clock: fixed ? () => DateTime.utc(2026, 11, 30) : null,
      random: fixed ? Random(1) : null,
      httpClient: MockClient((http.Request r) async {
        await stops?.pass(_At.wire);
        final int answered = answer?.call(r) ?? status;
        await slow?.future;
        sent.add(
          '${r.headers['Authorization']?.substring(7) ?? 'no token'}: '
          '${<Object?>[for (final Object? e in (jsonDecode(r.body) as Map<String, Object?>)['events']! as List<Object?>) (e! as Map<String, Object?>)['name']].join(',')}',
        );
        ids.add((jsonDecode(r.body) as Map<String, Object?>)['user_id']);
        return http.Response('', answered);
      }),
    );
  }

  final String name;
  final _Store store;
  int status;
  int Function(http.Request)? answer;
  Completer<void>? slow;
  late final FirebaseApp app;
  late final FirebaseAnalytics analytics;

  /// Each request: its token (or `no token`) and the names of its events.
  final List<String> sent = <String>[];
  final List<Object?> ids = <Object?>[];
  final List<AnalyticsWarning> warnings = <AnalyticsWarning>[];

  String get queueKey => '$name/$_id/queue2';
  String get legacyKey => '$name/$_id/queue';
  String get stored => '${store.values[queueKey]}${store.values[legacyKey]}'
      .replaceAll('null', '');
}

String _name() => 'wu-${_n++}';

/// What `e`, logged by [uid], may be sent as.
String _line(String? uid, {String event = 'e'}) =>
    uid == null ? 'no token: $event' : '${_jwt(uid)}: $event';

Future<void> _settle() => Future<void>.delayed(const Duration(milliseconds: 5));

/// What a call throws on a client that found another one in use on its stored queue.
final Matcher _inUse = throwsA(
  isA<FirebaseAnalyticsException>().having(
    (FirebaseAnalyticsException e) => e.errorCode,
    'errorCode',
    AnalyticsErrorCode.clientInUse,
  ),
);

void main() {
  // The user changes: the user at the call, and those signed in after it.
  const List<(String?, List<String?>)> switches = <(String?, List<String?>)>[
    ('alice', <String?>['bob']),
    ('bob', <String?>['alice']),
    (null, <String?>['bob']),
    ('alice', <String?>[null]),
    ('alice', <String?>['bob', 'alice']),
    (null, <String?>['bob', null]),
  ];

  group('the user at the call:', () {
    for (final (String entry, Future<void> Function(FirebaseAnalytics) log)
        in <(String, Future<void> Function(FirebaseAnalytics))>[
          ('logEvent', (FirebaseAnalytics a) => a.logEvent(name: 'e')),
          (
            'logScreenView',
            (FirebaseAnalytics a) => a.logScreenView(screenName: 's'),
          ),
        ]) {
      for (final String wait in <String>[
        'nothing',
        'the first load',
        'a store write',
        'a slow read of the store',
      ]) {
        for (final (String? from, List<String?> to) in switches) {
          test('$entry behind $wait, not awaited: $from, then '
              '${to.join(', then ')}', () async {
            final _Auth auth = _Auth(from);
            final _Store store = _Store();
            final _Run run = _Run(_name(), store, auth);
            if (wait == 'a slow read of the store') {
              store.holdRead = '/state';
            } else if (wait != 'the first load') {
              await run.analytics.queuedEventCount;
            }
            if (wait == 'a store write') {
              store.holdWrites('/state');
              unawaited(run.analytics.setUserProperty(name: 'a', value: 'b'));
              await store.held.future;
            }
            final Future<void> logged = log(run.analytics);
            for (final String? user in to) {
              auth.user = user;
              await Future<void>.value();
            }
            if (wait == 'a slow read of the store' || wait == 'a store write') {
              await _settle();
              store.gate.complete();
            }
            await logged;
            await run.analytics.flush();
            final String event = entry == 'logEvent' ? 'e' : 'page_view';
            expect(run.sent, <String>[
              if (from == null || to.last == from) _line(from, event: event),
            ]);
            // And its own user gets it, if it waited.
            auth.user = from;
            await run.analytics.flush();
            expect(run.sent, <String>[_line(from, event: event)]);
          });
        }
      }
    }

    test('an integration says who called', () async {
      final _Auth auth = _Auth('alice');
      final _Run run = _Run(_name(), _Store(), auth);
      final AnalyticsEventUser user = AnalyticsEventUser.of(() => auth);
      expect('$user', isNot(contains('alice')));
      auth.user = 'bob';
      await run.analytics.logEvent(name: 'e', user: user);
      await run.analytics.logScreenView(screenName: 's', user: user);
      await run.analytics.logEvent(name: 'u', user: AnalyticsEventUser.unknown);
      await run.analytics.flush();
      expect(run.sent, <String>['no token: u']);
      auth.user = 'alice';
      await run.analytics.flush();
      expect(run.sent.last, _line('alice', event: 'e,page_view'));
    });

    test('setUserId after it, not awaited, does not relabel it', () async {
      final _Store store = _Store();
      final _Run run = _Run(_name(), store, _Auth(null));
      store.holdRead = '/state';
      unawaited(run.analytics.setUserId(id: 'alice'));
      unawaited(run.analytics.logEvent(name: 'a'));
      unawaited(run.analytics.setUserId(id: 'bob'));
      unawaited(run.analytics.logEvent(name: 'b'));
      await store.held.future;
      store.gate.complete();
      await run.analytics.queuedEventCount;
      await run.analytics.flush();
      expect(run.sent, <String>['no token: a', 'no token: b']);
      expect(run.ids, <Object?>['alice', 'bob']);
    });
  });

  group('while a request is made:', () {
    Future<void> check(
      String Function(String) token,
      String? from,
      String? other,
      _At out,
      _At? back,
    ) async {
      final _Stops stops = _Stops()..stopAt(out);
      if (back != null) {
        stops.stopAt(back);
      }
      final _Auth auth = _Auth(from, stops: stops)..token = token;
      final _Store store = _Store();
      final _Run run = _Run(_name(), store, auth, stops: stops);
      String line(String? uid) =>
          uid == null ? 'no token: e' : '${token(uid)}: e';
      await run.analytics.logEvent(name: 'e');
      auth.armed = true;
      // The turn is a store write that holds the lock of the client from the moment the token is chosen.
      if (out == _At.turn || back == _At.turn) {
        stops.stopAt(_At.chosen);
      }
      final Future<void> flushed = run.analytics.flush();
      Future<bool> arrive(_At at) async {
        if (at == _At.turn) {
          final Object? chosen = await Future.any(<Future<Object?>>[
            stops.reached[_At.chosen]!.future.then((_) => true),
            flushed,
          ]);
          if (chosen != true) {
            return false;
          }
          store.holdWrites('/state');
          unawaited(run.analytics.setUserProperty(name: 'a', value: 'b'));
          await store.held.future;
          stops.go(_At.chosen);
          await _settle();
          return true;
        }
        final Object? first = await Future.any(<Future<Object?>>[
          stops.reached[at]!.future.then((_) => at),
          flushed,
        ]);
        return first == at;
      }

      Future<void> leave(_At at) async {
        if (at == _At.turn) {
          store.gate.complete();
        } else {
          // A turn still to come holds the chosen token until it is there.
          if (!(at == _At.chosen && back == _At.turn)) {
            stops.go(at);
          }
        }
        await Future<void>.value();
      }

      if (await arrive(out)) {
        auth.user = other;
        await leave(out);
        if (back != null && await arrive(back)) {
          auth.user = from;
          await leave(back);
        }
      }
      for (final _At at in stops.release.keys) {
        stops.go(at);
      }
      await flushed;
      // Delivered as its own user's, or not at all.
      expect(run.sent, anyOf(isEmpty, <String>[line(from)]));
      if (back == null && out != _At.wire && from != null) {
        expect(run.sent, isEmpty, reason: '$from is not signed in');
      }
      auth.user = from;
      await run.analytics.flush();
      expect(run.sent, <String>[line(from)], reason: 'and it is delivered');
    }

    for (final (String? from, String? other) in const <(String?, String?)>[
      ('alice', 'bob'),
      ('bob', 'alice'),
      ('alice', null),
      (null, 'bob'),
    ]) {
      for (final _At out in _At.values) {
        if (from == null && out != _At.appCheck && out != _At.wire) {
          continue; // The events of nobody read no token.
        }
        test('$from, then $other, at ${out.name}', () async {
          await check(_jwt, from, other, out, null);
          await check(_opaque, from, other, out, null);
        });
        for (final _At back in _At.values) {
          if (back.index <= out.index ||
              (from == null && back != _At.wire) ||
              (out == _At.chosen && back == _At.turn)) {
            continue;
          }
          test('$from, then $other at ${out.name}, then $from again at '
              '${back.name}', () async {
            await check(_jwt, from, other, out, back);
            // A user who comes and goes inside getAccessToken shows only in a token that names its user.
            if (!(out == _At.asked && back == _At.chosen)) {
              await check(_opaque, from, other, out, back);
            }
          });
        }
      }
    }

    // The points are in time, not in the order of the reads of uid: the token is chosen for, and comes back
    // under, bob, and alice is back before the client gets its turn.
    test('ABA around the end of the token read, opaque token', () async {
      final _Stops stops = _Stops()
        ..stopAt(_At.asked)
        ..stopAt(_At.chosen);
      final _Auth auth = _Auth('alice', stops: stops)..token = _opaque;
      final _Store store = _Store();
      final _Run run = _Run(_name(), store, auth, stops: stops);
      await run.analytics.logEvent(name: 'e');
      auth.armed = true;
      final Future<void> flushed = run.analytics.flush();
      await stops.reached[_At.asked]!.future;
      auth.user = 'bob';
      stops.go(_At.asked);
      await stops.reached[_At.chosen]!.future;
      store.holdWrites('/state');
      unawaited(run.analytics.setUserProperty(name: 'a', value: 'b'));
      await store.held.future;
      stops.go(_At.chosen);
      await _settle();
      expect(run.sent, isEmpty);
      auth.user = 'alice';
      store.gate.complete();
      await flushed;
      expect(run.sent, isEmpty);
      await run.analytics.flush();
      expect(run.sent, <String>['token-of-alice: e']);
    });

    test(
      'the events of a user who is not signed in ask for no token',
      () async {
        final _Stops stops = _Stops()..stopAt(_At.asked);
        final _Auth auth = _Auth('alice', stops: stops);
        final _Run run = _Run(_name(), _Store(), auth, stops: stops);
        await run.analytics.logEvent(name: 'e');
        auth
          ..armed = true
          ..user = 'bob';
        await run.analytics.flush();
        expect(stops.reached[_At.asked]!.isCompleted, isFalse);
        expect(run.warnings.whereType<EventsHeldForUser>(), hasLength(1));
      },
    );

    test('bob signs in between a 503 and the retry of the timer', () {
      fakeAsync((FakeAsync time) {
        final _Auth auth = _Auth('alice');
        final _Run run = _Run(_name(), _Store(), auth, status: 503);
        unawaited(run.analytics.logEvent(name: 'e'));
        time.flushMicrotasks();
        unawaited(run.analytics.flush());
        time.elapse(Duration.zero);
        expect(run.sent, <String>[_line('alice')]);
        auth.user = 'bob';
        run.status = 204;
        time.elapse(const Duration(minutes: 10));
        expect(run.sent, hasLength(1));
        unawaited(run.app.delete());
        time.elapse(const Duration(minutes: 1));
      });
    });
  });

  group('the events of two users are never in one request:', () {
    for (final (String? a, String? b) in const <(String?, String?)>[
      (null, 'alice'),
      ('alice', null),
    ]) {
      test('$a, then $b, in one flush', () async {
        final _Auth auth = _Auth(a);
        final _Run run = _Run(_name(), _Store(), auth);
        unawaited(run.analytics.logEvent(name: 'a'));
        auth.user = b;
        unawaited(run.analytics.logEvent(name: 'b'));
        auth.user = 'alice';
        await run.analytics.queuedEventCount;
        await run.analytics.flush();
        expect(run.sent, <String>[_line(a, event: 'a'), _line(b, event: 'b')]);
      });

      test('$a, then $b, read from the store by a later run', () async {
        final _Auth auth = _Auth(a);
        final _Run run = _Run(_name(), _Store(), auth, status: 503);
        await run.analytics.logEvent(name: 'a');
        auth.user = b;
        await run.analytics.logEvent(name: 'b');
        await run.analytics.close();
        await run.app.delete();
        final _Run next = _Run(run.name, run.store, _Auth('alice'));
        await next.analytics.flush();
        expect(next.sent, <String>[_line(a, event: 'a'), _line(b, event: 'b')]);
      });
    }
  });

  test('a queue of an earlier version that names a user is dropped: it goes '
      'with no token and with nobody\'s, whoever is signed in', () async {
    for (final String who in <String>['alice', 'bob']) {
      final _Run run = _Run(_name(), _Store(), _Auth('alice'), status: 503);
      await run.analytics.logEvent(name: 'e');
      await run.analytics.close();
      await run.app.delete();
      final String queue = run.store.values.remove(run.queueKey)!;
      expect(queue, contains('"au":"alice"'));
      run.store.values[run.legacyKey] = queue;
      final _Run next = _Run(run.name, run.store, _Auth(who));
      await next.analytics.logEvent(name: 'own');
      await next.analytics.flush();
      expect(next.sent, <String>[_line(who, event: 'own')]);
      expect(next.warnings.whereType<StoredEventsDropped>(), hasLength(1));
      await next.analytics.close();
      expect(run.store.values.containsKey(run.legacyKey), isFalse);
      expect(run.store.values.toString(), isNot(contains('"n":"e"')));
    }
  });

  test('a provider without users authenticates no event: the token of a '
      'service account is not sent', () async {
    final _Run run = _Run(_name(), _Store(), _ServiceAccount());
    run.answer = (http.Request r) =>
        r.headers.containsKey('Authorization') ? 204 : 403;
    await run.analytics.logEvent(name: 'e');
    await run.analytics.flush();
    // What a relay that demands a caller does with it.
    expect(run.sent, <String>['no token: e']);
    expect(await run.analytics.queuedEventCount, 1);
    expect(run.warnings.whereType<EndpointRefused>(), hasLength(1));
  });

  group('no user holds another up:', () {
    void fake(
      String name,
      void Function(FakeAsync time, _Auth auth, _Run run) body,
    ) => test(name, () {
      fakeAsync((FakeAsync time) {
        final _Auth auth = _Auth(null);
        final _Run run = _Run(_name(), _Store(), auth);
        body(time, auth, run);
        unawaited(run.analytics.close());
        unawaited(run.app.delete());
        time.elapse(const Duration(minutes: 1));
      });
    });

    void log(FakeAsync time, _Run run, String event) {
      unawaited(run.analytics.logEvent(name: event));
      time.flushMicrotasks();
    }

    void flush(FakeAsync time, _Run run) {
      unawaited(run.analytics.flush());
      time.elapse(Duration.zero);
    }

    for (final bool deliveredFirst in <bool>[false, true]) {
      fake('nobody refused and alice delivered '
          '${deliveredFirst ? '(alice first)' : '(nobody first)'}: nobody is '
          'retried', (FakeAsync time, _Auth auth, _Run run) {
        bool accepts = false;
        run.answer = (http.Request r) =>
            accepts || r.headers.containsKey('Authorization') ? 204 : 401;
        auth.user = deliveredFirst ? 'alice' : null;
        log(time, run, 'first');
        auth.user = deliveredFirst ? null : 'alice';
        log(time, run, 'second');
        auth.user = 'alice';
        flush(time, run);
        expect(run.sent, hasLength(2));
        expect(run.warnings.whereType<SendingStopped>(), isEmpty);
        accepts = true;
        time.elapse(const Duration(seconds: 3));
        expect(run.sent, hasLength(3), reason: 'retried after 1 to 2 seconds');
        expect(run.sent.last, startsWith('no token: '));
        expect(run.warnings.whereType<SendingStopped>(), isEmpty);
      });
    }

    fake('the backoff of one user grows, and survives the deliveries of '
        'another', (FakeAsync time, _Auth auth, _Run run) {
      run.answer = (http.Request r) =>
          r.headers.containsKey('Authorization') ? 204 : 401;
      log(time, run, 'of_nobody');
      auth.user = 'alice';
      int refused() =>
          run.sent.where((String s) => s.startsWith('no token')).length;
      flush(time, run);
      for (int i = 0; i < 60; i++) {
        log(time, run, 'of_alice');
        for (int n = 0; n < 25; n++) {
          log(time, run, 'of_alice');
        }
        time.elapse(const Duration(seconds: 10));
      }
      expect(
        run.sent.where((String s) => s.startsWith(_jwt('alice'))).length,
        greaterThanOrEqualTo(60),
        reason: 'a full batch leaves at once',
      );
      expect(refused(), inInclusiveRange(5, 12));
    });

    fake('a full batch of alice does not wait for the retry of nobody', (
      FakeAsync time,
      _Auth auth,
      _Run run,
    ) {
      run.answer = (http.Request r) =>
          r.headers.containsKey('Authorization') ? 204 : 401;
      for (int i = 0; i < 25; i++) {
        log(time, run, 'n');
      }
      flush(time, run);
      run.sent.clear();
      auth.user = 'alice';
      for (int i = 0; i < 25; i++) {
        log(time, run, 'a');
      }
      time.flushMicrotasks();
      expect(run.sent, hasLength(1));
      expect(run.sent.single, startsWith(_jwt('alice')));
    });

    fake('a token of another user than the uid says: the others go, and it '
        'warns', (FakeAsync time, _Auth auth, _Run run) {
      auth
        ..user = 'alice'
        ..token = (String _) => _jwt('other');
      log(time, run, 'of_alice');
      auth.user = null;
      log(time, run, 'of_nobody');
      auth.user = 'alice';
      flush(time, run);
      expect(run.sent, <String>['no token: of_nobody']);
      expect(run.warnings.whereType<IdTokenOfAnotherUser>(), hasLength(1));
      auth.token = _jwt;
      time.elapse(const Duration(seconds: 3));
      expect(run.sent.last, _line('alice', event: 'of_alice'));
    });

    fake('a switch during the token read: the new user goes at once, no '
        'warning of a wrong token', (FakeAsync time, _Auth auth, _Run run) {
      auth.user = 'alice';
      log(time, run, 'a');
      auth.user = 'bob';
      log(time, run, 'b');
      auth.user = 'alice';
      bool switched = false;
      auth.token = (String uid) {
        if (uid == 'alice' && !switched) {
          switched = true;
          auth.user = 'bob';
        }
        return _jwt(uid);
      };
      flush(time, run);
      expect(run.sent, <String>[_line('bob', event: 'b')]);
      expect(run.warnings.whereType<IdTokenOfAnotherUser>(), isEmpty);
    });

    fake('flush tries a user set aside at once', (
      FakeAsync time,
      _Auth auth,
      _Run run,
    ) {
      run.status = 401;
      log(time, run, 'n');
      flush(time, run);
      flush(time, run);
      expect(run.sent, hasLength(2));
    });
  });

  group('a client that is over does not touch the queue of the next:', () {
    /// X with `a1` in the store.
    Future<_Run> first({_Store? store}) async {
      final _Run x = _Run(
        _name(),
        store ?? _Store(),
        _Auth('alice'),
        status: 503,
      );
      await x.analytics.logEvent(name: 'a1');
      await x.analytics.flush();
      expect(x.stored, contains('a1'));
      x.status = 204;
      return x;
    }

    /// The client after X, with `b1` in the store.
    Future<_Run> second(_Run x, {bool sameApp = false}) async {
      final _Run y = _Run(
        x.name,
        x.store,
        _Auth('bob'),
        status: 503,
        on: sameApp ? x.app : null,
      );
      await y.analytics.logEvent(name: 'b1');
      await y.analytics.flush();
      expect(y.stored, contains('b1'));
      return y;
    }

    Future<void> expectIntact(_Run x, _Run y) async {
      expect(y.stored, contains('b1'));
      final int count = await y.analytics.queuedEventCount;
      // Not dirty: y saves nothing, so what is in the store is what the next client reads, all of it.
      await y.analytics.close();
      await y.app.delete();
      final _Run z = _Run(x.name, x.store, _Auth('bob'), status: 503);
      expect(await z.analytics.queuedEventCount, count);
      await z.analytics.close();
      expect(z.stored, contains('b1'));
    }

    Future<void> ignore(Future<void> closing) =>
        closing.then<void>((_) {}, onError: (Object _) {});

    for (final String how in <String>[
      'delete',
      'delete, then close(flush: false)',
      'delete, then close(keepUnsent: false)',
      'close(), then delete',
      'close(keepUnsent: false), then delete',
      'close(flush: false) after delete, with the store failing',
    ]) {
      for (final int status in <int>[204, 503, 400]) {
        test('$how, the flush answered $status after the takeover', () async {
          final _Run x = await first();
          x.status = status;
          x.slow = Completer<void>();
          Future<void>? closing;
          if (how.startsWith('close(')) {
            closing = ignore(
              x.analytics.close(keepUnsent: !how.contains('false')),
            );
            if (how.startsWith('close(flush')) {
              closing = null;
            }
          }
          unawaited(x.app.delete());
          await _settle();
          final _Run y = await second(x);
          if (how.contains('then close(flush') ||
              how.startsWith('close(flush')) {
            if (how.contains('failing')) {
              x.store.failWrite = '/queue2';
            }
            final Future<void> drop = x.analytics.close(flush: false);
            closing = ignore(drop);
          } else if (how.contains('then close(keep')) {
            closing = ignore(x.analytics.close(keepUnsent: false));
          }
          await _settle();
          x.slow!.complete();
          await _settle();
          await closing;
          await x.analytics.close().catchError((Object _) {});
          x.store.failWrite = null;
          await expectIntact(x, y);
        });
      }
    }

    /// A second client on the app of X, which is in use: refused, with nothing of its own stored.
    Future<_Run> refused(_Run x) async {
      final _Run y = _Run(
        x.name,
        x.store,
        _Auth('bob'),
        status: 503,
        on: x.app,
      );
      await expectLater(y.analytics.logEvent(name: 'b1'), _inUse);
      await y.analytics.flush();
      expect(x.stored, isNot(contains('b1')));
      return y;
    }

    test('a save that waits for the timer, while a second client is '
        'refused', () async {
      final _Run x = await first();
      x.status = 503;
      await x.analytics.logEvent(name: 'a2');
      final _Run y = await refused(x);
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      expect(x.stored, allOf(contains('a2'), isNot(contains('b1'))));
      expect(x.warnings.whereType<StoreWriteFailed>(), isEmpty);
      expect(y.warnings.whereType<StoreWriteFailed>(), isEmpty);
      expect(y.sent, isEmpty);
    });

    for (final (String what, Future<void> Function(FirebaseAnalytics) act)
        in <(String, Future<void> Function(FirebaseAnalytics))>[
          (
            'setConsent',
            (FirebaseAnalytics a) =>
                a.setConsent(analyticsStorage: ConsentStatus.denied),
          ),
          (
            'setAnalyticsCollectionEnabled',
            (FirebaseAnalytics a) => a.setAnalyticsCollectionEnabled(false),
          ),
          (
            'resetAnalyticsData',
            (FirebaseAnalytics a) => a.resetAnalyticsData(),
          ),
        ]) {
      test('$what of a client in use while another is refused', () async {
        final _Run x = await first();
        final String key = '${x.name}/$_id/state';
        final String? id = await x.analytics.appInstanceId;
        final String before = x.store.values[key]!;
        final _Run y = await refused(x);
        // The same call on the refused client throws, and writes nothing.
        await expectLater(act(y.analytics), _inUse);
        expect(x.store.values[key], before);
        expect(x.stored, contains('a1'));
        await act(x.analytics);
        expect(x.stored, isEmpty, reason: 'the queue is dropped in the store');
        if (what == 'resetAnalyticsData') {
          final String? next = await x.analytics.appInstanceId;
          expect(next, isNot(id));
          expect(
            x.store.values[key],
            allOf(contains(next!), isNot(contains(id!))),
          );
          // The next run sends nothing from before the reset, and under the new id only.
          await y.analytics.close();
          await x.analytics.close();
          final _Run z = _Run(x.name, x.store, _Auth('alice'), on: x.app);
          await z.analytics.logEvent(name: 'after');
          await z.analytics.flush();
          expect(z.sent, <String>[_line('alice', event: 'after')]);
          expect(await z.analytics.appInstanceId, next);
        } else {
          expect(
            x.store.values[key],
            contains(
              what == 'setConsent'
                  ? '"analyticsStorage":false'
                  : '"collectionEnabled":false',
            ),
          );
        }
      });
    }

    test('a write on its way lands before the next client reads', () async {
      final _Run x = _Run(_name(), _Store(), _Auth('alice'), status: 503);
      await x.analytics.logEvent(name: 'a1');
      x.store.holdWrites('/queue2');
      final Future<void> flushed = x.analytics.flush();
      await x.store.held.future;
      unawaited(x.app.delete());
      final _Run y = _Run(x.name, x.store, _Auth('bob'), status: 503);
      final Future<void> logged = y.analytics.logEvent(name: 'b1');
      await _settle();
      x.store.gate.complete();
      await logged;
      await y.analytics.flush();
      await flushed;
      await x.analytics.close();
      expect(y.stored, allOf(contains('a1'), contains('b1')));
      await expectIntact(x, y);
    });

    test('a queue of an earlier version that the client read', () async {
      final _Run x = await first();
      x.status = 503;
      await x.analytics.close();
      await x.app.delete();
      // Both keys, as after a downgrade and an upgrade: the events of this version name their client id and
      // are read; those under the key of the earlier version are read to be dropped, and that key is to go.
      x.store.values[x.legacyKey] = x.store.values[x.queueKey]!;
      x.store.failWrite = '/queue2';
      final _Run w = _Run(x.name, x.store, _Auth('alice'), status: 503);
      w.slow = Completer<void>();
      unawaited(w.analytics.flush());
      await _settle();
      unawaited(w.app.delete());
      await _settle();
      final _Run y = _Run(x.name, x.store, _Auth('bob'), status: 503);
      expect(await y.analytics.queuedEventCount, greaterThan(0));
      x.store.failWrite = null;
      x.store.values[x.legacyKey] = 'kept';
      w.slow!.complete();
      await _settle();
      await w.analytics.close();
      expect(x.store.values[x.legacyKey], 'kept');
    });

    for (final bool drops in <bool>[false, true]) {
      test('a client that was never used, closed'
          '${drops ? ' with a drop' : ''}', () async {
        final _Run x = _Run(_name(), _Store(), _Auth('alice'));
        unawaited(x.app.delete());
        final _Run y = await second(x);
        final Object? error = await x.analytics
            .close(flush: !drops, keepUnsent: !drops)
            .then<Object?>((_) => null, onError: (Object e) => e);
        expect(error, drops ? isA<FirebaseAnalyticsException>() : isNull);
        expect(x.sent, isEmpty);
        expect(y.stored, contains('b1'));
        await y.analytics.logEvent(name: 'b2');
        await y.analytics.flush();
        expect(y.stored, contains('b2'), reason: 'y still has the store');
        await expectIntact(x, y);
      });

      test('a client that was never used, on the app of a client in use, '
          'closed${drops ? ' with a drop' : ''}', () async {
        final _Run y = await second(
          _Run(_name(), _Store(), _Auth('bob')),
          sameApp: true,
        );
        final _Run x = _Run(y.name, y.store, _Auth('bob'), on: y.app);
        await ignore(x.analytics.close(flush: !drops, keepUnsent: !drops));
        expect(x.sent, isEmpty);
        await y.analytics.logEvent(name: 'b2');
        await y.analytics.flush();
        expect(y.stored, contains('b2'), reason: 'y still has the store');
      });
    }

    test('a call made before the close is done before the next client reads: '
        'it is stored, and is what the next one starts from', () async {
      final _Run x = _Run(_name(), _Store(), _Auth('alice'));
      x.store.holdRead = '/state';
      final Future<Object?> set = x.analytics
          .setUserId(id: 'alice')
          .then<Object?>((_) => 'done', onError: (Object e) => e);
      await x.store.held.future;
      unawaited(x.app.delete());
      final _Run y = _Run(x.name, x.store, _Auth('bob'), status: 503);
      final String key = '${x.name}/$_id/state';
      Object? seen = 'not read';
      final Future<void> read = y.analytics.getConsent().then((_) {
        seen = x.store.values[key];
      });
      await _settle();
      expect(seen, 'not read', reason: 'y waits for the call made on x');
      x.store.gate.complete();
      expect(await set, 'done');
      await read;
      expect(seen, contains('alice'));
      await y.analytics.setUserId(id: 'bob');
      await y.analytics.logEvent(name: 'b1');
      await y.analytics.flush();
      await x.analytics.close();
      expect(
        x.store.values[key],
        allOf(contains('bob'), isNot(contains('alice'))),
      );
      await expectIntact(x, y);
    });

    test('a client that was never used, when the one created after it is '
        'closed too', () async {
      final _Run x = _Run(_name(), _Store(), _Auth('bob'));
      unawaited(x.app.delete());
      final _Run y = await second(x);
      await y.analytics.close();
      await y.app.delete();
      await x.analytics.close();
      expect(x.sent, isEmpty);
      await ignore(x.analytics.close(flush: false));
      expect(y.stored, contains('b1'));
    });

    test('a client that was never used, closed with a drop when the one '
        'created after it is closed too', () async {
      final _Run x = _Run(_name(), _Store(), _Auth('bob'));
      final _Run y = await second(x, sameApp: true);
      await y.analytics.close();
      await expectLater(
        x.analytics.close(flush: false),
        throwsA(isA<FirebaseAnalyticsException>()),
      );
      expect(y.stored, contains('b1'));
    });

    test('the load of a call made before the delete, behind the load of a '
        'later client', () async {
      final _Run x = _Run(_name(), _Store(), _Auth('alice'), status: 503);
      final _Run y = _Run(
        x.name,
        x.store,
        _Auth('bob'),
        status: 503,
        on: x.app,
      );
      final Future<void> b1 = y.analytics.logEvent(name: 'b1');
      // y has the store from here on, and is still reading it.
      await Future<void>.value();
      final Future<Object?> a1 = x.analytics
          .logEvent(name: 'a1')
          .then<Object?>((_) => null, onError: (Object e) => e);
      unawaited(x.app.delete());
      await b1;
      expect(await a1, isA<StateError>());
      await x.analytics.close();
      await y.analytics.close();
      expect(y.stored, allOf(contains('b1'), isNot(contains('a1'))));
    });

    test('a close that drops does not read the store for it', () async {
      final _Run y = await second(
        _Run(_name(), _Store(), _Auth('bob')),
        sameApp: true,
      );
      final _Run x = _Run(y.name, y.store, _Auth('bob'), on: y.app);
      final int reads = y.store.reads;
      Future<void> drop() => x.analytics.close(flush: false);
      await expectLater(drop(), throwsA(isA<FirebaseAnalyticsException>()));
      await y.analytics.close();
      await drop();
      expect(y.stored, isEmpty);
      expect(y.store.reads, reads);
    });

    test('a call that is under way at the close finishes before the next '
        'client reads, and no call after it writes', () async {
      final _Run x = _Run(_name(), _Store(), _Auth('alice'), status: 503);
      await x.analytics.setUserId(id: 'alice');
      final String key = '${x.name}/$_id/state';
      expect(x.store.values[key], isNot(contains('clientId')));
      // logEvent saves the new client id, and the session after that.
      x.store.holdWrites('/state');
      final Future<void> logged = x.analytics.logEvent(name: 'a1');
      await x.store.held.future;
      unawaited(x.app.delete());
      final _Run y = _Run(x.name, x.store, _Auth('bob'), status: 503);
      final Future<String?> id = y.analytics.appInstanceId;
      await _settle();
      x.store.gate.complete();
      await logged;
      final String stored = x.store.values[key]!;
      expect(stored, allOf(contains('clientId'), contains('sessionId')));
      // y read what x wrote: one client id, not a second one over it.
      expect(stored, contains((await id)!));
      await y.analytics.setUserId(id: 'bob');
      await x.analytics.close();
      expect(x.store.values[key], contains('"userId":"bob"'));
    });

    test('the state that a client saves while it ends', () async {
      final _Run x = await first();
      x.store.holdWrites('/state');
      final Future<void> a = x.analytics.setUserId(id: 'alice');
      await x.store.held.future;
      // Made before the delete: done and stored before y reads. Made after it: refused.
      final Future<Object?> b = x.analytics
          .setUserProperty(name: 'who', value: 'before')
          .then<Object?>((_) => null, onError: (Object e) => e);
      unawaited(x.app.delete());
      final Future<Object?> c = x.analytics
          .setUserProperty(name: 'late', value: 'after')
          .then<Object?>((_) => null, onError: (Object e) => e);
      final _Run y = _Run(x.name, x.store, _Auth('bob'), status: 503);
      final Future<void> set = y.analytics.setUserId(id: 'bob');
      await _settle();
      x.store.gate.complete();
      await set;
      await a;
      expect(await b, isNull);
      expect(await c, isA<StateError>());
      await y.analytics.logEvent(name: 'b1');
      await y.analytics.flush();
      await x.analytics.close();
      expect(
        x.store.values['${x.name}/$_id/state'],
        allOf(
          contains('"userId":"bob"'),
          contains('"who":"before"'),
          isNot(contains('alice')),
          isNot(contains('after')),
        ),
      );
      await expectIntact(x, y);
    });
  });

  group('the size of a body, below 128,000 bytes:', () {
    /// An `items` event whose request has exactly [bytes] of JSON, or nearly: [pad] is what its items hold.
    Map<String, Object> items(int pad) => <String, Object>{
      'items': <Map<String, Object>>[
        for (int left = pad, i = 0; left > 0; left -= 100, i++)
          <String, Object>{'item_id': 'x' * (left < 100 ? left : 100)},
      ],
    };

    /// The pad whose event alone is the smallest that [refused] says is too large.
    Future<int> largest(Future<bool> Function(int pad) accepted) async {
      int low = 1;
      int high = 130000;
      while (high - low > 1) {
        final int mid = (low + high) ~/ 2;
        if (await accepted(mid)) {
          low = mid;
        } else {
          high = mid;
        }
      }
      return low;
    }

    test('logEvent refuses the event that reaches it, and takes the one '
        'below', () async {
      int? refusedAt;
      Future<int?> sizeOf(int pad) async {
        final _Run run = _Run('wu-size', _Store(), _Auth(null), fixed: true);
        int? size;
        run.answer = (http.Request r) {
          size = r.bodyBytes.length;
          return 204;
        };
        try {
          await run.analytics.logEvent(name: 'e', parameters: items(pad));
          await run.analytics.flush();
        } on FirebaseAnalyticsException catch (e) {
          expect(e.errorCode, AnalyticsErrorCode.eventTooLarge);
          refusedAt = pad;
        }
        await run.analytics.close();
        await run.app.delete();
        return size;
      }

      final int pad = await largest((int p) async => await sizeOf(p) != null);
      final int size = (await sizeOf(pad))!;
      expect(size, lessThan(128000));
      // The next byte of pad may open an item of its own, 14 bytes or so.
      expect(size, greaterThan(128000 - 40));
      refusedAt = null;
      expect(await sizeOf(pad + 1), isNull);
      expect(refusedAt, pad + 1);
    });

    test('a batch is split below it', () async {
      final _Run run = _Run(_name(), _Store(), _Auth('alice'));
      final List<int> sizes = <int>[];
      run.answer = (http.Request r) {
        sizes.add(r.bodyBytes.length);
        return 204;
      };
      // Two of them make about 128,500 bytes, between the limit and the earlier one.
      int pad = 0;
      for (int p = 54000; p < 60000 && pad == 0; p += 100) {
        final int one = utf8.encode(jsonEncode(items(p))).length;
        if (2 * one > 128600 && 2 * one < 129400) {
          pad = p;
        }
      }
      expect(pad, isNot(0));
      await run.analytics.logEvent(name: 'a', parameters: items(pad));
      await run.analytics.logEvent(name: 'b', parameters: items(pad));
      await run.analytics.flush();
      expect(sizes, hasLength(2));
      expect(sizes.reduce((int a, int b) => a + b), greaterThan(128000));
      expect(sizes.reduce((int a, int b) => a + b), lessThan(130500));
      expect(run.sent, <String>[
        _line('alice', event: 'a'),
        _line('alice', event: 'b'),
      ]);
    });

    for (final (String? big, String? other) in const <(String?, String?)>[
      (null, 'alice'),
      ('alice', null),
      ('alice', 'alice'),
      ('bob', 'alice'),
    ]) {
      for (final bool first in <bool>[true, false]) {
        test('an event of 129,000 bytes of $big that an earlier version queued '
            '${first ? 'before' : 'after'} one of $other holds nobody '
            'up', () async {
          final _Auth auth = _Auth(null);
          final _Run run = _Run(_name(), _Store(), auth, status: 503);
          for (final String name
              in first ? <String>['big', 'small'] : <String>['small', 'big']) {
            auth.user = name == 'big' ? big : other;
            await run.analytics.logEvent(name: name);
          }
          await run.analytics.close();
          await run.app.delete();
          final List<Object?> queue =
              jsonDecode(run.store.values[run.queueKey]!) as List<Object?>;
          final Map<String, Object?> event = queue
              .cast<Map<String, Object?>>()
              .singleWhere((Map<String, Object?> e) => e['n'] == 'big');
          int pad = 100;
          while (true) {
            final Map<String, Object> p = items(pad);
            if (utf8.encode(jsonEncode(p)).length >= 128800) {
              (event['p']! as Map<String, Object?>).addAll(p);
              break;
            }
            pad += 100;
          }
          expect(
            utf8.encode(jsonEncode(event['p'])).length,
            inInclusiveRange(128000, 129400),
          );
          run.store.values[run.queueKey] = jsonEncode(queue);

          final _Run next = _Run(run.name, run.store, _Auth('alice'));
          await next.analytics.flush();
          expect(next.sent, <String>[_line(other, event: 'small')]);
          if (big == 'bob') {
            (next.app.authProvider as _Auth).user = 'bob';
            await next.analytics.flush();
            expect(next.sent, hasLength(1));
          }
          expect(next.warnings.whereType<StoredEventTooLarge>(), hasLength(1));
          expect(await next.analytics.queuedEventCount, 0);
          await next.analytics.logEvent(name: 'later');
          await next.analytics.flush();
          expect(next.sent.last, endsWith(': later'));
        });
      }
    }
  });

  // The limit that the documentation states: the drop that the store refused is known to the clients on that
  // store object only. The events are still sent for their own user alone.
  for (final (String next, List<String> sent) in <(String, List<String>)>[
    ('alice', <String>[_line('alice', event: 'a1')]),
    ('bob', <String>[]),
  ]) {
    test(
      'LIMIT: a drop that failed, and a second store object, $next',
      () async {
        final Map<String, String> disk = <String, String>{};
        final _Run x = _Run(_name(), _Store(disk), _Auth('alice'), status: 503);
        await x.analytics.logEvent(name: 'a1');
        await x.analytics.flush();
        x.store.failWrite = '/queue2';
        await expectLater(
          x.analytics.close(flush: false),
          throwsA(isA<FirebaseAnalyticsException>()),
        );
        await x.app.delete();
        final _Run y = _Run(x.name, _Store(disk), _Auth(next));
        await y.analytics.flush();
        expect(y.sent, sent);
      },
    );
  }
}
