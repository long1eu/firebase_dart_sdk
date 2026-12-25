// Unit tests against a fake of the plugin's method channel: the calls go
// through the real FlutterSecureStorage and MethodChannelFlutterSecureStorage,
// and errors come back as the PlatformExceptions the native plugins send.

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:isolate' show RemoteError;

import 'package:crypto/crypto.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    show AuthStorage, InMemoryAuthStorage;
import 'package:firebase_auth_secure_storage_flutter/firebase_auth_secure_storage_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:firebase_auth_secure_storage_flutter/src/keyring_gate.dart'
    show keyringGateFor;
import 'package:firebase_auth_secure_storage_flutter/src/keyring_gate_io.dart'
    show runningUnderFlutterTest;
import 'package:secure_flow_store/secure_flow_store.dart'
    show SecretStoreProbeException;

const MethodChannel _channel = MethodChannel(
  'plugins.it_nomads.com/flutter_secure_storage',
);

/// The native side of the plugin: values by key, the calls it received, and
/// failures to inject per method.
class FakeSecureStore {
  final Map<String, String> values = <String, String>{};
  final List<MethodCall> calls = <MethodCall>[];

  /// Thrown (once per call) by the method of that name.
  final Map<String, Exception> failures = <String, Exception>{};

  /// Replaces the value `read` returns for a stored key (a corrupted write).
  final Map<String, String> readOverride = <String, String>{};

  Future<Object?> handle(MethodCall call) async {
    calls.add(call);
    final Exception? failure = failures[call.method];
    if (failure != null) {
      throw failure;
    }
    final Map<Object?, Object?> args = call.arguments as Map<Object?, Object?>;
    final String? key = args['key'] as String?;
    switch (call.method) {
      case 'read':
        return values.containsKey(key)
            ? readOverride[key] ?? values[key]
            : null;
      case 'write':
        values[key!] = args['value']! as String;
        return null;
      case 'delete':
        values.remove(key);
        return null;
    }
    throw MissingPluginException(call.method);
  }

  List<String> get methods => <String>[
    for (final MethodCall c in calls) c.method,
  ];

  Map<Object?, Object?> optionsOf(MethodCall call) =>
      (call.arguments as Map<Object?, Object?>)['options']!
          as Map<Object?, Object?>;
}

/// An old storage that records its calls and can fail them.
class RecordingStorage implements AuthStorage {
  final InMemoryAuthStorage _inner = InMemoryAuthStorage();
  final List<String> calls = <String>[];
  Exception? readFailure;
  Exception? writeFailure;

  @override
  FutureOr<String?> read(String key) {
    calls.add('read $key');
    final Exception? failure = readFailure;
    if (failure != null) {
      throw failure;
    }
    return _inner.read(key);
  }

  @override
  FutureOr<void> write(String key, String? value) {
    calls.add('write $key ${value ?? 'null'}');
    final Exception? failure = writeFailure;
    if (failure != null) {
      throw failure;
    }
    _inner.write(key, value);
  }

  String? peek(String key) => _inner.read(key);
  void seed(String key, String value) => _inner.write(key, value);
}

/// The shape of `WindowsException` of `package:win32` 6.x, which the Windows
/// implementation (Dart FFI, not the method channel) throws: the same
/// `toString()`. The class itself needs `dart:ffi`, so the tests use this.
class WindowsException implements Exception {
  const WindowsException(this.hr, {this.message = ''});

  final int hr;
  final String message;

  @override
  String toString() {
    final String code = '0x${hr.toRadixString(16).toUpperCase()}';
    return message.isEmpty
        ? 'WindowsException HRESULT($code)'
        : 'WindowsException HRESULT($code): $message';
  }
}

const int _accessDenied = 0x80070005;

const String _key = 'firebase_auth_providers_dart:api-key:[DEFAULT]';
const String _session = '{"version":2,"refreshToken":"r"}';
// The default namespace under flutter_test, whose platform is Android.
const String _stored = 'firebase_auth_secure_storage:sandbox/$_key';
// The entry of a sign-out whose delete in the old storage failed.
final String _signedOut =
    'firebase_auth_secure_storage.signed-out:'
    '${sha256.convert(utf8.encode(_stored))}';

// What that entry says about the copy the old storage holds.
String _markOf(String copy) => sha256.convert(utf8.encode(copy)).toString();

