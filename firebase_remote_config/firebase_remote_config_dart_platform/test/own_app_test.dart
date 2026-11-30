// The firebase_app_dart app of the adapter is its own: the one with the
// FlutterFire app's name, which the other platform packages share, is never
// created, used, changed or deleted here. With a firebase_core implementation
// that knows nothing of firebase_app_dart, as everywhere but on Linux.

@TestOn('vm')
library;

import 'dart:async';

import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:firebase_remote_config/firebase_remote_config.dart';
import 'package:firebase_remote_config_dart_platform/firebase_remote_config_dart_platform.dart';
import 'package:firebase_remote_config_dart_platform/src/app.dart';
import 'package:firebase_remote_config_dart_platform/src/firebase_remote_config_platform.dart';
import 'package:flutter_test/flutter_test.dart';

import 'harness.dart';
import 'window_core.dart';

final WindowCore core = WindowCore();

DartFirebaseRemoteConfig platformOf(FirebaseApp app) =>
    DartFirebaseRemoteConfig.forApp(app);

dart_app.FirebaseApp? dartAppNamed(String name) => dart_app.Firebase.apps
    .where((dart_app.FirebaseApp candidate) => candidate.name == name)
    .firstOrNull;

class _Provider extends dart_app.AuthTokenProvider {
  @override
  String get uid => 'alice';

  @override
  Future<dart_app.GetTokenResult> getAccessToken({
    required bool forceRefresh,
  }) async => dart_app.GetTokenResult('token-alice');

  @override
  Stream<dart_app.AuthTokenChange> get onTokenChanged =>
      const Stream<dart_app.AuthTokenChange>.empty();
}

/// What cloud_firestore_dart_platform 0.1.3 and firebase_storage_dart_platform
/// 0.2.1 do: an app they find is used as it is, and only one they create gets
/// a token provider.
dart_app.FirebaseApp publishedDartAppFor(FirebaseApp app) =>
    dartAppNamed(app.name) ??
    (dart_app.FirebaseApp.withOptions(
      dartOptionsOf(app.options),
      name: app.name,
    )..authProvider = _Provider());

