// setDefaults and setConfigSettings wait for the state that an earlier run
// stored, so that the reads after them answer from it.

@TestOn('vm')
library;

import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_remote_config/firebase_remote_config.dart';
import 'package:firebase_remote_config_dart_platform/firebase_remote_config_dart_platform.dart';
import 'package:firebase_remote_config_dart_platform/src/firebase_remote_config_platform.dart';
import 'package:flutter_test/flutter_test.dart';

import 'harness.dart';

/// A store whose reads take [delay]; they never complete while it is null.
final class _SlowStore implements KeyValueStore {
  _SlowStore(this.inner, this.delay);

  final KeyValueStore inner;

  final Duration? delay;

  @override
  Future<String?> read(String key) async {
    final Duration? delay = this.delay;
    if (delay == null) {
      return Completer<String?>().future;
    }
    await Future<void>.delayed(delay);
    return inner.read(key);
  }

  @override
  Future<void> write(String key, String value) => inner.write(key, value);

  @override
  Future<void> remove(String key) => inner.remove(key);

  @override
  Future<String?> update(
    String key,
    String? Function(String? current) transform,
  ) => inner.update(key, transform);

  @override
  Stream<String> get changes => inner.changes;

  @override
  Future<void> close() => inner.close();
}

/// An app whose store holds the activated `flag: true` and that has not been
/// used since: created, used, deleted and created again.
Future<FirebaseRemoteConfig> restarted() async {
  final FirebaseApp app = await newApp();
  backend.entries = <String, String>{'flag': 'true'};
  final FirebaseRemoteConfig before = FirebaseRemoteConfig.instanceFor(
    app: app,
  );
  // The wait for this client's load does not stand for the next client's.
  await before.setDefaults(const <String, Object>{});
  await before.fetchAndActivate();
  await app.delete();
  return FirebaseRemoteConfig.instanceFor(
    app: await Firebase.initializeApp(name: app.name, options: options),
  );
}

void useStore(KeyValueStore store) {
  final DartRemoteConfigConfig saved = DartFirebaseRemoteConfig.config;
  DartFirebaseRemoteConfig.config = DartRemoteConfigConfig(
    store: store,
    httpClient: backend.client,
    languageCode: languageCode,
  );
  addTearDown(() => DartFirebaseRemoteConfig.config = saved);
}

final RemoteConfigSettings settings = RemoteConfigSettings(
  fetchTimeout: const Duration(seconds: 5),
  minimumFetchInterval: const Duration(hours: 1),
);

const Map<String, Object> defaults = <String, Object>{
  'flag': false,
  'only': 'default',
};

void main() {
  registerForTests();

  test('control: a read before any await answers from the defaults', () async {
    final FirebaseRemoteConfig remoteConfig = await restarted();
    expect(remoteConfig.getValue('flag').source, ValueSource.valueStatic);
    await remoteConfig.ensureInitialized();
    expect(remoteConfig.getBool('flag'), isTrue);
  });

  for (final String call in <String>['setDefaults', 'setConfigSettings']) {
    test('after $call alone the activated values of an earlier run are there, '
        'also from a slow store', () async {
      final FirebaseRemoteConfig remoteConfig = await restarted();
      useStore(_SlowStore(store, const Duration(milliseconds: 50)));
      await (call == 'setDefaults'
          ? remoteConfig.setDefaults(defaults)
          : remoteConfig.setConfigSettings(settings));
      expect(remoteConfig.getBool('flag'), isTrue);
      expect(remoteConfig.getValue('flag').source, ValueSource.valueRemote);
      expect(remoteConfig.lastFetchStatus, RemoteConfigFetchStatus.success);
      expect(
        remoteConfig.getString('only'),
        call == 'setDefaults' ? 'default' : '',
      );
    });
  }

  test(
    'the defaults and the settings count at once, before the wait',
    () async {
      final FirebaseRemoteConfig remoteConfig = await restarted();
      unawaited(remoteConfig.setDefaults(defaults));
      unawaited(remoteConfig.setConfigSettings(settings));
      expect(remoteConfig.getString('only'), 'default');
      expect(remoteConfig.settings.minimumFetchInterval.inHours, 1);
      await remoteConfig.ensureInitialized();
    },
  );

  test('a store that fails: both complete at once, without an error', () async {
    final FirebaseRemoteConfig remoteConfig = await restarted();
    store.failure = FailingStore.inUse;
    final Stopwatch watch = Stopwatch()..start();
    await remoteConfig.setDefaults(defaults);
    await remoteConfig.setConfigSettings(settings);
    expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
    expect(remoteConfig.getString('only'), 'default');
  });

  test('a store that hangs: they give up after two seconds in all, without an '
      'error', () async {
    final FirebaseRemoteConfig remoteConfig = await restarted();
    useStore(_SlowStore(store, null));
    final Stopwatch watch = Stopwatch()..start();
    await remoteConfig.setDefaults(defaults);
    expect(watch.elapsed, greaterThan(const Duration(milliseconds: 1900)));
    await remoteConfig.setConfigSettings(settings);
    expect(watch.elapsed, lessThan(const Duration(seconds: 4)));
    expect(remoteConfig.getBool('flag'), isFalse);
    expect(remoteConfig.getString('only'), 'default');
  });
}
