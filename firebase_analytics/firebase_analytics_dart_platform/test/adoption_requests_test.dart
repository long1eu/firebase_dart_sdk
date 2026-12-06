// The requests of FirebaseAnalytics for an app that is used while its delete
// runs, and for the apps created after it under the name: each app's events
// carry the ID token of the provider made for that app (design note "wrong
// user after a delete-window use", 2026-11-29). "n#k" is the k-th FlutterFire
// app of the name. The core is one that knows nothing of firebase_app_dart,
// with a delete that takes its time.

import 'dart:async';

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

// The copy of dartAppFor of another platform package of this repository.
// ignore: avoid_relative_lib_imports
import '../../../firebase_storage/firebase_storage_dart_platform/lib/src/app.dart'
    as other;

import 'harness.dart' show FakeRelay, options, relayUri;
import 'window_core.dart';

/// A provider set up from outside that answers for whichever user is signed
/// in now, as `FirebaseUserAuth.forApp` does: [token] is read at each call.
class _Current extends dart_app.AuthTokenProvider {
  _Current(this.token);

  final String Function() token;

  @override
  Future<dart_app.GetTokenResult> getAccessToken({
    required bool forceRefresh,
  }) async => dart_app.GetTokenResult(token());

  @override
  String? get uid => token();

  @override
  Stream<dart_app.AuthTokenChange> get onTokenChanged =>
      const Stream<dart_app.AuthTokenChange>.empty();
}

class _Token extends dart_app.AuthTokenProvider {
  _Token(this.token);

  final String token;

  @override
  Future<dart_app.GetTokenResult> getAccessToken({
    required bool forceRefresh,
  }) async => dart_app.GetTokenResult(token);

  @override
  String? get uid => token;

  @override
  Stream<dart_app.AuthTokenChange> get onTokenChanged =>
      const Stream<dart_app.AuthTokenChange>.empty();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final WindowCore core = WindowCore();
  final FakeRelay relay = FakeRelay();

  // Which app of the name lives: the factory gives each its own token.
  int incarnation = 0;
  // The incarnation of each call of the token factory.
  final List<int> factoryAskedIn = <int>[];

  void configure({
    fa.AnalyticsOptions options = const fa.AnalyticsOptions(),
    http.Client? httpClient,
    bool withUser = true,
    dart_app.AuthTokenProvider Function()? provider,
  }) {
    FirebaseAnalyticsDart.configure(
      transport: AnalyticsTransport.relay(relayUri),
      store: AnalyticsStore.memory(),
      httpClient: httpClient ?? relay.client,
      useDartCore: false,
      options: options,
      tokenProviderFor: withUser
          ? (FirebaseApp app) {
              factoryAskedIn.add(incarnation);
              return provider?.call() ?? _Token('token-n$incarnation');
            }
          : null,
    );
  }

  setUp(() async {
    await DartFirebaseAnalytics.debugReset();
    relay.reset();
    incarnation = 0;
    factoryAskedIn.clear();
    configure();
    FirebasePlatform.instance = core;
    core
      ..holdDelete = null
      ..failNextDelete = false
      ..removeFirst = false;
  });

  tearDown(() async {
    for (final FirebaseApp app in Firebase.apps.toList()) {
      await app.delete();
    }
    for (final dart_app.FirebaseApp app in dart_app.Firebase.apps.toList()) {
      await app.delete();
    }
  });

  Future<FirebaseApp> create(String name) {
    incarnation++;
    return Firebase.initializeApp(name: name, options: options);
  }

  /// The `Authorization` headers of the requests that logging an event for
  /// [app] and flushing sends, or what the calls throw.
  Future<String> tokenSentFor(FirebaseApp app) async {
    final int before = relay.requests.length;
    try {
      // FlutterFire's FirebaseAnalytics takes a named app on the web only;
      // the platform instance is what it calls there.
      await DartFirebaseAnalytics.forApp(app).logEvent(name: 'probe');
      await (await FirebaseAnalyticsDart.clientFor(app)).flush();
    } on Object catch (e) {
      return 'threw ${e.runtimeType}';
    }
    return relay.requests
        .sublist(before)
        .map((http.Request r) => '${r.headers['authorization']}')
        .toSet()
        .join(',');
  }

