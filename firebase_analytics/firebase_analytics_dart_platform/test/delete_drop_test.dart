// The delete of a FlutterFire app drops the queue from the STORE, also one that was saved before (the client
// saves a second after an event). n#1 and n#2 have the same user, so that only the drop keeps the event of
// n#1 from going out for n#2.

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

import 'harness.dart' show options, relayUri;
import 'window_core.dart';

class _Alice extends dart_app.AuthTokenProvider {
  @override
  Future<dart_app.GetTokenResult> getAccessToken({
    required bool forceRefresh,
  }) async => dart_app.GetTokenResult('token-alice');

  @override
  String? get uid => 'alice';

  @override
  Stream<dart_app.AuthTokenChange> get onTokenChanged =>
      const Stream<dart_app.AuthTokenChange>.empty();
}

class _Store implements fa.AnalyticsStore {
  final Map<String, String> values = <String, String>{};
  bool failQueue = false;

  List<String> get queues => <String>[
    for (final MapEntry<String, String> e in values.entries)
      if (e.key.contains('/queue')) e.value,
  ];

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String? value) async {
    if (failQueue && key.contains('/queue')) {
      throw StateError('disk full');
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
  late List<http.Request> sent;
  late bool failing;

  setUp(() async {
    await DartFirebaseAnalytics.debugReset();
    store = _Store();
    sent = <http.Request>[];
    failing = false;
    FirebaseAnalyticsDart.configure(
      transport: AnalyticsTransport.relay(relayUri),
      store: store,
      httpClient: MockClient((http.Request request) async {
        sent.add(request);
        return http.Response('', failing ? 503 : 204);
      }),
      useDartCore: false,
      options: const fa.AnalyticsOptions(batchDelay: Duration(hours: 1)),
      tokenProviderFor: (FirebaseApp app) => _Alice(),
      onWarning: (_) {},
    );
    FirebasePlatform.instance = core;
    core.holdDelete = null;
  });

  tearDown(() async {
    for (final FirebaseApp app in Firebase.apps.toList()) {
      await app.delete();
    }
    for (final dart_app.FirebaseApp app in dart_app.Firebase.apps.toList()) {
      await app.delete();
    }
  });

  Iterable<http.Request> withEvent(String name) =>
      sent.where((http.Request r) => r.body.contains('"$name"'));

  dart_app.FirebaseApp outsideApp(String name) =>
      dart_app.FirebaseApp.withOptions(dartOptionsOf(options), name: name)
        ..authProvider = _Alice();

  Future<FirebaseApp> create(String name) =>
      Firebase.initializeApp(name: name, options: options);

  /// Logs `lost_event` for [app], and waits until the client saved it.
  Future<void> saved(FirebaseApp app) async {
    await DartFirebaseAnalytics.forApp(app).logEvent(name: 'lost_event');
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    expect(store.queues.join(), contains('lost_event'), reason: 'saved');
    expect(sent, isEmpty);
  }

  /// n#2 of [name] works, and sends nothing of n#1.
  Future<void> expectNextClean(String name) async {
    failing = false;
    sent.clear();
    final FirebaseApp second = await create(name);
    await DartFirebaseAnalytics.forApp(second).logEvent(name: 'probe');
    await (await FirebaseAnalyticsDart.clientFor(second)).flush();
    expect(withEvent('probe'), hasLength(1));
    expect(withEvent('lost_event'), isEmpty);
  }

  for (final bool outside in <bool>[false, true]) {
    final String kind = outside ? 'found' : 'made';
    group('the firebase_app_dart app is $kind:', () {
      test('a failed send drops the saved queue', () async {
        final String name = 'failed-$kind';
        if (outside) {
          outsideApp(name);
        }
        final FirebaseApp first = await create(name);
        await saved(first);
        failing = true;
        await first.delete();
        expect(store.queues, isEmpty);
        expect(withEvent('lost_event'), isNotEmpty, reason: 'it is sent first');
        await expectNextClean(name);
      });

      test('a send that works delivers it once', () async {
        final String name = 'sent-$kind';
        if (outside) {
          outsideApp(name);
        }
        final FirebaseApp first = await create(name);
        await saved(first);
        await first.delete();
        expect(store.queues, isEmpty);
        expect(withEvent('lost_event'), hasLength(1));
        await expectNextClean(name);
      });

      test('its firebase_app_dart app was deleted before', () async {
        final String name = 'app-first-$kind';
        final dart_app.FirebaseApp? own = outside ? outsideApp(name) : null;
        final FirebaseApp first = await create(name);
        await saved(first);
        failing = true;
        await (own ?? dart_app.Firebase.app(name)).delete();
        await first.delete();
        expect(store.queues, isEmpty);
        await expectNextClean(name);
      });

      test('the next use replaces the client of the window', () async {
        final String name = 'window-$kind';
        if (outside) {
          outsideApp(name);
        }
        final FirebaseApp first = await create(name);
        final ({Future<void> deleting, void Function() release}) window =
            await core.startDelete(first);
        await saved(first);
        window.release();
        await window.deleting;
        await expectNextClean(name);
        expect(store.queues, isEmpty);
      });

      test('a client that the program closed keeps its queue for the next '
          'call on the same app', () async {
        final String name = 'closed-$kind';
        if (outside) {
          outsideApp(name);
        }
        final FirebaseApp first = await create(name);
        await saved(first);
        failing = true;
        await (await FirebaseAnalyticsDart.clientFor(first)).close();
        failing = false;
        sent.clear();
        await DartFirebaseAnalytics.forApp(first).logEvent(name: 'probe');
        await (await FirebaseAnalyticsDart.clientFor(first)).flush();
        expect(withEvent('lost_event'), hasLength(1));
      });

      test('a store that cannot drop: the next use still replaces the client '
          'of the window', () async {
        final String name = 'broken-window-$kind';
        if (outside) {
          outsideApp(name);
        }
        final FirebaseApp first = await create(name);
        final ({Future<void> deleting, void Function() release}) window =
            await core.startDelete(first);
        await saved(first);
        window.release();
        await window.deleting;
        store.failQueue = true;
        await expectNextClean(name);
        expect(store.queues, isNotEmpty);
      });

      test('a store that cannot drop: the delete completes, n#2 sends nothing '
          'of n#1 and works', () async {
        final String name = 'broken-$kind';
        if (outside) {
          outsideApp(name);
        }
        final FirebaseApp first = await create(name);
        await saved(first);
        failing = true;
        store.failQueue = true;
        await first.delete();
        expect(store.queues, isNotEmpty);
        await expectNextClean(name);
        store.failQueue = false;
        await (await FirebaseAnalyticsDart.clientFor(
          Firebase.app(name),
        )).flush();
        expect(store.queues, isEmpty);
      });
    });
  }
}
