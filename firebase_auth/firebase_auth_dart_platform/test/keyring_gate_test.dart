// The keyring gate of Linux (firebase_auth_secure_storage_flutter) under the
// default storage and the shim: a fake gate through
// SecureAuthStorage.keyringGateOverride, the plugin faked on its method
// channel. Every answer of the gate but a pass or "no session bus" refuses
// without a plugin call, as an unavailable store: the default storage then
// keeps the run in memory with the one line, a sign-in marks nothing and a
// sign-out marks `sign-out` (the rules of SecureDefaultStorage, unchanged).

import 'dart:async';
import 'dart:io';

import 'package:firebase_auth_dart_platform/src/secure_default_storage.dart';
import 'package:firebase_auth_dart_platform/src/storage.dart';
import 'package:firebase_auth_secure_storage_flutter/firebase_auth_secure_storage_flutter.dart'
    show KeyringGateResult, SecureAuthStorage, SecureAuthStorageException;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_secure_store.dart';

const String _key = 'firebase_auth_providers_dart:api-key:[DEFAULT]';
const String _session = '{"version":2,"refreshToken":"secure"}';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeSecureStore store;
  late Directory dir;
  late String sessionFile;
  late List<String> printed;
  late List<String> gateCalls;
  late DebugPrintCallback savedDebugPrint;

  setUp(() {
    store = FakeSecureStore();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStoreChannel, store.handle);
    dir = Directory.systemTemp.createTempSync('keyring_gate');
    sessionFile = '${dir.path}/app/firebase_auth_dart_platform/sessions.json';
    printed = <String>[];
    gateCalls = <String>[];
    savedDebugPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) => printed.add('$message');
    resetMemoryAnnouncement();
    SecureAuthStorage.resetKeyringGateForTesting();
    SecureAuthStorage.keyringGateTimeout = const Duration(milliseconds: 100);
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
  });

  tearDown(() {
    SecureAuthStorage.keyringGateOverride = null;
    SecureAuthStorage.keyringGateTimeout = const Duration(seconds: 60);
    SecureAuthStorage.resetKeyringGateForTesting();
    debugPrint = savedDebugPrint;
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStoreChannel, null);
    dir.deleteSync(recursive: true);
  });

  void gateAnswers(FutureOr<KeyringGateResult> Function() answer) {
    SecureAuthStorage.keyringGateOverride = (String accountPrefix) async {
      gateCalls.add(accountPrefix);
      return answer();
    };
  }

  Object? markOf(String key) => marksIn('$sessionFile.secure')?[key];

  // Each answer that refuses, with the code of the printed line.
  final Map<String, (FutureOr<KeyringGateResult> Function(), String)>
  refusals = <String, (FutureOr<KeyringGateResult> Function(), String)>{
    'timeout': (() => Completer<KeyringGateResult>().future, 'KeyringTimeout'),
    'locked': (() => KeyringGateResult.locked, 'KeyringLocked'),
    'unreachable': (() => KeyringGateResult.unreachable, 'KeyringUnreachable'),
    'a failure of the gate': (
      () => throw StateError('helper died'),
      'KeyringGateFailed',
    ),
  };

  group('the default storage', () {
    for (final MapEntry<
          String,
          (FutureOr<KeyringGateResult> Function(), String)
        >
        refusal
        in refusals.entries) {
      test('${refusal.key}: memory and the one line, no plugin call; a '
          'sign-in marks nothing, a sign-out marks sign-out', () async {
        gateAnswers(refusal.value.$1);
        final SecureDefaultStorage storage = secureDefaultStorage(sessionFile);

        expect(await storage.read(_key), isNull);
        expect(storage.usesMemory, isTrue);
        await storage.write(_key, _session);
        expect(await storage.read(_key), _session);
        expect(markOf(_key), isNull);
        expect(File(sessionFile).existsSync(), isFalse);

        await storage.write(_key, null);
        expect(await storage.read(_key), isNull);
        expect(markOf(_key), 'sign-out');

        expect(store.calls, isEmpty);
        expect(store.values, isEmpty);
        expect(printed.single, contains('secure store is unavailable'));
        expect(printed.single, contains('linux, write, ${refusal.value.$2}'));
      });
    }

    test('a sign-out as the first operation of a timed-out run marks '
        'sign-out and completes', () async {
      gateAnswers(() => Completer<KeyringGateResult>().future);
      final SecureDefaultStorage storage = secureDefaultStorage(sessionFile);
      await storage.write(_key, null);
      expect(markOf(_key), 'sign-out');
      expect(store.calls, isEmpty);
    });

    test('passed: the store is used (the probe, then the session)', () async {
      gateAnswers(() => KeyringGateResult.passed);
      final SecureDefaultStorage storage = secureDefaultStorage(sessionFile);
      await storage.write(_key, _session);
      expect(storage.usesMemory, isFalse);
      expect(store.valueOf(_key), _session);
      expect(store.calls, <String>['write', 'read', 'delete', 'write']);
      expect(gateCalls, hasLength(1));
      expect(printed, isEmpty);
    });

    test(
      'no session bus: the plugin is called and fails as before; memory',
      () async {
        gateAnswers(() => KeyringGateResult.noSessionBus);
        store.failures['write'] = PlatformException(
          code: 'Libsecret error',
          message: 'secret_service_get_sync: Cannot autolaunch D-Bus',
        );
        final SecureDefaultStorage storage = secureDefaultStorage(sessionFile);
        expect(await storage.read(_key), isNull);
        expect(storage.usesMemory, isTrue);
        expect(store.calls, contains('write'));
        expect(printed.single, contains('linux, write, Libsecret error'));
      },
    );

    test('a timed-out run, then a start whose gate passes: the session '
        'stored before is restored (the store was not touched)', () async {
      // On Linux the namespace is the hash of the executable: seed it there.
      final String stored = SecureAuthStorage().storageKeyFor(_key);
      store.values[stored] = _session;

      gateAnswers(() => Completer<KeyringGateResult>().future);
      final SecureDefaultStorage first = secureDefaultStorage(sessionFile);
      expect(await first.read(_key), isNull);
      await first.write(_key, '{"version":2,"refreshToken":"other"}');
      expect(store.values, <String, String>{stored: _session});

      SecureAuthStorage.resetKeyringGateForTesting();
      resetMemoryAnnouncement();
      gateAnswers(() => KeyringGateResult.passed);
      expect(await secureDefaultStorage(sessionFile).read(_key), _session);
    });
  });

  group("the shim over an app's own SecureAuthStorage", () {
    test('a sign-out that meets the timeout throws, and once the gate '
        'passed late the sign-out again deletes', () async {
      final Completer<KeyringGateResult> helper =
          Completer<KeyringGateResult>();
      gateAnswers(() => helper.future);
      final SecureAuthStorage own = SecureAuthStorage(namespace: 'app');
      store.values['app/$_key'] = _session;
      final FallbackStorage shim = FallbackStorage(own);

      final Object error = await _errorOf(shim.write(_key, null));
      expect(error, isA<SecureAuthStorageException>());
      final SecureAuthStorageException e = error as SecureAuthStorageException;
      expect(e.code, 'KeyringTimeout');
      expect(e.isUnavailable, isFalse);
      expect(store.values, <String, String>{'app/$_key': _session});

      helper.complete(KeyringGateResult.passed);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await shim.write(_key, null);
      expect(store.values, isEmpty);
      expect(gateCalls, <String>['app/.gate']);
    });

    test('a first read that meets the timeout throws instead of returning '
        'null at once', () async {
      gateAnswers(() => Completer<KeyringGateResult>().future);
      final FallbackStorage shim = FallbackStorage(
        SecureAuthStorage(namespace: 'app'),
      );
      final Object error = await _errorOf(shim.read(_key));
      expect((error as SecureAuthStorageException).code, 'KeyringTimeout');
      expect(error.isUnavailable, isTrue);
      expect(store.calls, isEmpty);
    });
  });
}

Future<Object> _errorOf(FutureOr<Object?> operation) async {
  try {
    await operation;
  } on Object catch (e) {
    return e;
  }
  fail('expected an error');
}
