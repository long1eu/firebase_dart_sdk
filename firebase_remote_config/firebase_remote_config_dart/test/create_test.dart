// The create factory, the per-call fetchTimeout name and the sealed exception family of Remote Config.
@TestOn('vm')
library;

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_remote_config_dart/firebase_remote_config_dart.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';
import 'support/rc_unit_env.dart';

void main() {
  group('FirebaseRemoteConfig.create', () {
    test('completes when the stored records are loaded', () async {
      final RcUnitEnv env = RcUnitEnv();
      addTearDown(env.dispose);
      final FirebaseRemoteConfig first = env.newRemoteConfig();
      await first.fetchAndActivate();
      expect(first.getString('welcome'), 'hello');
      await first.close();

      // A new instance over the same store: with the constructor the records load in the background,
      // with create they are there when it returns.
      final FirebaseRemoteConfig second = await FirebaseRemoteConfig.create(
        env.app,
        installations: env.installations,
        httpClient: env.client,
      );
      addTearDown(second.close);
      expect(second.isInitialized, isTrue);
      expect(second.getString('welcome'), 'hello');
      expect(second.getValue('welcome').source, ValueSource.valueRemote);

      final FirebaseRemoteConfig third = FirebaseRemoteConfig(
        env.app,
        installations: env.installations,
        httpClient: env.client,
      );
      addTearDown(third.close);
      expect(third.isInitialized, isFalse);
      expect(third.getValue('welcome').source, ValueSource.valueStatic);
    });

    test(
      'fails with storage-error and closes the instance when the store cannot be read',
      () async {
        final FirebaseApp app = FirebaseApp.withOptions(
          fakeOptions,
          name: 'create-test-store',
        );
        final ScriptedStore store = ScriptedStore()
          ..before = (StoreOp op, String key) => throw StateError('no store');
        final FirebaseInstallations installations = FirebaseInstallations(
          app,
          store: store,
        );
        addTearDown(() async {
          await installations.close();
          await app.delete();
        });
        await expectLater(
          FirebaseRemoteConfig.create(app, installations: installations),
          throwsA(
            isA<RemoteConfigClientException>().having(
              (RemoteConfigClientException e) => e.errorCode,
              'errorCode',
              RemoteConfigErrorCode.storageError,
            ),
          ),
        );
      },
    );

    test('throws invalid-app-config for options that lack a project id', () {
      final RcUnitEnv env = RcUnitEnv();
      addTearDown(env.dispose);
      final FirebaseApp bare = FirebaseApp.withOptions(
        FirebaseOptions(apiKey: 'A${'x' * 38}', appId: '1:2:web:3'),
        name: 'create-test-bare',
      );
      expect(
        FirebaseRemoteConfig.create(bare, installations: env.installations),
        throwsA(isA<RemoteConfigClientException>()),
      );
    });
  });

  group('fetch', () {
    test('takes fetchTimeout per call, like the constructor', () async {
      final RcUnitEnv env = RcUnitEnv();
      addTearDown(env.dispose);
      final FirebaseRemoteConfig remoteConfig = env.newRemoteConfig();
      expect(remoteConfig.fetchTimeout, const Duration(seconds: 60));
      expect(
        await remoteConfig.fetch(fetchTimeout: const Duration(seconds: 5)),
        FetchResult.updated,
      );
      expect(
        remoteConfig.fetch(fetchTimeout: const Duration(seconds: -1)),
        throwsArgumentError,
      );
    });
  });
}