  test('first used while the delete of n#1 runs, then by n#2 and n#3: each '
      'event carries the token made for its app', () async {
    final FirebaseApp first = await create('three');
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    final String inWindow = await tokenSentFor(first);
    window.release();
    await window.deleting;

    final FirebaseApp second = await create('three');
    final String inSecond = await tokenSentFor(second);
    await second.delete();

    final FirebaseApp third = await create('three');
    final String inThird = await tokenSentFor(third);

    expect(inWindow, 'Bearer token-n1');
    expect(
      <String>[inSecond, inThird],
      <String>['Bearer token-n2', 'Bearer token-n3'],
      reason: 'the client made in the window of n#1 is still used',
    );
    expect(factoryAskedIn, <int>[1, 2, 3]);
  });

  test('not used by n#2 (whose user the provider of n#1 may have seen): the '
      'event of n#3 carries the token made for n#3', () async {
    final FirebaseApp first = await create('skipped');
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    await tokenSentFor(first);
    window.release();
    await window.deleting;
    final FirebaseApp second = await create('skipped');
    await second.delete();

    final FirebaseApp third = await create('skipped');
    expect(await tokenSentFor(third), 'Bearer token-n3');
    expect(factoryAskedIn, <int>[1, 3]);
  });

  test('a firebase_app_dart app set up from outside, found in the window of '
      'n#1: the event of n#3 carries the token made for n#3', () async {
    final dart_app.FirebaseApp outside = dart_app.FirebaseApp.withOptions(
      dartOptionsOf(options),
      name: 'finder',
    );
    final FirebaseApp first = await create('finder');
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    expect(await tokenSentFor(first), 'Bearer token-n1');
    window.release();
    await window.deleting;
    final FirebaseApp second = await create('finder');
    await second.delete();

    final FirebaseApp third = await create('finder');
    expect(await tokenSentFor(third), 'Bearer token-n3');
    expect(dart_app.Firebase.apps, contains(same(outside)), reason: 'kept');
  });

  test('another package made the firebase_app_dart app in the window of '
      'n#1, this package finds it in n#3: the event carries the token made '
      'for n#3, not the one of the other package\'s provider', () async {
    final FirebaseApp first = await create('other-made');
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    final dart_app.FirebaseApp orphan = other.dartAppFor(
      first,
      tokenProviderFor: (FirebaseApp app) => _Token('token-of-other-n1'),
    );
    window.release();
    await window.deleting;
    final FirebaseApp second = await create('other-made');
    await second.delete();

    final FirebaseApp third = await create('other-made');
    expect(await tokenSentFor(third), 'Bearer token-n3');
    expect(dart_app.Firebase.apps, isNot(contains(same(orphan))));
  });

  test(
    'two uses by n#2 at once, the first of which replaces the client of '
    'the window: both wait for the new client, and one client is made',
    () async {
      final FirebaseApp first = await create('at-once');
      final ({Future<void> deleting, void Function() release}) window =
          await core.startDelete(first);
      await tokenSentFor(first);
      window.release();
      await window.deleting;

      final FirebaseApp second = await create('at-once');
      // The second call starts while the client of n#1 is being closed.
      final Future<String> one = tokenSentFor(second);
      final Future<String> two = tokenSentFor(second);

      expect(
        await Future.wait(<Future<String>>[one, two]),
        <String>['Bearer token-n2', 'Bearer token-n2'],
        reason: 'the client made in the window of n#1 is still used',
      );
      expect(factoryAskedIn, <int>[1, 2]);
    },
  );

  /// Every request that carries an event named [name], as its
  /// `Authorization` header.
  List<String> sentWith(String name) => <String>[
    for (final http.Request request in relay.requests)
      if (request.body.contains('"$name"'))
        '${request.headers['authorization']}',
  ];

  for (final bool outside in <bool>[false, true]) {
    test(
      'the delete of n#1 sends the queue, and when that fails drops it: '
      'the client of n#2 on the same store sends none of those events '
      '(${outside ? 'an app set up from outside with its provider' : 'the app this package made'})',
      () async {
        bool failing = false;
        final List<http.Request> sent = <http.Request>[];
        configure(
          options: const fa.AnalyticsOptions(batchDelay: Duration(hours: 1)),
          httpClient: MockClient((http.Request request) async {
            sent.add(request);
            return http.Response('', failing ? 503 : 204);
          }),
        );
        final String name = 'failed-flush-$outside';
        if (outside) {
          // With its own provider, which nothing takes back: the requests of
          // the delete go out. (A provider this package installed is taken
          // back when the delete starts, and the client then sends nothing.)
          dart_app.FirebaseApp.withOptions(
            dartOptionsOf(options),
            name: name,
          ).authProvider = _Token(
            'token-of-outside',
          );
        }
        final FirebaseApp first = await create(name);
        await DartFirebaseAnalytics.forApp(first).logEvent(name: 'lost_event');
        failing = true;
        await first.delete();
        if (outside) {
          // The app and its provider are kept: the request goes out, and fails.
          expect(
            sent.where((http.Request r) => r.body.contains('"lost_event"')),
            isNotEmpty,
            reason: 'the delete sends the queue',
          );
        }
        failing = false;
        final int before = sent.length;

        final FirebaseApp second = await create(name);
        await DartFirebaseAnalytics.forApp(second).logEvent(name: 'probe');
        await (await FirebaseAnalyticsDart.clientFor(second)).flush();

        final List<http.Request> later = sent.sublist(before);
        expect(later, isNotEmpty);
        expect(
          later.where((http.Request r) => r.body.contains('"lost_event"')),
          isEmpty,
          reason: 'an event of n#1 went out with the provider of n#2',
        );
      },
    );
  }