List<String?> _keysOf(FakeSecureStore store) => <String?>[
  for (final MethodCall c in store.calls)
    (c.arguments as Map<Object?, Object?>)['key'] as String?,
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // Before any test shortens it.
  final Duration defaultGateTimeout = SecureAuthStorage.keyringGateTimeout;
  late FakeSecureStore store;
  late List<SecureAuthStorageMigrationIssue> issues;

  setUp(() {
    store = FakeSecureStore();
    issues = <SecureAuthStorageMigrationIssue>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, store.handle);
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });

  SecureAuthStorage storage({AuthStorage? migrateFrom, String? namespace}) =>
      SecureAuthStorage(
        namespace: namespace,
        migrateFrom: migrateFrom,
        onMigrationIssue: issues.add,
      );

  group('read, write, delete', () {
    test('write stores the value under the namespaced key', () async {
      await storage().write(_key, _session);
      expect(store.values, <String, String>{_stored: _session});
    });

    test('read returns the stored value, or null', () async {
      final SecureAuthStorage s = storage();
      expect(await s.read(_key), isNull);
      store.values[_stored] = _session;
      expect(await s.read(_key), _session);
    });

    test('write of null deletes the value', () async {
      store.values[_stored] = _session;
      await storage().write(_key, null);
      expect(store.values, isEmpty);
      expect(store.methods, <String>['delete']);
    });

    test('a value stored without the namespace is not read', () async {
      store.values[_key] = 'the app own value';
      expect(await storage().read(_key), isNull);
    });
  });

  group('namespace', () {
    test('two namespaces keep separate sessions', () async {
      final SecureAuthStorage a = storage(namespace: 'com.example.a');
      final SecureAuthStorage b = storage(namespace: 'com.example.b');
      await a.write(_key, 'session a');
      await b.write(_key, 'session b');
      expect(await a.read(_key), 'session a');
      expect(await b.read(_key), 'session b');
      expect(store.values.keys, <String>[
        'com.example.a/$_key',
        'com.example.b/$_key',
      ]);
      expect(a.storageKeyFor('k'), 'com.example.a/k');
    });

    test('an empty namespace is rejected', () {
      expect(() => SecureAuthStorage(namespace: ''), throwsArgumentError);
    });

    test('desktop default: a hash of the executable path, stable', () {
      for (final String platform in <String>['macOS', 'linux', 'windows']) {
        final String a = SecureAuthStorage.namespaceFor(
          platform: platform,
          executable: '/Applications/A.app/Contents/MacOS/A',
        );
        expect(
          a,
          matches(RegExp(r'^firebase_auth_secure_storage:[0-9a-f]{16}$')),
        );
        expect(a, isNot(contains('Applications')));
        expect(
          SecureAuthStorage.namespaceFor(
            platform: platform,
            executable: '/Applications/A.app/Contents/MacOS/A',
          ),
          a,
        );
        expect(
          SecureAuthStorage.namespaceFor(
            platform: platform,
            executable: '/Applications/B.app/Contents/MacOS/B',
          ),
          isNot(a),
        );
      }
    });

    test('mobile and web default: the sandbox of the platform', () {
      for (final String platform in <String>['android', 'iOS']) {
        expect(
          SecureAuthStorage.namespaceFor(platform: platform, executable: '/x'),
          'firebase_auth_secure_storage:sandbox',
        );
      }
      expect(
        SecureAuthStorage.namespaceFor(platform: 'web'),
        'firebase_auth_secure_storage:web',
      );
    });

    test('two desktop programs do not see each other\'s sessions', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      final SecureAuthStorage a = storage(
        namespace: SecureAuthStorage.namespaceFor(
          platform: 'linux',
          executable: '/opt/a/a',
        ),
      );
      final SecureAuthStorage b = storage(
        namespace: SecureAuthStorage.namespaceFor(
          platform: 'linux',
          executable: '/opt/b/b',
        ),
      );
      await a.write(_key, 'session a');
      expect(await b.read(_key), isNull);
      await b.write(_key, null);
      expect(await a.read(_key), 'session a');
    });

    test('the default is the one of the running program', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      final SecureAuthStorage s = SecureAuthStorage();
      await s.write(_key, _session);
      final String expected = SecureAuthStorage.namespaceFor(
        platform: 'linux',
        executable: Platform.resolvedExecutable,
      );
      expect(s.namespace, expected);
      expect(store.values.keys.single, '$expected/$_key');
    });

    test('the constructor calls no plugin; the first use does', () async {
      final SecureAuthStorage s = SecureAuthStorage(
        migrateFrom: RecordingStorage(),
      );
      expect(store.calls, isEmpty);
      await s.read(_key);
      expect(store.calls, isNotEmpty);
    });
  });

  group('platform options', () {
    test('macOS: the data-protection keychain, a fixed service', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      await storage(namespace: 'ns').write(_key, _session);
      final Map<Object?, Object?> options = store.optionsOf(store.calls.single);
      expect(options['usesDataProtectionKeychain'], 'true');
      expect(options['accountName'], SecureAuthStorage.keychainService);
      expect(options.containsKey('groupId'), isFalse);
    });

    test('iOS: a fixed service', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      await storage().read(_key);
      final Map<Object?, Object?> options = store.optionsOf(store.calls.single);
      expect(options['accountName'], SecureAuthStorage.keychainService);
    });

    test('Android: the plugin defaults', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      await storage().read(_key);
      expect(
        store.optionsOf(store.calls.single),
        AndroidOptions.defaultOptions.toMap(),
      );
    });

    test('a storage passed in is used as it is', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final SecureAuthStorage s = SecureAuthStorage(
        storage: const FlutterSecureStorage(
          mOptions: MacOsOptions(usesDataProtectionKeychain: false),
        ),
      );
      await s.read(_key);
      final Map<Object?, Object?> options = store.optionsOf(store.calls.single);
      expect(options['usesDataProtectionKeychain'], 'false');
    });
  });

  group('the secure store is not available', () {
    test('Linux without a Secret Service: platform, cause, remedy', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      store.failures['read'] = PlatformException(
        code: 'Libsecret error',
        message: 'secret_service_get_sync: Cannot autolaunch D-Bus',
      );
      final Object error = await _errorOf(storage().read(_key));
      expect(error, isA<SecureAuthStorageException>());
      final SecureAuthStorageException e = error as SecureAuthStorageException;
      expect(e.platform, 'linux');
      expect(e.operation, 'read');
      expect(e.code, 'Libsecret error');
      expect(e.cause, isA<PlatformException>());
      expect(e.toString(), contains('Cannot autolaunch D-Bus'));
      expect(e.toString(), contains('gnome-keyring-daemon --unlock'));
      expect(e.toString(), contains('FileAuthStorage'));
    });

    test('Linux with a locked keyring', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      store.failures['write'] = PlatformException(code: 'KeyringLocked');
      final Object error = await _errorOf(storage().write(_key, _session));
      final SecureAuthStorageException e = error as SecureAuthStorageException;
      expect(e.operation, 'write');
      expect(e.remedy, contains('unlock the login keyring'));
    });

    test('a failed delete names the operation', () async {
      store.failures['delete'] = PlatformException(code: 'x');
      final Object error = await _errorOf(storage().write(_key, null));
      expect((error as SecureAuthStorageException).operation, 'delete');
    });

    test(
      'a failed delete is never unavailable and names no other storage',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        store.failures['delete'] = PlatformException(code: 'KeyringLocked');
        final Object error = await _errorOf(storage().write(_key, null));
        final SecureAuthStorageException e =
            error as SecureAuthStorageException;
        expect(e.operation, 'delete');
        expect(e.isUnavailable, isFalse);
        expect(e.remedy, contains('may still be in the secure store'));
        expect(e.remedy, contains('unlock it and sign out again'));
        expect(e.remedy, contains('revoke'));
        expect(e.remedy, isNot(contains('FileAuthStorage')));

        // The causes that make a read or a write unavailable.
        final List<(String, Exception)> causes = <(String, Exception)>[
          ('android', MissingPluginException('delete')),
          ('linux', PlatformException(code: 'KeyringLocked')),
          (
            'linux',
            PlatformException(
              code: 'Libsecret error',
              message: 'secret_service_get_sync: Cannot autolaunch D-Bus',
            ),
          ),
          (
            'macOS',
            PlatformException(
              code: 'Unexpected security result code',
              details: -34018,
            ),
          ),
          (
            'windows',
            const WindowsException(
              _accessDenied,
              message: 'Failure on CryptProtectData()',
            ),
          ),
        ];
        for (final (String platform, Exception cause) in causes) {
          final SecureAuthStorageException read = SecureAuthStorageException(
            platform: platform,
            operation: 'read',
            cause: cause,
          );
          final SecureAuthStorageException delete = SecureAuthStorageException(
            platform: platform,
            operation: 'delete',
            cause: cause,
          );
          expect(read.isUnavailable, isTrue, reason: '$read');
          expect(delete.isUnavailable, isFalse, reason: '$delete');
          expect(delete.remedy, contains('may still be in the secure store'));
          expect(delete.remedy, isNot(contains('FileAuthStorage')));
          expect(delete.remedy, isNot(contains('InMemoryAuthStorage')));
        }
      },
    );

    test('macOS without the entitlement', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      store.failures['write'] = PlatformException(
        code: 'Unexpected security result code',
        message: 'A required entitlement isn\'t present.',
        details: -34018,
      );
      final Object error = await _errorOf(storage().write(_key, _session));
      final SecureAuthStorageException e = error as SecureAuthStorageException;
      expect(e.platform, 'macOS');
      expect(e.remedy, contains('keychain-access-groups'));
      expect(e.remedy, contains('usesDataProtectionKeychain: false'));
      expect(e.toString(), contains('status -34018'));
    });

    test('iOS while the device is locked', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      store.failures['read'] = PlatformException(
        code: 'Unexpected security result code',
        details: -25308,
      );
      final Object error = await _errorOf(storage().read(_key));
      expect(
        (error as SecureAuthStorageException).remedy,
        contains('first_unlock'),
      );
    });

    test('Android Keystore failure points at Auto Backup', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      store.failures['read'] = PlatformException(
        code: 'Exception encountered',
        message: 'Failed to unwrap key',
      );
      final Object error = await _errorOf(storage().read(_key));
      expect(
        (error as SecureAuthStorageException).remedy,
        contains('allowBackup'),
      );
    });

    test('Windows without an interactive logon (SSH, a service)', () {
      final SecureAuthStorageException e = SecureAuthStorageException(
        platform: 'windows',
        operation: 'write',
        cause: const WindowsException(
          _accessDenied,
          message: 'Failure on CryptProtectData()',
        ),
      );
      expect(e.isUnavailable, isTrue);
      expect(e.remedy, contains('interactive logon'));
      expect(e.remedy, contains('SSH session or a Windows service'));
      expect(e.remedy, contains('not a permission problem of a directory'));
      expect(e.toString(), contains('HRESULT(0x80070005)'));
    });

    test('other Windows failures point at the DPAPI file', () {
      final SecureAuthStorageException e = SecureAuthStorageException(
        platform: 'windows',
        operation: 'read',
        cause: const WindowsException(
          0x8009000B,
          message: 'Failure on CryptUnprotectData()',
        ),
      );
      expect(e.isUnavailable, isFalse);
      expect(e.remedy, contains('flutter_secure_storage.dat'));
      expect(e.remedy, isNot(contains('interactive logon')));
    });

    test('the plugin is not registered', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, null);
      final Object error = await _errorOf(storage().read(_key));
      final SecureAuthStorageException e = error as SecureAuthStorageException;
      expect(e.cause, isA<MissingPluginException>());
      expect(e.code, isNull);
      expect(e.remedy, contains('not registered'));
    });

    test('nothing is written to the old storage instead', () async {
      final RecordingStorage old = RecordingStorage();
      store.failures['write'] = PlatformException(code: 'KeyringLocked');
      await _errorOf(storage(migrateFrom: old).write(_key, _session));
      expect(old.calls, isEmpty);
    });

    test('a failed operation does not block the next one', () async {
      final SecureAuthStorage s = storage();
      store.failures['write'] = PlatformException(code: 'x');
      await _errorOf(s.write(_key, _session));
      store.failures.clear();
      await s.write(_key, _session);
      expect(await s.read(_key), _session);
    });
  });

  group('the keyring gate of Linux', () {
    // A fake gate through SecureAuthStorage.keyringGateOverride: the real one
    // (a helper isolate on libsecret) does not run under flutter test. The
    // decision table: the plugin is called only after a pass or "no session
    // bus"; every other answer refuses without a plugin call, as unavailable
    // (never for a delete).
    late List<String> gateCalls;

    void gateAnswers(FutureOr<KeyringGateResult> Function() answer) {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      SecureAuthStorage.keyringGateOverride = (String accountPrefix) async {
        gateCalls.add(accountPrefix);
        return answer();
      };
    }

    setUp(() {
      gateCalls = <String>[];
      SecureAuthStorage.resetKeyringGateForTesting();
      SecureAuthStorage.keyringGateTimeout = const Duration(milliseconds: 100);
    });

    tearDown(() {
      SecureAuthStorage.keyringGateOverride = null;
      SecureAuthStorage.keyringGateTimeout = const Duration(seconds: 60);
      SecureAuthStorage.resetKeyringGateForTesting();
    });

    test('the timeout is 60 s', () {
      expect(defaultGateTimeout, const Duration(seconds: 60));
    });

    test('passed: the plugin is called, and the gate runs once per process, '
        'for every instance', () async {
      gateAnswers(() => KeyringGateResult.passed);
      await storage(namespace: 'ns').write(_key, _session);
      expect(await storage(namespace: 'ns').read(_key), _session);
      await storage(namespace: 'other').write(_key, null);
      expect(store.methods, <String>['write', 'read', 'delete']);
      expect(gateCalls, <String>['ns/.gate']);
    });

    test('the probe items are named after the namespace', () async {
      gateAnswers(() => KeyringGateResult.passed);
      await storage(namespace: 'ns').read(_key);
      expect(gateCalls, <String>['ns/.gate']);
    });

    test('no session bus: the plugin is called and fails as before, '
        'unavailable; the gate is not asked again', () async {
      gateAnswers(() => KeyringGateResult.noSessionBus);
      store.failures['write'] = PlatformException(
        code: 'Libsecret error',
        message: 'secret_service_get_sync: Cannot autolaunch D-Bus',
      );
      final SecureAuthStorageException e =
          await _errorOf(storage(namespace: 'ns').write(_key, _session))
              as SecureAuthStorageException;
      expect(e.code, 'Libsecret error');
      expect(e.isUnavailable, isTrue);
      expect(store.methods, <String>['write']);
      await _errorOf(storage(namespace: 'ns').write(_key, _session));
      expect(gateCalls, hasLength(1));
    });

    final Map<String, (FutureOr<KeyringGateResult> Function(), String)>
    refusals = <String, (FutureOr<KeyringGateResult> Function(), String)>{
      'locked': (() => KeyringGateResult.locked, 'KeyringLocked'),
      'unreachable (a dismissed "new keyring" prompt, no Secret Service)': (
        () => KeyringGateResult.unreachable,
        'KeyringUnreachable',
      ),
      'a SecretStoreProbeException': (
        () => throw const SecretStoreProbeException(
          operation: 'read',
          cause: FormatException('misbehaving store'),
        ),
        'KeyringGateFailed',
      ),
      'an error (a RemoteError of the helper)': (
        () => throw RemoteError('lookup failed', ''),
        'KeyringGateFailed',
      ),
      'a StateError': (() => throw StateError('bug'), 'KeyringGateFailed'),
    };
    for (final MapEntry<
          String,
          (FutureOr<KeyringGateResult> Function(), String)
        >
        refusal
        in refusals.entries) {
      test(
        '${refusal.key}: refused without a plugin call, unavailable for a '
        'read and a write, not for a delete; the next call asks again',
        () async {
          gateAnswers(refusal.value.$1);
          final SecureAuthStorage s = storage(namespace: 'ns');
          final SecureAuthStorageException read =
              await _errorOf(s.read(_key)) as SecureAuthStorageException;
          final SecureAuthStorageException write =
              await _errorOf(s.write(_key, _session))
                  as SecureAuthStorageException;
          final SecureAuthStorageException delete =
              await _errorOf(s.write(_key, null)) as SecureAuthStorageException;
          expect(store.calls, isEmpty);
          expect(store.values, isEmpty);
          for (final SecureAuthStorageException e
              in <SecureAuthStorageException>[read, write, delete]) {
            expect(e.platform, 'linux');
            expect(e.code, refusal.value.$2);
          }
          expect(read.operation, 'read');
          expect(read.isUnavailable, isTrue);
          expect(write.isUnavailable, isTrue);
          expect(delete.operation, 'delete');
          expect(delete.isUnavailable, isFalse);
          expect(read.toString(), contains('the plugin was not called'));
          expect(read.remedy, contains('was not touched'));
          expect(delete.remedy, contains('may still be in the secure store'));
          expect(delete.remedy, isNot(contains('FileAuthStorage')));
          // A gate that ended is not kept: each call asked again.
          expect(gateCalls, hasLength(3));
        },
      );
    }

    test('locked: the remedy of a locked keyring', () async {
      gateAnswers(() => KeyringGateResult.locked);
      final SecureAuthStorageException e =
          await _errorOf(storage().write(_key, _session))
              as SecureAuthStorageException;
      expect(e.remedy, contains('unlock the login keyring'));
      final SecureAuthStorageException delete =
          await _errorOf(storage().write(_key, null))
              as SecureAuthStorageException;
      expect(delete.remedy, contains('unlock it and sign out again'));
    });

    test('unreachable: the general remedy of Linux', () async {
      gateAnswers(() => KeyringGateResult.unreachable);
      final SecureAuthStorageException e =
          await _errorOf(storage().read(_key)) as SecureAuthStorageException;
      expect(e.remedy, contains('gnome-keyring-daemon --unlock'));
    });

    test('after a refusal, a pass lets the calls through', () async {
      KeyringGateResult answer = KeyringGateResult.locked;
      gateAnswers(() => answer);
      await _errorOf(storage(namespace: 'ns').write(_key, _session));
      answer = KeyringGateResult.passed;
      await storage(namespace: 'ns').write(_key, _session);
      expect(store.values, <String, String>{'ns/$_key': _session});
      expect(gateCalls, hasLength(2));
    });

    group('timeout', () {
      late Completer<KeyringGateResult> helper;

      setUp(() {
        helper = Completer<KeyringGateResult>();
        gateAnswers(() => helper.future);
      });

      test('no answer within the timeout: KeyringTimeout, unavailable, no '
          'plugin call', () async {
        final SecureAuthStorageException e =
            await _errorOf(storage().write(_key, _session))
                as SecureAuthStorageException;
        expect(e.code, 'KeyringTimeout');
        expect(e.isUnavailable, isTrue);
        expect(e.cause.toString(), contains('did not answer within'));
        expect(e.remedy, contains('a keyring prompt may be waiting'));
        expect(e.remedy, contains('was not touched'));
        expect(store.calls, isEmpty);
      });

      test('the remedy names the timeout in seconds', () async {
        SecureAuthStorage.keyringGateTimeout = const Duration(seconds: 1);
        final SecureAuthStorageException e =
            await _errorOf(storage().read(_key)) as SecureAuthStorageException;
        expect(e.remedy, contains('within 1 s'));
      });

      test('a delete that meets the timeout is not unavailable and says to '
          'answer the prompt', () async {
        final SecureAuthStorageException e =
            await _errorOf(storage().write(_key, null))
                as SecureAuthStorageException;
        expect(e.code, 'KeyringTimeout');
        expect(e.isUnavailable, isFalse);
        expect(e.remedy, contains('Answer it'));
        expect(e.remedy, contains('sign out again'));
        expect(store.calls, isEmpty);
      });

      test('while the helper still runs, later calls fail at once: no second '
          'wait, no second helper, no plugin call', () async {
        await _errorOf(storage().read(_key));
        SecureAuthStorage.keyringGateTimeout = const Duration(hours: 1);
        final SecureAuthStorageException e =
            await _errorOf(
                  storage(namespace: 'ns').write(_key, _session),
                ).timeout(const Duration(seconds: 5))
                as SecureAuthStorageException;
        expect(e.code, 'KeyringTimeout');
        expect(gateCalls, hasLength(1));
        expect(store.calls, isEmpty);
      });

      test('a late pass: later calls reach the plugin', () async {
        await _errorOf(storage().read(_key));
        helper.complete(KeyringGateResult.passed);
        await _settle();
        await storage().write(_key, _session);
        expect(store.methods, <String>['write']);
        expect(gateCalls, hasLength(1));
      });

      test('a late failure: the next call starts a new gate', () async {
        await _errorOf(storage().read(_key));
        helper.completeError(StateError('helper died'));
        await _settle();
        final Completer<KeyringGateResult> second =
            Completer<KeyringGateResult>()..complete(KeyringGateResult.passed);
        gateAnswers(() => second.future);
        await storage().write(_key, _session);
        expect(store.methods, <String>['write']);
        expect(gateCalls, hasLength(2));
      });

      test('callers that start while the gate runs share it', () async {
        SecureAuthStorage.keyringGateTimeout = const Duration(seconds: 5);
        final Future<void> first = storage().write(_key, _session);
        final Future<String?> second = storage(namespace: 'ns').read(_key);
        await _settle();
        helper.complete(KeyringGateResult.passed);
        await first;
        expect(await second, isNull);
        expect(gateCalls, hasLength(1));
        expect(store.methods, <String>['write', 'read']);
      });

      test('a sign-out refused by the gate still deletes from migrateFrom, '
          'and throws', () async {
        final RecordingStorage old = RecordingStorage()..seed(_key, _session);
        final Object error = await _errorOf(
          storage(migrateFrom: old).write(_key, null),
        );
        expect((error as SecureAuthStorageException).code, 'KeyringTimeout');
        expect(old.peek(_key), isNull);
        expect(store.calls, isEmpty);
      });

      test(
        'a read refused by the gate moves nothing from migrateFrom',
        () async {
          final RecordingStorage old = RecordingStorage()..seed(_key, _session);
          await _errorOf(storage(migrateFrom: old).read(_key));
          expect(old.calls, isEmpty);
          expect(old.peek(_key), _session);
        },
      );
    });

    test('no gate on Android, iOS, macOS and Windows', () async {
      gateAnswers(() => KeyringGateResult.locked);
      for (final TargetPlatform platform in <TargetPlatform>[
        TargetPlatform.android,
        TargetPlatform.iOS,
        TargetPlatform.macOS,
        TargetPlatform.windows,
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        await storage(namespace: 'ns').write(_key, _session);
      }
      expect(gateCalls, isEmpty);
      expect(store.methods, hasLength(4));
    });

    test('the gate chosen: the override, else none under flutter test, '
        'else the real one', () {
      Future<KeyringGateResult> real(String _) async =>
          KeyringGateResult.passed;
      Future<KeyringGateResult> fake(String _) async =>
          KeyringGateResult.locked;
      expect(runningUnderFlutterTest(), isTrue);
      expect(
        keyringGateFor(override: null, underFlutterTest: true, real: real),
        isNull,
      );
      expect(
        keyringGateFor(override: null, underFlutterTest: false, real: real),
        same(real),
      );
      expect(
        keyringGateFor(override: fake, underFlutterTest: true, real: real),
        same(fake),
      );
      expect(
        keyringGateFor(override: fake, underFlutterTest: false, real: real),
        same(fake),
      );
    });

    test('no real gate under flutter test: on Linux without an override the '
        'plugin is called at once', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      await storage(namespace: 'ns').write(_key, _session);
      expect(store.methods, <String>['write']);
    });
  });

  group('isUnavailable', () {
    SecureAuthStorageException error(String platform, Exception cause) =>
        SecureAuthStorageException(
          platform: platform,
          operation: 'read',
          cause: cause,
        );
    PlatformException apple(int status) => PlatformException(
      code: 'Unexpected security result code',
      details: status,
    );

    test('the store as a whole is missing or locked', () {
      final List<SecureAuthStorageException> unavailable =
          <SecureAuthStorageException>[
            error('android', MissingPluginException('read')),
            error('windows', MissingPluginException('read')),
            error('linux', PlatformException(code: 'KeyringLocked')),
            error(
              'linux',
              PlatformException(
                code: 'Libsecret error',
                message: 'secret_service_get_sync: Cannot autolaunch D-Bus',
              ),
            ),
            error('macOS', apple(-34018)),
            error('iOS', apple(-34018)),
            error('macOS', apple(-25291)),
            error('macOS', apple(-25307)),
            error(
              'windows',
              const WindowsException(
                _accessDenied,
                message: 'Failure on CryptProtectData()',
              ),
            ),
            error(
              'windows',
              const WindowsException(
                _accessDenied,
                message: 'Failure on CryptUnprotectData()',
              ),
            ),
          ];
      for (final SecureAuthStorageException e in unavailable) {
        expect(e.isUnavailable, isTrue, reason: '$e');
      }
    });

    test('a failure that may concern a stored value is not', () {
      final List<SecureAuthStorageException> available =
          <SecureAuthStorageException>[
            error('linux', PlatformException(code: 'StorageError')),
            error(
              'linux',
              PlatformException(
                code: 'Libsecret error',
                message: 'secret_password_lookupv_sync: timeout',
              ),
            ),
            error('linux', PlatformException(code: 'Libsecret error')),
            error('iOS', apple(-25308)),
            error('macOS', apple(-25300)),
            error(
              'android',
              PlatformException(
                code: 'Exception encountered',
                message: 'Failed to unwrap key',
              ),
            ),
            error('windows', PlatformException(code: 'KeyringLocked')),
            // Another DPAPI error: about a value, not the store.
            error(
              'windows',
              const WindowsException(
                0x8009000B,
                message: 'Failure on CryptUnprotectData()',
              ),
            ),
            error(
              'windows',
              const WindowsException(
                _accessDenied,
                message: 'Failure on LocalFree()',
              ),
            ),
            error(
              'windows',
              const WindowsException(
                0x8007000E,
                message: 'Failure on CryptProtectData()',
              ),
            ),
            error(
              'linux',
              const WindowsException(
                _accessDenied,
                message: 'Failure on CryptProtectData()',
              ),
            ),
            error('linux', Exception('not a platform exception')),
          ];
      for (final SecureAuthStorageException e in available) {
        expect(e.isUnavailable, isFalse, reason: '$e');
      }
    });
  });

  group('migration', () {
    test('moves the session: write, read back, then delete the old', () async {
      final RecordingStorage old = RecordingStorage()..seed(_key, _session);
      final SecureAuthStorage s = storage(migrateFrom: old);
      expect(await s.read(_key), _session);
      expect(store.values, <String, String>{_stored: _session});
      expect(old.peek(_key), isNull);
      expect(store.methods, <String>['read', 'read', 'write', 'read']);
      expect(_keysOf(store), <String>[_stored, _signedOut, _stored, _stored]);
      expect(old.calls, <String>['read $_key', 'write $_key null']);
      expect(issues, isEmpty);
    });

    test('the old storage is not read when the secure store has it', () async {
      final RecordingStorage old = RecordingStorage()..seed(_key, 'older');
      store.values[_stored] = _session;
      expect(await storage(migrateFrom: old).read(_key), _session);
      expect(old.calls, isEmpty);
      expect(old.peek(_key), 'older');
    });

    test('nothing in either storage: null, nothing written', () async {
      final RecordingStorage old = RecordingStorage();
      expect(await storage(migrateFrom: old).read(_key), isNull);
      expect(store.methods, <String>['read']);
      expect(old.calls, <String>['read $_key']);
    });

    test('without migrateFrom nothing else is read', () async {
      expect(await storage().read(_key), isNull);
      expect(store.methods, <String>['read']);
    });

    test('the secure write fails: rethrown, old kept', () async {
      final RecordingStorage old = RecordingStorage()..seed(_key, _session);
      store.failures['write'] = PlatformException(code: 'KeyringLocked');
      final Object error = await _errorOf(storage(migrateFrom: old).read(_key));
      expect(error, isA<SecureAuthStorageException>());
      expect((error as SecureAuthStorageException).operation, 'write');
      expect(old.peek(_key), _session);
      expect(old.calls, <String>['read $_key']);
    });

    test('the read-back differs: new copy deleted, old kept, thrown', () async {
      final RecordingStorage old = RecordingStorage()..seed(_key, _session);
      store.readOverride[_stored] = 'truncated';
      final Object error = await _errorOf(storage(migrateFrom: old).read(_key));
      expect(error, isA<SecureAuthStorageMigrationException>());
      expect(
        (error as SecureAuthStorageMigrationException).cleanupError,
        isNull,
      );
      expect(store.values, isEmpty);
      expect(old.peek(_key), _session);
      expect(old.calls, <String>['read $_key']);
    });

    test(
      'the read-back differs and the cleanup fails: both reported',
      () async {
        final RecordingStorage old = RecordingStorage()..seed(_key, _session);
        store.readOverride[_stored] = 'truncated';
        store.failures['delete'] = PlatformException(code: 'x');
        final Object error = await _errorOf(
          storage(migrateFrom: old).read(_key),
        );
        final SecureAuthStorageMigrationException e =
            error as SecureAuthStorageMigrationException;
        expect(e.cleanupError, isA<SecureAuthStorageException>());
        expect(e.toString(), contains('could not be deleted'));
        expect(e.toString(), isNot(contains(_key)));
        expect(old.peek(_key), _session);
      },
    );

    test('the read-back fails: rethrown, old kept', () async {
      final RecordingStorage old = RecordingStorage()..seed(_key, _session);
      final SecureAuthStorage s = storage(migrateFrom: old);
      var reads = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, (MethodCall call) {
            // The session, the entry of a sign-out, the read-back.
            if (call.method == 'read' && ++reads == 3) {
              throw PlatformException(code: 'x');
            }
            return store.handle(call);
          });
      final Object error = await _errorOf(s.read(_key));
      expect(error, isA<SecureAuthStorageException>());
      expect(old.peek(_key), _session);
      expect(store.methods, <String>['read', 'read', 'write']);
    });

    test('the old storage cannot be read: null, reported', () async {
      final RecordingStorage old = RecordingStorage()..seed(_key, _session);
      old.readFailure = const FormatException('permission denied');
      expect(await storage(migrateFrom: old).read(_key), isNull);
      expect(store.values, isEmpty);
      expect(issues.single.step, MigrationStep.readOld);
      expect(issues.single.key, _key);
      expect(issues.single.toString(), contains('permission denied'));
      expect(issues.single.toString(), isNot(contains(_key)));
    });

    test('the old delete fails: value returned, reported', () async {
      final RecordingStorage old = RecordingStorage()..seed(_key, _session);
      old.writeFailure = const FormatException('read-only');
      expect(await storage(migrateFrom: old).read(_key), _session);
      expect(store.values, <String, String>{_stored: _session});
      expect(old.peek(_key), _session);
      expect(issues.single.step, MigrationStep.deleteOld);
      expect(issues.single.toString(), contains('a copy of it remains'));
      expect(issues.single.toString(), isNot(contains(_key)));
    });

    test('sign-out deletes the key from the old storage too', () async {
      final RecordingStorage old = RecordingStorage()..seed(_key, _session);
      store.values[_stored] = _session;
      await storage(migrateFrom: old).write(_key, null);
      expect(store.values, isEmpty);
      expect(old.peek(_key), isNull);
    });

    test('a failed delete in the store still deletes the old copy', () async {
      final RecordingStorage old = RecordingStorage()..seed(_key, _session);
      store.values[_stored] = _session;
      store.failures['delete'] = PlatformException(code: 'x');
      final Object error = await _errorOf(
        storage(migrateFrom: old).write(_key, null),
      );
      expect(error, isA<SecureAuthStorageException>());
      expect((error as SecureAuthStorageException).operation, 'delete');
      expect(old.peek(_key), isNull);
    });

    test('sign-in does not touch the old storage', () async {
      final RecordingStorage old = RecordingStorage()..seed(_key, 'older');
      await storage(migrateFrom: old).write(_key, _session);
      expect(old.calls, isEmpty);
    });

    test('sign-out with a failing old storage completes, reported', () async {
      final RecordingStorage old = RecordingStorage()..seed(_key, _session);
      old.writeFailure = const FormatException('read-only');
      await storage(migrateFrom: old).write(_key, null);
      expect(issues.single.step, MigrationStep.deleteOld);
    });

    group('a sign-out whose old delete failed', () {
      // The session moved, the old copy stayed, and the user signed out.
      Future<RecordingStorage> signedOutWithACopyLeft() async {
        final RecordingStorage old = RecordingStorage()..seed(_key, _session);
        old.writeFailure = const FormatException('read-only');
        final SecureAuthStorage s = storage(migrateFrom: old);
        expect(await s.read(_key), _session);
        await s.write(_key, null);
        expect(old.peek(_key), _session);
        issues.clear();
        old.calls.clear();
        store.calls.clear();
        return old;
      }

      test('the next start does not move the old copy back', () async {
        final RecordingStorage old = await signedOutWithACopyLeft();
        expect(await storage(migrateFrom: old).read(_key), isNull);
        expect(store.values.containsKey(_stored), isFalse);
        expect(store.methods, <String>['read', 'read']);
        expect(_keysOf(store), <String>[_stored, _signedOut]);
        // The delete is tried again, and reported again.
        expect(old.calls, <String>['read $_key', 'write $_key null']);
        expect(issues.single.step, MigrationStep.deleteOld);
        // And at every later start.
        expect(await storage(migrateFrom: old).read(_key), isNull);
        expect(store.values.containsKey(_stored), isFalse);
      });

      test('the entry: no slash, no secret, pinned', () async {
        await signedOutWithACopyLeft();
        expect(store.values, <String, String>{_signedOut: _markOf(_session)});
        expect(
          _signedOut,
          'firebase_auth_secure_storage.signed-out:'
          'e47d86ae32a317a0a88c1f00f22b7c76f7b089685ecd813cd38cb76ea1460b3e',
        );
        expect(_signedOut, isNot(contains('/')));
        expect(_signedOut, isNot(contains(_key)));
      });

      test('the entry is removed once the old delete has succeeded', () async {
        final RecordingStorage old = await signedOutWithACopyLeft();
        old.writeFailure = null;
        expect(await storage(migrateFrom: old).read(_key), isNull);
        expect(old.peek(_key), isNull);
        expect(store.values, isEmpty);
        expect(issues, isEmpty);
        expect(store.methods, <String>['read', 'read', 'delete']);
        expect(_keysOf(store), <String>[_stored, _signedOut, _signedOut]);
      });

      test('the entry that cannot be removed does not fail the read', () async {
        final RecordingStorage old = await signedOutWithACopyLeft();
        old.writeFailure = null;
        store.failures['delete'] = PlatformException(code: 'x');
        expect(await storage(migrateFrom: old).read(_key), isNull);
        expect(old.peek(_key), isNull);
      });

      test('the entry cannot be read: thrown, nothing moved', () async {
        final RecordingStorage old = await signedOutWithACopyLeft();
        var reads = 0;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(_channel, (MethodCall call) {
              if (call.method == 'read' && ++reads == 2) {
                throw PlatformException(code: 'x');
              }
              return store.handle(call);
            });
        final Object error = await _errorOf(
          storage(migrateFrom: old).read(_key),
        );
        expect((error as SecureAuthStorageException).operation, 'read');
        expect(store.values.containsKey(_stored), isFalse);
        expect(old.calls, <String>['read $_key']);
      });

      test('a sign-in does not remove the entry', () async {
        final RecordingStorage old = await signedOutWithACopyLeft();
        final SecureAuthStorage s = storage(migrateFrom: old);
        await s.write(_key, 'new session');
        expect(store.values[_signedOut], _markOf(_session));
        expect(await s.read(_key), 'new session');
        expect(store.values[_signedOut], _markOf(_session));
        // A sign-out that stopped after the delete in the store (a crash):
        // the entry of the first sign-out still holds the old copy back.
        store.values.remove(_stored);
        expect(await storage(migrateFrom: old).read(_key), isNull);
        expect(store.values.containsKey(_stored), isFalse);
      });

      test('a sign-in and another sign-out: still signed out', () async {
        final RecordingStorage old = await signedOutWithACopyLeft();
        final SecureAuthStorage s = storage(migrateFrom: old);
        await s.write(_key, 'new session');
        await s.write(_key, null);
        expect(store.values, <String, String>{_signedOut: _markOf(_session)});
        expect(await storage(migrateFrom: old).read(_key), isNull);
      });

      test('the entry cannot be written: the sign-out throws', () async {
        final RecordingStorage old = RecordingStorage()..seed(_key, _session);
        old.writeFailure = const FormatException('read-only');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(_channel, (MethodCall call) {
              if (call.method == 'write') {
                throw PlatformException(code: 'x');
              }
              return store.handle(call);
            });
        final Object error = await _errorOf(
          storage(migrateFrom: old).write(_key, null),
        );
        expect(error, isA<SecureAuthStorageException>());
        expect((error as SecureAuthStorageException).operation, 'delete');
        expect(error.isUnavailable, isFalse);
        expect(issues.single.step, MigrationStep.deleteOld);
      });

      test('the store delete fails too: that error, entry written', () async {
        final RecordingStorage old = RecordingStorage()..seed(_key, _session);
        old.writeFailure = const FormatException('read-only');
        store.values[_stored] = _session;
        store.failures['delete'] = PlatformException(code: 'first');
        final Object error = await _errorOf(
          storage(migrateFrom: old).write(_key, null),
        );
        expect((error as SecureAuthStorageException).operation, 'delete');
        expect(error.code, 'first');
        expect(store.values[_signedOut], _markOf(_session));
      });

      test('the store delete and the entry fail: the delete error', () async {
        final RecordingStorage old = RecordingStorage();
        old.writeFailure = const FormatException('read-only');
        store.failures['delete'] = PlatformException(code: 'first');
        store.failures['write'] = PlatformException(code: 'second');
        final Object error = await _errorOf(
          storage(migrateFrom: old).write(_key, null),
        );
        expect((error as SecureAuthStorageException).code, 'first');
      });

      test(
        'no entry when the old delete works, or without migrateFrom',
        () async {
          final RecordingStorage old = RecordingStorage()..seed(_key, _session);
          final SecureAuthStorage s = storage(migrateFrom: old);
          expect(await s.read(_key), _session);
          await s.write(_key, null);
          expect(await s.read(_key), isNull);
          expect(
            _keysOf(store).where((String? key) => key == _signedOut),
            hasLength(1),
          );
          expect(store.values, isEmpty);

          store.calls.clear();
          store.values[_signedOut] = 'signed-out';
          final SecureAuthStorage plain = storage();
          expect(await plain.read(_key), isNull);
          await plain.write(_key, _session);
          await plain.write(_key, null);
          expect(_keysOf(store), <String>[_stored, _stored, _stored]);
        },
      );

      test('the entry does not hold the copy', () async {
        await signedOutWithACopyLeft();
        expect(store.values[_signedOut], hasLength(64));
        expect(store.values[_signedOut], isNot(contains('refreshToken')));
      });

      test('a later sign-out deleted the copy: a session that comes to the '
          'old storage afterwards is moved', () async {
        final RecordingStorage old = await signedOutWithACopyLeft();
        old.writeFailure = null;
        final SecureAuthStorage s = storage(migrateFrom: old);
        await s.write(_key, 'session Y');
        await s.write(_key, null);
        expect(old.peek(_key), isNull);
        // A version that keeps the session in the old storage signs in.
        old.seed(_key, 'session Z');
        store.calls.clear();
        expect(await storage(migrateFrom: old).read(_key), 'session Z');
        expect(store.values, <String, String>{_stored: 'session Z'});
        expect(old.peek(_key), isNull);
        expect(store.methods, <String>[
          'read',
          'read',
          'write',
          'read',
          'delete',
        ]);
        expect(_keysOf(store), <String>[
          _stored,
          _signedOut,
          _stored,
          _stored,
          _signedOut,
        ]);
      });

      test('the old storage fails a delete of a key it does not hold: no '
          'entry, and a later session is moved', () async {
        final RecordingStorage old = RecordingStorage()
          ..writeFailure = const FormatException('read-only');
        await storage(migrateFrom: old).write(_key, null);
        expect(issues.single.step, MigrationStep.deleteOld);
        expect(store.values, isEmpty);
        expect(store.methods, <String>['delete']);
        old.writeFailure = null;
        old.seed(_key, 'session Z');
        expect(await storage(migrateFrom: old).read(_key), 'session Z');
      });

      test('the entry outlived its copy (the process ended before it was '
          'removed): a later session is moved', () async {
        final RecordingStorage old = await signedOutWithACopyLeft();
        old.writeFailure = null;
        store.failures['delete'] = PlatformException(code: 'x');
        expect(await storage(migrateFrom: old).read(_key), isNull);
        store.failures.clear();
        expect(old.peek(_key), isNull);
        expect(store.values, <String, String>{_signedOut: _markOf(_session)});

        old.seed(_key, 'session Z');
        expect(await storage(migrateFrom: old).read(_key), 'session Z');
        expect(store.values, <String, String>{_stored: 'session Z'});
      });

      test('another session in the old storage is moved, the signed-out one '
          'put back is not', () async {
        final RecordingStorage old = await signedOutWithACopyLeft();
        old.writeFailure = null;
        old.seed(_key, 'session Z');
        old.writeFailure = const FormatException('read-only');
        expect(await storage(migrateFrom: old).read(_key), 'session Z');
        // The old delete still fails: the copy stays, with no entry.
        expect(store.values, <String, String>{_stored: 'session Z'});
        expect(issues.single.step, MigrationStep.deleteOld);

        store.values.clear();
        issues.clear();
        final RecordingStorage again = await signedOutWithACopyLeft();
        expect(await storage(migrateFrom: again).read(_key), isNull);
        expect(await storage(migrateFrom: again).read(_key), isNull);
      });

      test(
        'a stale entry that cannot be removed does not fail the move',
        () async {
          final RecordingStorage old = await signedOutWithACopyLeft();
          old.writeFailure = null;
          old.seed(_key, 'session Z');
          store.failures['delete'] = PlatformException(code: 'x');
          expect(await storage(migrateFrom: old).read(_key), 'session Z');
          expect(store.values[_stored], 'session Z');
        },
      );

      test('the copy can be neither deleted nor read at the sign-out: no copy '
          'comes back, until one is deleted', () async {
        final RecordingStorage old = RecordingStorage()..seed(_key, _session);
        old.writeFailure = const FormatException('read-only');
        old.readFailure = const FormatException('unreadable');
        await storage(migrateFrom: old).write(_key, null);
        expect(store.values, <String, String>{_signedOut: '*'});
        expect(issues.single.step, MigrationStep.deleteOld);

        // Readable again, still not deletable: held back, and from now on
        // the entry is about this copy.
        old.readFailure = null;
        expect(await storage(migrateFrom: old).read(_key), isNull);
        expect(store.values, <String, String>{_signedOut: _markOf(_session)});
        expect(await storage(migrateFrom: old).read(_key), isNull);

        // Deletable: the copy and the entry go.
        old.writeFailure = null;
        expect(await storage(migrateFrom: old).read(_key), isNull);
        expect(old.peek(_key), isNull);
        expect(store.values, isEmpty);
      });

      test('an entry for any copy is removed with the copy', () async {
        final RecordingStorage old = RecordingStorage()..seed(_key, _session);
        store.values[_signedOut] = '*';
        expect(await storage(migrateFrom: old).read(_key), isNull);
        expect(old.peek(_key), isNull);
        expect(store.values, isEmpty);
      });

      test('an entry for any copy that cannot be narrowed stays', () async {
        final RecordingStorage old = RecordingStorage()..seed(_key, _session);
        old.writeFailure = const FormatException('read-only');
        store.values[_signedOut] = '*';
        store.failures['write'] = PlatformException(code: 'x');
        expect(await storage(migrateFrom: old).read(_key), isNull);
        expect(store.values, <String, String>{_signedOut: '*'});
      });

      test('each key has its own entry', () async {
        final RecordingStorage old = await signedOutWithACopyLeft();
        old.writeFailure = null;
        old.seed('other', 'other session');
        expect(await storage(migrateFrom: old).read('other'), 'other session');
        expect(store.values[_signedOut], _markOf(_session));
      });
    });

    test('a write queued behind a move is not overwritten by it', () async {
      final RecordingStorage old = RecordingStorage()..seed(_key, 'older');
      final SecureAuthStorage s = storage(migrateFrom: old);
      final Future<String?> read = s.read(_key);
      final Future<void> write = s.write(_key, _session);
      expect(await read, 'older');
      await write;
      expect(store.values[_stored], _session);
    });

    test('issues are printed by default', () async {
      final List<String?> printed = <String?>[];
      final DebugPrintCallback saved = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) => printed.add(message);
      addTearDown(() => debugPrint = saved);
      final RecordingStorage old = RecordingStorage()
        ..readFailure = const FormatException('boom');
      await SecureAuthStorage(migrateFrom: old).read(_key);
      expect(
        printed.single,
        startsWith('firebase_auth_secure_storage_flutter:'),
      );
      expect(printed.single, contains('boom'));
    });
  });
}

Future<Object> _errorOf(Future<Object?> future) async {
  try {
    await future;
  } on Object catch (e) {
    return e;
  }
  fail('expected an error');
}

/// Lets the callbacks of completed futures and of zero timers run.
Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 20));
