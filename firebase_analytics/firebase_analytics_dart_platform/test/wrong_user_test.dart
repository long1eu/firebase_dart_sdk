// No event goes out with, or labelled as, a user other than the one signed in when the app called the official
// `FirebaseAnalytics`, whose calls are not awaited here; and nothing of a deleted FlutterFire app is sent for, or
// reaches, the next app of its name.

import 'dart:async';
import 'dart:convert';

import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:firebase_analytics_dart/firebase_analytics_dart.dart' as fa;
import 'package:firebase_analytics_dart_platform/firebase_analytics_dart_platform.dart';
import 'package:firebase_analytics_dart_platform/src/app.dart'
    show dartOptionsOf;
import 'package:firebase_analytics_dart_platform/src/firebase_analytics_platform.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'harness.dart' show measurementId, options, relayUri;
import 'window_core.dart';

String jwt(String uid) {
  String part(Map<String, Object> json) =>
      base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
  return '${part(<String, Object>{'alg': 'none'})}.'
      '${part(<String, Object>{
        'sub': uid,
        'firebase': <String, Object>{'sign_in_provider': 'password'},
      })}.sig';
}

class _User extends dart_app.AuthTokenProvider {
  _User(this.user);

  String? user;
  String Function(String uid) token = jwt;

  /// A token read waits for this, before it returns the token chosen.
  Completer<void>? gate;
  Completer<void> chosen = Completer<void>();

  @override
  String? get uid => user;

  @override
  Future<dart_app.GetTokenResult> getAccessToken({
    required bool forceRefresh,
  }) async {
    final String? uid = user;
    if (uid == null) {
      throw dart_app.FirebaseNoSignedInUserException('Nobody.');
    }
    final dart_app.GetTokenResult result = dart_app.GetTokenResult(token(uid));
    if (gate != null) {
      if (!chosen.isCompleted) {
        chosen.complete();
      }
      await gate!.future;
    }
    return result;
  }

  @override
  Stream<dart_app.AuthTokenChange> get onTokenChanged =>
      const Stream<dart_app.AuthTokenChange>.empty();
}

class _Store implements fa.AnalyticsStore {
  final Map<String, String> values = <String, String>{};

  /// The next write of a key that ends with this waits for [gate].
  String? hold;
  Completer<void> gate = Completer<void>();

  String get queues => <String>[
    for (final MapEntry<String, String> e in values.entries)
      if (e.key.contains('/queue')) e.value,
  ].join();