  test('a firebase_app_dart app set up from outside, whose own provider '
      'answers for the user signed in now: an event queued in the window of '
      'n#1 is not sent when n#2 replaces the client, neither then nor '
      'later', () async {
    configure(
      options: const fa.AnalyticsOptions(batchDelay: Duration(hours: 1)),
    );
    dart_app.FirebaseApp.withOptions(
      dartOptionsOf(options),
      name: 'queued-in-window',
    ).authProvider = _Current(
      () => 'token-n$incarnation',
    );
    final FirebaseApp first = await create('queued-in-window');
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    await DartFirebaseAnalytics.forApp(first).logEvent(name: 'window_event');
    window.release();
    await window.deleting;

    final FirebaseApp second = await create('queued-in-window');
    expect(await tokenSentFor(second), 'Bearer token-n2');
    await (await FirebaseAnalyticsDart.clientFor(second)).flush();

    expect(
      sentWith('window_event'),
      isEmpty,
      reason: 'the event of the window of n#1 went out for n#2',
    );
    expect(relay.eventNames, contains('probe'));
  });

  // How the client of n#1 ends, with an event of alice that it holds for bob.
  for (final String end in <String>[
    'the delete of n#1',
    'the next use, after a first use in the window of the delete of n#1',
    'the delete of its firebase_app_dart app, then that of n#1',
  ]) {
    test('held events of a user do not survive $end: n#2 does not send them '
        'when that user signs in', () async {
      String user = 'alice';
      // The user's provider is this package's own (tokenProviderFor); nothing is put on the Dart app.
      configure(
        options: const fa.AnalyticsOptions(batchDelay: Duration(hours: 1)),
        provider: () => _Current(() => user),
      );
      final bool window = end.startsWith('the next use');
      final String name = 'held-${end.length}';
      dart_app.FirebaseApp outside() =>
          dart_app.FirebaseApp.withOptions(dartOptionsOf(options), name: name);
      final dart_app.FirebaseApp dartApp = outside();
      final FirebaseApp first = await create(name);
      final ({Future<void> deleting, void Function() release})? opened = window
          ? await core.startDelete(first)
          : null;
      await DartFirebaseAnalytics.forApp(first).logEvent(name: 'held_event');
      user = 'bob';
      final fa.FirebaseAnalytics client = await FirebaseAnalyticsDart.clientFor(
        first,
      );
      await client.flush();
      expect(sentWith('held_event'), isEmpty);
      if (end.startsWith('the delete of its')) {
        await dartApp.delete();
        await client.close();
        outside();
      }
      if (opened != null) {
        opened.release();
        await opened.deleting;
      } else {
        await first.delete();
      }

      final FirebaseApp second = await create(name);
      expect(await tokenSentFor(second), 'Bearer bob');
      user = 'alice';
      expect(await tokenSentFor(second), 'Bearer alice');
      expect(sentWith('held_event'), isEmpty);
    });
  }

  test('a firebase_app_dart app set up from outside: the client of the '
      'window of n#1, still held, sends nothing once another package put '
      'its provider for n#2 on the app', () async {
    configure(
      options: const fa.AnalyticsOptions(batchDelay: Duration(hours: 1)),
    );
    final dart_app.FirebaseApp outside = dart_app.FirebaseApp.withOptions(
      dartOptionsOf(options),
      name: 'held-client',
    );
    final FirebaseApp first = await create('held-client');
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    await DartFirebaseAnalytics.forApp(first).logEvent(name: 'window_event');
    final fa.FirebaseAnalytics held = await FirebaseAnalyticsDart.clientFor(
      first,
    );
    window.release();
    await window.deleting;

    final FirebaseApp second = await create('held-client');
    other.dartAppFor(
      second,
      tokenProviderFor: (FirebaseApp app) => _Token('token-of-other-n2'),
    );
    expect((outside.authProvider as _Token).token, 'token-of-other-n2');
    expect(held.isClosed, isFalse, reason: 'nothing told the held client');
    await held.flush();

    expect(
      sentWith('window_event'),
      isEmpty,
      reason: 'the held client of n#1 sent with the provider of n#2',
    );
  });