Future<void> settleStreams(int count) async {
  for (int i = 0; i < 100 && backend.openStreams.length != count; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  setUpAll(() {
    // Before the first use of Firebase, which caches the implementation.
    FirebasePlatform.instance = core;
    FirebaseRemoteConfigDart.use(
      store: store,
      httpClient: backend.client,
      languageCode: languageCode,
      useDartCore: false,
    );
  });
  setUp(() {
    backend.reset();
    backend.entries = <String, String>{'greeting': 'remote'};
    freshStore();
    store.failure = null;
    core.holdDelete = null;
    core.failNextDelete = false;
  });
  tearDown(() async {
    for (final FirebaseApp app in Firebase.apps.toList()) {
      if (app.name != defaultFirebaseAppName) {
        await app.delete();
      }
    }
    for (final dart_app.FirebaseApp app in dart_app.Firebase.apps.toList()) {
      await app.delete();
    }
  });

  test('control: the published packages leave an app they find without a '
      'provider', () async {
    final FirebaseApp app = await newApp();
    final dart_app.FirebaseApp found = dart_app.FirebaseApp.withOptions(
      dartOptionsOf(options),
      name: app.name,
    );
    expect(publishedDartAppFor(app), same(found));
    expect(found.authProvider, same(found));
  });

  for (final bool named in <bool>[true, false]) {
    for (final String first in <String>['product', 'getter', 'fetch']) {
      test('${named ? 'a named' : 'the default'} app, $first first: the other '
          "package's app has its provider and stays", () async {
        final FirebaseApp app = named
            ? await newApp()
            : await Firebase.initializeApp(options: options);
        final FirebaseRemoteConfig remoteConfig =
            FirebaseRemoteConfig.instanceFor(app: app);
        switch (first) {
          case 'product':
            publishedDartAppFor(app);
          case 'getter':
            remoteConfig.getString('greeting');
          default:
            await remoteConfig.fetchAndActivate();
        }
        final dart_app.FirebaseApp shared = publishedDartAppFor(app);
        expect(shared.authProvider, isA<_Provider>());
        await remoteConfig.setConfigSettings(
          RemoteConfigSettings(
            fetchTimeout: const Duration(seconds: 10),
            minimumFetchInterval: Duration.zero,
          ),
        );
        await remoteConfig.fetchAndActivate();
        expect(remoteConfig.getString('greeting'), 'remote');
        expect(shared.authProvider, isA<_Provider>());

        final dart_app.FirebaseApp own = dartAppNamed(ownAppName(app.name))!;
        expect(platformOf(app).client.app, same(own));
        expect(own.authProvider, same(own), reason: 'no provider');
        expect(own.appCheckProvider, isNull);
        expect(dart_app.Firebase.apps, hasLength(2));
        for (final String header in <String>['x-firebase-appcheck', 'cookie']) {
          expect(
            backend.requests.where((request) => request.header(header) != null),
            isEmpty,
          );
        }
        expect(
          backend.requests.where(
            (request) =>
                (request.header('authorization') ?? '').contains('alice'),
          ),
          isEmpty,
        );
        if (named) {
          await app.delete();
          expect(dart_app.Firebase.apps, <Object>[shared]);
        }
      });
    }
  }

  test('a name that differs only in its end white space has an app of its '
      'own', () async {
    final List<FirebaseApp> apps = <FirebaseApp>[
      for (final String name in <String>['pad', 'pad ', ' pad'])
        await Firebase.initializeApp(name: name, options: options),
    ];
    final Set<Object> clients = <Object>{
      for (final FirebaseApp app in apps) platformOf(app).client,
    };
    expect(clients, hasLength(3));
    expect(
      dart_app.Firebase.apps
          .map((dart_app.FirebaseApp app) => app.name)
          .toSet(),
      hasLength(3),
    );
    await apps.first.delete();
    expect(dart_app.Firebase.apps, hasLength(2));
    expect(clients, contains(platformOf(apps[1]).client));
  });

  test('an app somebody else made under that name is not adopted', () async {
    final FirebaseApp app = await newApp();
    final dart_app.FirebaseApp foreign = createOwnApp(app);
    expect(
      () => platformOf(app).client,
      throwsA(isRemoteConfigCode('internal')),
    );
    await app.delete();
    expect(dart_app.Firebase.apps, <Object>[foreign], reason: 'not deleted');
  });

  test('clients that cannot be created leave no app behind', () async {
    final FirebaseApp app = await newApp(
      appOptions: const FirebaseOptions(
        apiKey: apiKey,
        appId: '1:1:web:1',
        messagingSenderId: '1',
        projectId: '',
      ),
    );
    for (int i = 0; i < 2; i++) {
      expect(
        () => platformOf(app).client,
        throwsA(
          isRemoteConfigCode('internal').having(
            (FirebaseException e) => e.message,
            'message',
            isNot(contains('already exists')),
          ),
        ),
      );
      expect(dart_app.Firebase.apps, isEmpty);
    }
  });

  test('first use while the delete runs: nothing of it serves the app created '
      'again', () async {
    final FirebaseApp app = await newApp();
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(app);
    final DartFirebaseRemoteConfig platform = platformOf(app);
    final dart_app.FirebaseApp inWindow = platform.client.app;
    expect(await platform.fetchAndActivate(), isTrue);
    window.release();
    await window.deleting;

    final FirebaseApp again = await Firebase.initializeApp(
      name: app.name,
      options: options,
    );
    final dart_app.FirebaseApp after = platformOf(again).client.app;
    expect(after, isNot(same(inWindow)));
    expect(dart_app.Firebase.apps, <Object>[after]);
    expect(publishedDartAppFor(again).authProvider, isA<_Provider>());
  });

  test('a delete closes the realtime stream and frees the name; the app '
      'created again has the same installation id and no values in '
      'memory', () async {
    final FirebaseApp app = await newApp();
    final DartFirebaseRemoteConfig platform = platformOf(app);
    await platform.fetchAndActivate();
    bool done = false;
    platform.onConfigUpdated.listen((_) {}, onDone: () => done = true);
    await settleStreams(1);
    expect(backend.openStreams, hasLength(1));

    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(app);
    await settleStreams(0);
    expect(backend.openStreams, isEmpty, reason: 'aborted in the window');
    expect(done, isTrue);
    expect(dart_app.Firebase.apps, isEmpty);
    window.release();
    await window.deleting;

    for (final String name in <String>['active', 'fetched']) {
      await store.remove(
        'remote_config/${dart_app.FirebaseApp.getPersistenceKeyFor(ownAppName(app.name), options.appId)}/$name',
      );
    }
    final FirebaseApp again = await Firebase.initializeApp(
      name: app.name,
      options: options,
    );
    expect(platformOf(again).getString('greeting'), '');
    await platformOf(again).fetch();
    expect(
      backend.fetches.map((r) => r.json['app_instance_id']).toSet(),
      hasLength(1),
      reason: 'one installation id',
    );
    expect(backend.to('firebaseinstallations.googleapis.com'), hasLength(1));
  });

  test('a fetch in flight when the app is deleted fails, and leaves nothing '
      'in the app created again', () async {
    final FirebaseApp app = await newApp();
    final Completer<void> gate = backend.fetchGate = Completer<void>();
    final Future<void> fetching = platformOf(app).fetch();
    final Future<void> failed = expectLater(
      fetching,
      throwsA(isA<FirebaseException>()),
    );
    while (backend.fetches.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await app.delete();
    final FirebaseApp again = await Firebase.initializeApp(
      name: app.name,
      options: options,
    );
    await platformOf(again).ensureInitialized();
    gate.complete();
    await failed;
    expect(await platformOf(again).activate(), isFalse);
    expect(dart_app.Firebase.apps, hasLength(1));
  });

  test('documented: the activated values and the custom signals survive a '
      'delete and a create again with the same options, as on the native '
      'plugins', () async {
    final FirebaseApp app = await newApp();
    final DartFirebaseRemoteConfig platform = platformOf(app);
    await platform.setCustomSignals(<String, Object?>{'who': 'u1'});
    await platform.fetchAndActivate();
    await app.delete();

    final FirebaseApp again = await Firebase.initializeApp(
      name: app.name,
      options: options,
    );
    await platformOf(again).ensureInitialized();
    expect(platform.getString('greeting'), 'remote');
    await platform.setConfigSettings(
      RemoteConfigSettings(
        fetchTimeout: const Duration(seconds: 10),
        minimumFetchInterval: Duration.zero,
      ),
    );
    await platform.fetch();
    expect(backend.fetches, hasLength(2));
    expect(backend.fetches.last.json['custom_signals'], <String, Object?>{
      'who': 'u1',
    });
  });

  for (final String firstUse in <String>['before', 'during']) {
    test('a core that removes the app first (the web): n#2 made while the '
        'delete of n#1 runs, first use $firstUse it, gets clients of its '
        'own after it', () async {
      core.removeFirst = true;
      addTearDown(() => core.removeFirst = false);
      final FirebaseApp app = await newApp();
      if (firstUse == 'before') {
        expect(platformOf(app).client, isNotNull);
      }
      final ({Future<void> deleting, void Function() release}) window =
          await core.startDelete(app);
      final FirebaseApp second = await Firebase.initializeApp(
        name: app.name,
        options: options,
      );
      final DartFirebaseRemoteConfig platform = platformOf(second);
      if (firstUse == 'before') {
        // n#1's service is still there.
        expect(() => platform.client, throwsA(isRemoteConfigCode('internal')));
      } else {
        // Replaced once at the next use: firebase_core forgets n#2's service
        // at the end of n#1's delete.
        expect(platform.client, isNotNull);
      }
      window.release();
      await window.deleting;

      final Object client = platform.client;
      expect(platform.client, same(client));
      expect(await platform.fetchAndActivate(), isTrue);
      expect(dart_app.Firebase.apps, hasLength(1));
      await second.delete();
      expect(dart_app.Firebase.apps, isEmpty);
    });
  }
}