  String get states => <String>[
    for (final MapEntry<String, String> e in values.entries)
      if (e.key.endsWith('/state')) e.value,
  ].join();

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String? value) async {
    if (hold != null && key.endsWith(hold!)) {
      hold = null;
      await gate.future;
    }
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final WindowCore core = WindowCore();
  late _Store store;
  late _User auth;
  late List<http.Request> sent;
  late bool failing;
  late List<AnalyticsWarning> warnings;

  /// While set, a request waits for it.
  Completer<void>? net;

  String eventsOf(http.Request r) => <Object?>[
    for (final Object? e
        in (jsonDecode(r.body) as Map<String, Object?>)['events']!
            as List<Object?>)
      (e! as Map<String, Object?>)['name'],
  ].join(',');

  /// Each request: the token (or `no token`) and the names of its events.
  List<String> lines() => <String>[
    for (final http.Request r in sent)
      '${r.headers['Authorization']?.substring(7) ?? 'no token'}: ${eventsOf(r)}',
  ];

  String line(String? uid, String event) =>
      uid == null ? 'no token: $event' : '${jwt(uid)}: $event';

  /// The requests that carry [event].
  List<String> withEvent(String event) => lines()
      .where((String l) => l.split(': ').last.split(',').contains(event))
      .toList();

  void configure({
    dart_app.AuthTokenProvider Function()? provider,
    dart_app.AppCheckTokenProvider Function()? appCheck,
  }) {
    FirebaseAnalyticsDart.configure(
      transport: AnalyticsTransport.relay(relayUri),
      store: store,
      httpClient: MockClient((http.Request request) async {
        sent.add(request);
        final int status = failing ? 503 : 204;
        await net?.future;
        return http.Response('', status);
      }),
      useDartCore: false,
      options: const fa.AnalyticsOptions(batchDelay: Duration(hours: 1)),
      tokenProviderFor: (FirebaseApp app) =>
          provider == null ? auth : provider(),
      appCheckProviderFor: appCheck == null
          ? null
          : (FirebaseApp app) => appCheck(),
      onWarning: warnings.add,
    );
    FirebasePlatform.instance = core;
  }

  Future<void> deleteDartApps() async {
    for (final dart_app.FirebaseApp app in dart_app.Firebase.apps.toList()) {
      await app.delete();
    }
  }

  setUp(() async {
    await DartFirebaseAnalytics.debugReset();
    await deleteDartApps();
    store = _Store();
    auth = _User('alice');
    sent = <http.Request>[];
    warnings = <AnalyticsWarning>[];
    failing = false;
    net = null;
    core
      ..holdDelete = null
      ..removeFirst = false;
    configure();
  });

  tearDown(() async {
    final Completer<void>? held = net;
    if (held != null && !held.isCompleted) {
      held.complete();
    }
    for (final FirebaseApp app in Firebase.apps.toList()) {
      if (app.name != defaultFirebaseAppName) {
        await app.delete();
      }
    }
    await DartFirebaseAnalytics.debugReset();
    await deleteDartApps();
  });

  Future<FirebaseApp> create(String name) =>
      Firebase.initializeApp(name: name, options: options);

  Future<FirebaseAnalytics> official() async {
    await Firebase.initializeApp(options: options);
    return FirebaseAnalytics.instance;
  }

  Future<fa.FirebaseAnalytics> client() =>
      FirebaseAnalyticsDart.clientFor(Firebase.app());

  Future<void> flush() async => (await client()).flush();

  /// Has an event of alice in the queue of the client, then closes that client with the request of the event
  /// held: the calls from now on wait. [FirebaseAnalytics.setSessionTimeoutDuration] comes before the first
  /// event of the process, so the event is of an earlier run.
  Future<(Future<void>,)> startClosing(FirebaseAnalytics analytics) async {
    await analytics.logEvent(name: 'earlier');
    failing = true;
    await (await client()).close();
    await DartFirebaseAnalytics.debugReset();
    failing = false;
    configure();
    await client();
    await analytics.getSessionId();
    net = Completer<void>();
    sent.clear();
    final Future<void> closing = analytics.setSessionTimeoutDuration(
      const Duration(minutes: 5),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(sent, hasLength(1), reason: 'the close waits for the relay');
    return (closing,);
  }

  group('the user at the call:', () {
    for (final (
          String entry,
          String event,
          Future<void> Function(FirebaseAnalytics) log,
        )
        in <(String, String, Future<void> Function(FirebaseAnalytics))>[
          (
            'logEvent',
            'mine',
            (FirebaseAnalytics a) => a.logEvent(name: 'mine'),
          ),
          (
            'logScreenView',
            'page_view',
            (FirebaseAnalytics a) => a.logScreenView(screenName: 's'),
          ),
          (
            'logLogin',
            'login',
            (FirebaseAnalytics a) => a.logLogin(loginMethod: 'm'),
          ),
        ]) {
      for (final String wait in <String>[
        'the first call',
        'a client in use',
        'a client that is closing',
        'a client whose firebase_app_dart app was deleted',
      ]) {
        for (final (String? from, List<String?> to)
            in const <(String?, List<String?>)>[
              ('alice', <String?>['bob']),
              ('bob', <String?>['alice']),
              (null, <String?>['bob']),
              ('alice', <String?>[null]),
              ('alice', <String?>['bob', 'alice']),
            ]) {
          test('$entry, $wait, not awaited: $from, then '
              '${to.join(', then ')}', () async {
            final FirebaseAnalytics analytics = await official();
            Future<void>? closing;
            if (wait == 'a client in use') {
              await analytics.getSessionId();
            } else if (wait == 'a client that is closing') {
              (closing,) = await startClosing(analytics);
            } else if (wait != 'the first call') {
              await analytics.getSessionId();
              await dart_app.Firebase.app().delete();
            }
            auth.user = from;
            final Future<void> logged = log(analytics);
            for (final String? user in to) {
              auth.user = user;
              await Future<void>.value();
            }
            if (closing != null) {
              // A long time, as a relay that hangs takes.
              await Future<void>.delayed(const Duration(milliseconds: 20));
              net!.complete();
              await closing;
            }
            await logged;
            await flush();
            expect(withEvent(event), <String>[
              if (from == null || to.last == from) line(from, event),
            ]);
            auth.user = from;
            await flush();
            expect(withEvent(event), <String>[line(from, event)]);
          });
        }
      }
    }

    test('what the caller passed, and not what it made of it since', () async {
      final FirebaseAnalytics analytics = await official();
      await analytics.getSessionId();
      final List<Object> items = <Object>[
        <String, Object>{'item_id': 'of_alice'},
      ];
      final Map<String, Object> parameters = <String, Object>{
        'who': 'of_alice',
        'items': items,
      };
      final Future<void> a = DartFirebaseAnalytics.forApp(
        Firebase.app(),
      ).logEvent(name: 'e', parameters: parameters);
      parameters['who'] = 'of_bob';
      (items[0] as Map<String, Object>)['item_id'] = 'of_bob';
      auth.user = 'bob';
      await a;
      auth.user = 'alice';
      await flush();
      expect(sent.single.body, isNot(contains('of_bob')));
      expect('of_alice'.allMatches(sent.single.body), hasLength(2));
      final Map<String, Object> defaults = <String, Object>{'d': 'of_alice'};
      final Future<void> set = DartFirebaseAnalytics.forApp(
        Firebase.app(),
      ).setDefaultEventParameters(defaults);
      defaults['d'] = 'of_bob';
      await set;
      expect(store.states, isNot(contains('of_bob')));
    });

    for (final String wait in <String>[
      'a client in use',
      'a client that is closing',
      'a client that closed by itself before the calls reach it',
    ]) {
      test('setUserId after an event, not awaited, does not relabel it: '
          '$wait', () async {
        auth.user = null;
        final FirebaseAnalytics analytics = await official();
        Future<void>? closing;
        if (wait == 'a client that is closing') {
          auth.user = 'alice';
          (closing,) = await startClosing(analytics);
          auth.user = null;
        } else {
          await analytics.getSessionId();
        }
        unawaited(analytics.setUserId(id: 'alice'));
        unawaited(analytics.logEvent(name: 'of_a'));
        if (wait.startsWith('a client that closed')) {
          // Found by the calls after their first await.
          unawaited(dart_app.Firebase.app().delete());
        }
        Future<void> after() async {
          unawaited(analytics.setUserId(id: 'bob'));
          await analytics.logEvent(name: 'of_b');
        }

        // In the turns in which the two calls above are still on their way.
        final List<Future<void>> calls = <Future<void>>[];
        for (int hops = 0; hops < 12; hops++) {
          if (hops == 6) {
            calls.add(after());
          }
          await Future<void>.value();
        }
        net?.complete();
        await closing;
        await Future.wait(calls);
        await flush();
        for (final http.Request r in sent) {
          final Object? id =
              (jsonDecode(r.body) as Map<String, Object?>)['user_id'];
          if (eventsOf(r).contains('of_a')) {
            expect(id, 'alice');
          } else if (eventsOf(r).contains('of_b')) {
            expect(id, 'bob');
          }
        }
        expect(withEvent('of_a'), hasLength(1));
        expect(withEvent('of_b'), hasLength(1));
      });
    }
  });

  group('the batch and its token:', () {
    for (final (String? a, String? b) in const <(String?, String?)>[
      (null, 'alice'),
      ('alice', null),
    ]) {
      test('the events of $a and $b are not in one request', () async {
        final FirebaseAnalytics analytics = await official();
        auth.user = a;
        unawaited(analytics.logEvent(name: 'one'));
        auth.user = b;
        unawaited(analytics.logEvent(name: 'two'));
        auth.user = 'alice';
        await analytics.getSessionId();
        await flush();
        expect(lines(), <String>[line(a, 'one'), line(b, 'two')]);
      });
    }

    test('the event of another user waits for that user', () async {
      final FirebaseAnalytics analytics = await official();
      unawaited(analytics.logEvent(name: 'of_alice'));
      auth.user = 'bob';
      unawaited(analytics.logEvent(name: 'of_bob'));
      await analytics.getSessionId();
      await flush();
      expect(lines(), <String>[line('bob', 'of_bob')]);
      expect(warnings.whereType<EventsHeldForUser>(), hasLength(1));
    });

    test('a request does not leave with the token of another user than the '
        'provider names', () async {
      final FirebaseAnalytics analytics = await official();
      auth.token = (String _) => jwt('bob');
      await analytics.logEvent(name: 'e');
      await flush();
      expect(sent, isEmpty);
      auth.token = jwt;
      await flush();
      expect(lines(), <String>[line('alice', 'e')]);
    });

    for (final String? other in const <String?>['bob', null]) {
      test('a request does not leave when $other is signed in by the time '
          'its token came and its turn', () async {
        final FirebaseAnalytics analytics = await official();
        await analytics.logEvent(name: 'e');
        auth.gate = Completer<void>();
        auth.chosen = Completer<void>();
        final fa.FirebaseAnalytics c = await client();
        final Future<void> flushed = c.flush();
        await auth.chosen.future;
        // The client's turn is behind a store write.
        store.hold = '/state';
        final Future<void> set = analytics.setUserProperty(
          name: 'a',
          value: 'b',
        );
        await Future<void>.delayed(const Duration(milliseconds: 5));
        auth.gate!.complete();
        await Future<void>.delayed(const Duration(milliseconds: 5));
        auth.user = other;
        store.gate.complete();
        await set;
        await flushed;
        expect(sent, isEmpty);
        auth
          ..gate = null
          ..user = 'alice';
        await flush();
        expect(lines(), <String>[line('alice', 'e')]);
      });
    }

    test('a queue of an earlier version is dropped, also when it names the '
        'user signed in: nothing of it is sent', () async {
      final FirebaseAnalytics analytics = await official();
      await analytics.logEvent(name: 'e');
      failing = true;
      await (await client()).close();
      await DartFirebaseAnalytics.debugReset();
      final String key = store.values.keys.singleWhere(
        (String k) => k.endsWith('/queue2'),
      );
      final String queue = store.values.remove(key)!;
      expect(queue, contains('"au":"alice"'));
      final String legacy = '$defaultFirebaseAppName/$measurementId/queue';
      store.values[legacy] = queue;
      failing = false;
      sent.clear();
      configure();
      await flush();
      expect(lines(), isEmpty);
      await analytics.logEvent(name: 'next');
      await flush();
      expect(lines(), <String>[line('alice', 'next')]);
      await (await client()).close();
      expect(store.values.containsKey(legacy), isFalse);
      expect(store.values.toString(), isNot(contains('"n":"e"')));
    });

    test('a provider without users: no token', () async {
      auth.user = null;
      final FirebaseAnalytics analytics = await official();
      await DartFirebaseAnalytics.debugReset();
      await deleteDartApps();
      configure(provider: _ServiceAccount.new);
      await analytics.logEvent(name: 'e');
      await flush();
      expect(lines(), <String>[line(null, 'e')]);
    });
  });

  group('the delete of the FlutterFire app:', () {
    DartFirebaseAnalytics of(FirebaseApp app) =>
        DartFirebaseAnalytics.forApp(app);

    /// n#2 of [name], with alice too, sends only its own event, and nothing of n#1 is stored.
    Future<void> expectNextClean(String name, {bool inWindow = false}) async {
      failing = false;
      sent.clear();
      final FirebaseApp second = await create(name);
      await of(second).logEvent(name: 'probe');
      await (await FirebaseAnalyticsDart.clientFor(second)).flush();
      expect(lines(), <String>[line('alice', 'probe')]);
      expect(store.queues, isNot(contains('lost_event')));
    }

    /// n#1 of [name], whose store has an event of an earlier run.
    Future<FirebaseApp> seeded(String name) async {
      final FirebaseApp app = await create(name);
      failing = true;
      await of(app).logEvent(name: 'lost_event');
      await (await FirebaseAnalyticsDart.clientFor(app)).close();
      await DartFirebaseAnalytics.debugReset();
      configure();
      expect(store.queues, contains('lost_event'));
      sent.clear();
      return app;
    }

    /// As [seeded], but this package has not seen the app: its first call can come in the window of a delete.
    Future<FirebaseApp> unseen(String name) async {
      await seeded('$name-seed');
      for (final MapEntry<String, String> e in store.values.entries.toList()) {
        store.values[e.key.replaceFirst('-seed/', '/')] = e.value;
        store.values.remove(e.key);
      }
      return create(name);
    }

    test('after setSessionTimeoutDuration, and no call since', () async {
      final FirebaseApp app = await seeded('timeout-done');
      await of(app).getSessionId();
      await of(app).setSessionTimeoutDuration(const Duration(minutes: 5));
      expect(store.queues, contains('lost_event'), reason: 'not vacuous');
      await app.delete();
      expect(store.queues, isEmpty);
      await expectNextClean('timeout-done');
    });

    test('while setSessionTimeoutDuration closes the client', () async {
      final FirebaseApp app = await seeded('timeout-during');
      await of(app).getSessionId();
      net = Completer<void>();
      final Future<void> set = of(
        app,
      ).setSessionTimeoutDuration(const Duration(minutes: 5));
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(sent, hasLength(1));
      final Future<void> deleting = app.delete();
      await Future<void>.delayed(const Duration(milliseconds: 5));
      net!.complete();
      await set;
      await deleting;
      expect(store.queues, isEmpty);
      await expectNextClean('timeout-during');
    });

    test('a client made in its window, closed by '
        'setSessionTimeoutDuration', () async {
      final FirebaseApp app = await unseen('timeout-window');
      final ({Future<void> deleting, void Function() release}) window =
          await core.startDelete(app);
      await of(app).getSessionId();
      await of(app).setSessionTimeoutDuration(const Duration(minutes: 5));
      window.release();
      await window.deleting;
      expect(store.queues, contains('lost_event'), reason: 'not vacuous');
      await expectNextClean('timeout-window');
    });

    for (final String call in <String>['logEvent', 'setUserId']) {
      test('a $call that waits for a client that closes is not done for the '
          'next app of the name', () async {
        final String name = 'stale-$call';
        final FirebaseApp app = await unseen(name);
        failing = false;
        // The delete does not wait for a client made in its window.
        final ({Future<void> deleting, void Function() release}) window =
            await core.startDelete(app);
        await of(app).getSessionId();
        final Completer<void> held = net = Completer<void>();
        final Future<void> set = of(
          app,
        ).setSessionTimeoutDuration(const Duration(minutes: 5));
        await Future<void>.delayed(const Duration(milliseconds: 5));
        expect(sent, hasLength(1));
        final Future<Object?> called =
            (call == 'logEvent'
                    ? of(app).logEvent(name: 'late_of_first')
                    : of(app).setUserId(id: 'late_of_first'))
                .then<Object?>((_) => null, onError: (Object e) => e);
        window.release();
        await window.deleting;
        final FirebaseApp second = await create(name);
        net = null;
        held.complete();
        await set;
        await of(second).logEvent(name: 'probe');
        await (await FirebaseAnalyticsDart.clientFor(second)).flush();
        expect(
          await called,
          isA<FirebaseException>().having(
            (FirebaseException e) => e.code,
            'code',
            'no-app',
          ),
        );
        expect(withEvent('late_of_first'), isEmpty);
        expect(store.states, isNot(contains('late_of_first')));
        for (final http.Request r in sent) {
          expect(r.body, isNot(contains('late_of_first')));
        }
      });
    }

    for (final String? onApp in <String?>[null, 'bob']) {
      test(
        'a found app with ${onApp == null ? 'no provider' : 'the provider of $onApp'} keeps what it '
        'has through create and delete, and the events go with the token of '
        'tokenProviderFor',
        () async {
          final String name = 'found-$onApp';
          final dart_app.FirebaseApp found = dart_app.FirebaseApp.withOptions(
            dartOptionsOf(options),
            name: name,
          );
          final _User? other = onApp == null ? null : _User(onApp);
          if (other != null) {
            found.authProvider = other;
          }
          final dart_app.AuthTokenProvider own = found.authProvider;
          final FirebaseApp app = await create(name);
          await of(app).logEvent(name: 'e');
          expect(found.authProvider, same(own));
          final fa.FirebaseAnalytics client =
              await FirebaseAnalyticsDart.clientFor(app);
          await client.flush();
          expect(lines(), <String>[line('alice', 'e')]);
          expect(await client.queuedEventCount, 0);
          await app.delete();
          expect(found.authProvider, same(own));
          expect(lines(), <String>[line('alice', 'e')]);
        },
      );
    }

    test('a found app with appCheckProviderFor: the App Check provider this '
        'package installed is taken back before the delete sends, so nothing '
        'is sent and the queue is dropped', () async {
      const String name = 'found-app-check';
      final dart_app.FirebaseApp found = dart_app.FirebaseApp.withOptions(
        dartOptionsOf(options),
        name: name,
      );
      final dart_app.AuthTokenProvider own = found.authProvider;
      final _AppCheck installed = _AppCheck();
      configure(appCheck: () => installed);
      final FirebaseApp app = await create(name);
      // One event of alice and one of nobody: neither request leaves.
      await of(app).logEvent(name: 'lost_event');
      auth.user = null;
      await of(app).logEvent(name: 'lost_event');
      auth.user = 'alice';
      expect(found.appCheckProvider, same(installed));
      expect(found.authProvider, same(own));
      // Longer than the delay after which the client saves its queue.
      await Future<void>.delayed(const Duration(milliseconds: 1300));
      expect(store.queues, contains('lost_event'));
      expect(sent, isEmpty);
      warnings.clear();

      await app.delete();

      expect(sent, isEmpty, reason: 'nothing leaves without the provider');
      expect(found.appCheckProvider, isNull);
      expect(found.authProvider, same(own));
      expect(store.queues, isNot(contains('lost_event')));
      expect(warnings.whereType<fa.RequestFailed>(), isNotEmpty);
      await expectNextClean(name);
    });

    test('a Dart client of the program in use on the same store and app: the '
        'calls of this package say so, and work once it is closed', () async {
      const String name = 'own-client';
      final FirebaseApp app = await create(name);
      await of(app).getSessionId();
      final dart_app.FirebaseApp dartApp = dart_app.Firebase.app(name);
      await DartFirebaseAnalytics.debugReset();
      failing = true;
      final fa.FirebaseAnalytics own = fa.FirebaseAnalytics(
        dartApp,
        transport: AnalyticsTransport.relay(relayUri),
        store: store,
        onWarning: warnings.add,
        httpClient: MockClient((_) async => http.Response('', 503)),
      );
      await own.logEvent(name: 'of_own');
      configure();
      await expectLater(
        of(app).logEvent(name: 'refused'),
        throwsA(
          isA<FirebaseException>()
              .having(
                (FirebaseException e) => e.plugin,
                'plugin',
                'firebase_analytics',
              )
              .having((FirebaseException e) => e.code, 'code', 'client-in-use')
              .having(
                (FirebaseException e) => e.message,
                'message',
                contains('close the other one'),
              ),
        ),
      );
      await own.close();
      expect(store.queues, contains('of_own'));
      expect(store.queues, isNot(contains('refused')));
      await of(app).logEvent(name: 'kept');
      await (await FirebaseAnalyticsDart.clientFor(app)).flush();
      expect(store.queues, allOf(contains('kept'), contains('of_own')));
    });

    test('the client of this package first, a Dart client of the program '
        'second: that one is refused, and drops nothing', () async {
      const String name = 'own-client-second';
      final FirebaseApp app = await create(name);
      failing = true;
      await of(app).logEvent(name: 'kept');
      final dart_app.FirebaseApp dartApp = dart_app.Firebase.app(name);
      final fa.FirebaseAnalytics own = fa.FirebaseAnalytics(
        dartApp,
        transport: AnalyticsTransport.relay(relayUri),
        store: store,
        onWarning: warnings.add,
        httpClient: MockClient((_) async => http.Response('', 503)),
      );
      Matcher code(String code) => throwsA(
        isA<fa.FirebaseAnalyticsException>().having(
          (fa.FirebaseAnalyticsException e) => e.code,
          'code',
          code,
        ),
      );
      await expectLater(own.logEvent(name: 'of_own'), code('client-in-use'));
      await expectLater(
        own.setAnalyticsCollectionEnabled(false),
        code('client-in-use'),
      );
      await expectLater(own.close(flush: false), code('queue-not-dropped'));
      await (await FirebaseAnalyticsDart.clientFor(app)).flush();
      expect(store.queues, contains('kept'));
      expect(store.queues, isNot(contains('of_own')));
      expect(store.states, isNot(contains('"collectionEnabled":false')));
      await app.delete();
      expect(
        store.queues,
        isEmpty,
        reason: 'the drop of this package at the delete reaches the store',
      );
    });

    test('a client still held does not drop or write over the queue of the '
        'next app', () async {
      const String name = 'held';
      final FirebaseApp app = await create(name);
      final fa.FirebaseAnalytics held = await FirebaseAnalyticsDart.clientFor(
        app,
      );
      await of(app).logEvent(name: 'lost_event');
      await app.delete();
      final FirebaseApp second = await create(name);
      failing = true;
      await of(second).logEvent(name: 'kept');
      await (await FirebaseAnalyticsDart.clientFor(second)).flush();
      expect(store.queues, contains('kept'));
      for (final bool flushes in <bool>[false, true]) {
        await held
            .close(flush: flushes, keepUnsent: false)
            .then<void>((_) {}, onError: (Object _) {});
        await held.flush();
        expect(store.queues, contains('kept'));
      }
    });
  });
}

class _ServiceAccount extends dart_app.AuthTokenProvider {
  @override
  String? get uid => null;

  @override
  Future<dart_app.GetTokenResult> getAccessToken({
    required bool forceRefresh,
  }) async => dart_app.GetTokenResult('service-account-token');

  @override
  Stream<dart_app.AuthTokenChange> get onTokenChanged =>
      const Stream<dart_app.AuthTokenChange>.empty();
}

class _AppCheck extends dart_app.AppCheckTokenProvider {
  @override
  Future<dart_app.AppCheckTokenResult> getToken({
    required bool forceRefresh,
  }) async => const dart_app.AppCheckTokenResult('app-check-token');

  @override
  Stream<dart_app.AppCheckTokenResult> get onTokenChanged =>
      const Stream<dart_app.AppCheckTokenResult>.empty();
}