  test('a provider that another package installs on the app for the same '
      'FlutterFire app is not used: the events keep the token of this '
      'package\'s own provider', () async {
    final dart_app.FirebaseApp outside = dart_app.FirebaseApp.withOptions(
      dartOptionsOf(options),
      name: 'same-app',
    );
    final FirebaseApp first = await create('same-app');
    expect(await tokenSentFor(first), 'Bearer token-n1');
    outside.authProvider = outside;
    other.dartAppFor(
      first,
      tokenProviderFor: (FirebaseApp app) => _Token('token-of-other-n1'),
    );
    expect(await tokenSentFor(first), 'Bearer token-n1');
  });

  test('without tokenProviderFor the events carry no user, though the '
      'firebase_app_dart app has the provider of another package; with '
      'tokenProviderFor (the control) they carry its token', () async {
    configure(withUser: false);
    final FirebaseApp first = await create('no-user');
    other.dartAppFor(
      first,
      tokenProviderFor: (FirebaseApp app) => _Token('token-of-other'),
    );
    final fa.FirebaseAnalytics client = await FirebaseAnalyticsDart.clientFor(
      first,
    );
    expect((client.app.authProvider as _Token).token, 'token-of-other');
    expect(await tokenSentFor(first), 'null', reason: 'no Authorization');
    expect(relay.eventNames, contains('probe'), reason: 'the event was sent');

    // The control: the same steps with a token factory.
    await DartFirebaseAnalytics.debugReset();
    configure();
    final FirebaseApp second = await create('with-user');
    other.dartAppFor(
      second,
      tokenProviderFor: (FirebaseApp app) => _Token('token-of-other'),
    );
    expect(await tokenSentFor(second), 'Bearer token-n2');
  });

  test('a firebase_app_dart app set up from outside, used by n#1: the '
      'delete of n#1 closes the client, without a later use', () async {
    final dart_app.FirebaseApp outside = dart_app.FirebaseApp.withOptions(
      dartOptionsOf(options),
      name: 'closed-with-app',
    );
    final FirebaseApp first = await create('closed-with-app');
    expect(await tokenSentFor(first), 'Bearer token-n1');
    final fa.FirebaseAnalytics client = await FirebaseAnalyticsDart.clientFor(
      first,
    );
    expect(client.app, same(outside));
    expect(client.isClosed, isFalse);

    await first.delete();

    expect(
      client.isClosed,
      isTrue,
      reason: 'no service closes the client with its FlutterFire app',
    );
    expect(dart_app.Firebase.apps, contains(same(outside)), reason: 'kept');
  });

  test('n#2 with other options is refused after n#1 was used only while its '
      'delete ran, and the token factory is not asked for n#2', () async {
    final FirebaseApp first = await create('other-options-window');
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    expect(await tokenSentFor(first), 'Bearer token-n1');
    window.release();
    await window.deleting;

    incarnation++;
    final FirebaseApp second = await Firebase.initializeApp(
      name: 'other-options-window',
      options: FirebaseOptions(
        apiKey: options.apiKey,
        appId: '1:1:web:2',
        messagingSenderId: options.messagingSenderId,
        projectId: options.projectId,
        measurementId: options.measurementId,
      ),
    );
    final int before = relay.requests.length;
    expect(
      await tokenSentFor(second),
      'threw StateError',
      reason: 'the client of n#1 serves an app with other options',
    );
    expect(relay.requests, hasLength(before), reason: 'nothing is sent');
    expect(factoryAskedIn, <int>[1]);
  });

  test('n#2 with other options is refused, also after n#1 was used (passes '
      'on main: it pins the refusal)', () async {
    final FirebaseApp first = await create('other-options');
    expect(await tokenSentFor(first), 'Bearer token-n1');
    await first.delete();

    incarnation++;
    final FirebaseApp second = await Firebase.initializeApp(
      name: 'other-options',
      options: FirebaseOptions(
        apiKey: options.apiKey,
        appId: '1:1:web:2',
        messagingSenderId: options.messagingSenderId,
        projectId: options.projectId,
        measurementId: options.measurementId,
      ),
    );
    final int before = relay.requests.length;
    expect(await tokenSentFor(second), 'threw StateError');
    expect(relay.requests, hasLength(before), reason: 'nothing is sent');
  });
}
