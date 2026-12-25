import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:firebase_auth_secure_storage_dart/firebase_auth_secure_storage_dart.dart';
import 'package:secure_flow_store/secure_flow_store.dart'
    show SecretStoreOutcome;
import 'package:test/test.dart';

import '../fakes.dart';

const String _key = 'firebase_auth_providers_dart:api-key';
const String _session = '{"version":2,"refreshToken":"secret-refresh-token"}';
const String _ns = 'test-ns';
const String _account = '$_ns/$_key';
// The entry of a sign-out whose delete in the old storage failed.
final String _signedOut =
    'firebase_auth_secure_storage.signed-out:'
    '${sha256.convert(utf8.encode(_account))}';

// What that entry says about the copy the old storage holds.
String _markOf(String copy) => sha256.convert(utf8.encode(copy)).toString();

const SecretStoreError _storeDown = SecretStoreError(
  function: 'dlopen',
  message: 'not loaded',
);
const SecretStoreError _perValue = SecretStoreError(
  function: 'SecItemCopyMatching',
  status: -25308,
  message: 'interaction not allowed',
);

/// Root ignores the mode of a directory: the Linux container of the nightly run is root.
bool _isRoot() =>
    (Process.runSync('id', <String>['-u']).stdout as String).trim() == '0';

void main() {
  late FakeSecretStore store;
  late FakeOldStorage old;
  late List<SecureAuthStorageMigrationIssue> issues;

  setUp(() {
    store = FakeSecretStore();
    old = FakeOldStorage();
    issues = <SecureAuthStorageMigrationIssue>[];
  });

  SecureAuthStorage storage({bool migrate = false}) => SecureAuthStorage(
    namespace: _ns,
    store: store,
    migrateFrom: migrate ? old : null,
    onMigrationIssue: issues.add,
  );

  group('read, write, delete', () {
    test('write stores the value under the namespaced key', () async {
      await storage().write(_key, _session);
      expect(store.secrets, <String, String>{_account: _session});
    });

    test('read returns the stored value, or null', () async {
      expect(await storage().read(_key), isNull);
      store.secrets[_account] = _session;
      expect(await storage().read(_key), _session);
    });

    test('write of null deletes the value', () async {
      store.secrets[_account] = _session;
      await storage().write(_key, null);
      expect(store.secrets, isEmpty);
      expect(store.calls, <String>['delete $_account']);
    });

    test('a value stored without the namespace is not read', () async {
      store.secrets[_key] = _session;
      expect(await storage().read(_key), isNull);
    });

    test('works as the AuthStorage of FirebaseAuth', () {
      expect(storage(), isA<AuthStorage>());
    });
  });

  group('namespace', () {
    test('two namespaces keep separate sessions', () async {
      final SecureAuthStorage a = SecureAuthStorage(
        namespace: 'a',
        store: store,
      );
      final SecureAuthStorage b = SecureAuthStorage(
        namespace: 'b',
        store: store,
      );
      await a.write(_key, 'session a');
      await b.write(_key, 'session b');
      expect(await a.read(_key), 'session a');
      expect(await b.read(_key), 'session b');
    });

    test('an empty namespace is rejected', () {
      expect(
        () => SecureAuthStorage(namespace: '', store: store),
        throwsArgumentError,
      );
    });

    test('default: a hash of the executable path, as the Flutter package', () {
      // The same input gives the same value the Flutter package computes on
      // desktop: the first 16 hex digits of SHA-256 of the path.
      expect(
        SecureAuthStorage.namespaceFor(executable: '/usr/local/bin/tool'),
        'firebase_auth_secure_storage:$_toolHash',
      );
      expect(
        SecureAuthStorage.namespaceFor(executable: '/usr/local/bin/tool'),
        SecureAuthStorage.namespaceFor(executable: '/usr/local/bin/tool'),
      );
      expect(
        SecureAuthStorage.namespaceFor(executable: '/usr/local/bin/tool'),
        isNot(
          SecureAuthStorage.namespaceFor(executable: '/usr/local/bin/other'),
        ),
      );
    });

    test('the default is the one of the running program', () {
      final SecureAuthStorage s = SecureAuthStorage(store: store);
      expect(s.namespace, SecureAuthStorage.defaultNamespace());
      expect(
        SecureAuthStorage.defaultNamespace(),
        SecureAuthStorage.namespaceFor(executable: Platform.resolvedExecutable),
      );
    });

    test('the constructor does no I/O; the first use does', () async {
      final SecureAuthStorage s = storage(migrate: true);
      expect(store.calls, isEmpty);
      expect(old.calls, isEmpty);
      await s.read(_key);
      expect(store.calls, isNotEmpty);
    });

    test('the platform store is created without loading anything', () {
      expect(SecureAuthStorage.new, returnsNormally);
      expect(SecretStore.platform, returnsNormally);
    });
  });

  // The layout of the stored items. A change here makes every user sign in
  // again, and must stay in step with firebase_auth_secure_storage_flutter
  // (SecureAuthStorage.namespaceFor and keychainService in its
  // lib/src/secure_auth_storage.dart, desktop branch). The expected values
  // are literals, not built from the package's constants.
  group('stored layout (pinned)', () {
    test('default namespace: prefix, colon, 16 hex digits of SHA-256', () {
      // printf %s <path> | shasum -a 256 | cut -c1-16
      expect(
        SecureAuthStorage.namespaceFor(executable: '/usr/local/bin/tool'),
        'firebase_auth_secure_storage:a0c305c6d0861338',
      );
      expect(
        SecureAuthStorage.namespaceFor(
          executable: r'C:\Program Files\tool\tool.exe',
        ),
        'firebase_auth_secure_storage:0b2d8f2bcdf79e86',
      );
      expect(
        SecureAuthStorage.defaultNamespace(),
        matches(RegExp(r'^firebase_auth_secure_storage:[0-9a-f]{16}$')),
      );
    });

    test('account of a session: <namespace>/<key>', () async {
      final SecureAuthStorage explicit = storage();
      expect(
        explicit.storageKeyFor('firebase_auth_providers_dart:api-key'),
        'test-ns/firebase_auth_providers_dart:api-key',
      );
      await explicit.write('firebase_auth_providers_dart:api-key', 'v');
      expect(store.secrets.keys, <String>[
        'test-ns/firebase_auth_providers_dart:api-key',
      ]);

      final SecureAuthStorage byDefault = SecureAuthStorage(store: store);
      await byDefault.write('k', 'v');
      expect(
        store.secrets.keys.last,
        matches(RegExp(r'^firebase_auth_secure_storage:[0-9a-f]{16}/k$')),
      );
    });

    test('probe account: <namespace>/.probe-<pid>-<8 hex digits>', () async {
      expect(SecureAuthStorage.probeKey, '.probe');
      await storage().isAvailable();
      expect(
        store.calls.first,
        matches(RegExp('^write test-ns/\\.probe-$pid-[0-9a-f]{8}\$')),
      );
    });

    test('keychain service: firebase_auth_secure_storage', () {
      expect(SecureAuthStorage.keychainService, 'firebase_auth_secure_storage');
      expect(SecretStore.defaultService, 'firebase_auth_secure_storage');
    });
  });

  group('the store fails', () {
    test(
      'wrapped with platform, operation and cause, never the value',
      () async {
        store.failures['write'] = _storeDown;
        final Object error = await _errorOf(storage().write(_key, _session));
        expect(error, isA<SecureAuthStorageException>());
        final SecureAuthStorageException e =
            error as SecureAuthStorageException;
        expect(e.operation, 'write');
        expect(e.cause, same(_storeDown));
        expect(e.function, 'dlopen');
        expect(e.isUnavailable, isTrue);
        expect(
          e.platform,
          Platform.isMacOS ? 'macOS' : Platform.operatingSystem,
        );
        expect('$e', isNot(contains('secret-refresh-token')));
      },
    );

    test('a failed delete names the operation', () async {
      store.failures['delete'] = _perValue;
      final Object error = await _errorOf(storage().write(_key, null));
      expect((error as SecureAuthStorageException).operation, 'delete');
    });

    test('nothing is written to the old storage instead', () async {
      store.failures['write'] = _storeDown;
      await _errorOf(storage(migrate: true).write(_key, _session));
      expect(old.calls, isEmpty);
    });

    test('a failed operation does not block the next one', () async {
      final SecureAuthStorage s = storage();
      store.failures['write'] = _storeDown;
      await _errorOf(s.write(_key, _session));
      store.failures.clear();
      await s.write(_key, _session);
      expect(await s.read(_key), _session);
    });
  });

  group('isAvailable', () {
    /// The probe account of the first call recorded by the fake store.
    String probeOf(List<String> calls) {
      final String first = calls.first;
      expect(first, startsWith('write $_ns/.probe-'));
      return first.substring('write '.length);
    }

    test('writes, reads back and deletes the probe entry', () async {
      expect(await storage().isAvailable(), isTrue);
      final String probe = probeOf(store.calls);
      expect(store.calls, <String>[
        'write $probe',
        'read $probe',
        'delete $probe',
      ]);
      expect(store.secrets, isEmpty);
    });

    test('each call probes under a key of its own', () async {
      final SecureAuthStorage s = storage();
      await s.isAvailable();
      final String first = probeOf(store.calls);
      store.calls.clear();
      await s.isAvailable();
      expect(probeOf(store.calls), isNot(first));
    });

    test('two processes of one program probing at once both succeed', () async {
      // Both writes happen before either read, as when two processes start
      // together: with one shared probe key, the first would read back the
      // second's value and throw.
      final Completer<void> bothWritten = Completer<void>();
      store.beforeRead = () => bothWritten.future;
      final SecureAuthStorage a = storage();
      final SecureAuthStorage b = storage();
      final Future<List<bool>> results = Future.wait(<Future<bool>>[
        a.isAvailable(),
        b.isAvailable(),
      ]);
      while (store.calls.where((String c) => c.startsWith('write')).length <
          2) {
        await Future<void>.delayed(Duration.zero);
      }
      bothWritten.complete();
      expect(await results, <bool>[true, true]);
      expect(store.secrets, isEmpty);
    });

    test('false when the store is unavailable, nothing left behind', () async {
      store.failures['read'] = _storeDown;
      expect(await storage().isAvailable(), isFalse);
      expect(store.calls.last, 'delete ${probeOf(store.calls)}');
      expect(store.secrets, isEmpty);
    });

    test('false when the write is refused as unavailable', () async {
      store.failures['write'] = _storeDown;
      expect(await storage().isAvailable(), isFalse);
      expect(store.calls, <String>['write ${probeOf(store.calls)}']);
    });

    test('another failure is thrown', () async {
      store.failures['read'] = _perValue;
      final Object error = await _errorOf(storage().isAvailable());
      expect((error as SecureAuthStorageException).isUnavailable, isFalse);
      expect(store.secrets, isEmpty);
    });

    test('a probe that reads back different is thrown', () async {
      store.readFilter = (String? stored) => 'other';
      final Object error = await _errorOf(storage().isAvailable());
      expect(error, isA<SecureAuthStorageException>());
      expect((error as SecureAuthStorageException).operation, 'read');
      expect(error.isUnavailable, isFalse);
      expect(store.secrets, isEmpty);
    });

    test(
      'a failed delete after a failed read does not hide the read',
      () async {
        store.failures['read'] = _storeDown;
        store.failures['delete'] = _perValue;
        expect(await storage().isAvailable(), isFalse);
      },
    );

    test('a delete that cannot be verified does not decide: true', () async {
      // Every delete in a Flatpak or a snap on Linux. Before, the probe said
      // unreachable, isAvailable() said false, and the recipe of 0.1.1 moved
      // the session to a plain file.
      store.failures['delete'] = const SecretStoreError(
        function: 'secret_password_clear_sync',
        domain: 'g-io-error-quark',
        status: 15,
        message: 'the delete could not be checked',
        outcome: SecretStoreOutcome.unverified,
      );
      expect(await storage().isAvailable(), isTrue);
      // The store is used: a session is written there, and its sign-out
      // throws.
      final SecureAuthStorage s = storage();
      await s.write(_key, _session);
      expect(store.secrets[_account], _session);
      final Object error = await _errorOf(s.write(_key, null));
      expect((error as SecureAuthStorageException).operation, 'delete');
      expect(error.isUnavailable, isFalse);
    });

    test('any failed delete of the probe: true', () async {
      store.failures['delete'] = _storeDown;
      expect(await storage().isAvailable(), isTrue);
    });
  });

  group('migration', () {
    test('moves the session: write, read back, then delete the old', () async {
      old.values[_key] = _session;
      expect(await storage(migrate: true).read(_key), _session);
      expect(store.calls, <String>[
        'read $_account',
        'read $_signedOut',
        'write $_account',
        'read $_account',
      ]);
      expect(old.calls, <String>['read $_key', 'write $_key null']);
      expect(store.secrets[_account], _session);
      expect(old.values, isEmpty);
      expect(issues, isEmpty);
    });

    test('the old storage is not read when the store has it', () async {
      store.secrets[_account] = _session;
      old.values[_key] = 'older';
      expect(await storage(migrate: true).read(_key), _session);
      expect(old.calls, isEmpty);
    });

    test('nothing in either storage: null, nothing written', () async {
      expect(await storage(migrate: true).read(_key), isNull);
      expect(store.calls, <String>['read $_account']);
      expect(old.calls, <String>['read $_key']);
    });

    test('without migrateFrom nothing else is read', () async {
      old.values[_key] = _session;
      expect(await storage().read(_key), isNull);
      expect(old.calls, isEmpty);
    });

    test('the store write fails: thrown, old kept', () async {
      old.values[_key] = _session;
      store.failures['write'] = _perValue;
      await _errorOf(storage(migrate: true).read(_key));
      expect(old.values[_key], _session);
      expect(old.calls, <String>['read $_key']);
    });

    test('the read-back differs: new copy deleted, old kept, thrown', () async {
      old.values[_key] = _session;
      store.readFilter = (String? stored) => stored == null ? null : 'garbled';
      final Object error = await _errorOf(storage(migrate: true).read(_key));
      expect(error, isA<SecureAuthStorageMigrationException>());
      expect(
        (error as SecureAuthStorageMigrationException).cleanupError,
        isNull,
      );
      expect('$error', isNot(contains('secret-refresh-token')));
      expect(store.secrets, isEmpty);
      expect(old.values[_key], _session);
    });

    test('the read-back differs and the delete fails: both reported', () async {
      old.values[_key] = _session;
      store.readFilter = (String? stored) => stored == null ? null : 'garbled';
      store.failures['delete'] = _perValue;
      final Object error = await _errorOf(storage(migrate: true).read(_key));
      expect(
        (error as SecureAuthStorageMigrationException).cleanupError,
        isA<SecureAuthStorageException>(),
      );
      expect(old.values[_key], _session);
    });

    test('the read-back fails: thrown, old kept', () async {
      old.values[_key] = _session;
      int reads = 0;
      store.readFilter = (String? stored) {
        reads++;
        // The session, the entry of a sign-out, the read-back.
        if (reads == 3) {
          throw _perValue;
        }
        return stored;
      };
      final Object error = await _errorOf(storage(migrate: true).read(_key));
      expect(error, isA<SecureAuthStorageException>());
      expect(old.values[_key], _session);
      expect(store.calls.last, 'read $_account');
      expect(store.calls, hasLength(4));
    });

    test('the old storage cannot be read: null, reported', () async {
      old.readFailure = const FileSystemException('unreadable');
      expect(await storage(migrate: true).read(_key), isNull);
      expect(issues.single.step, MigrationStep.readOld);
      expect(issues.single.key, _key);
      expect(store.calls, <String>['read $_account']);
    });

    test('the old delete fails: value returned, reported', () async {
      old.values[_key] = _session;
      old.writeFailure = const FileSystemException('read-only');
      expect(await storage(migrate: true).read(_key), _session);
      expect(issues.single.step, MigrationStep.deleteOld);
      expect('${issues.single}', isNot(contains('secret-refresh-token')));
    });

    test('sign-out deletes the key from the old storage too', () async {
      old.values[_key] = _session;
      await storage(migrate: true).write(_key, null);
      expect(old.values, isEmpty);
      expect(old.calls, <String>['write $_key null']);
    });

    test('sign-in does not touch the old storage', () async {
      await storage(migrate: true).write(_key, _session);
      expect(old.calls, isEmpty);
    });

    test('a failed sign-out still deletes the old copy, and throws', () async {
      store.secrets[_account] = _session;
      old.values[_key] = 'old session';
      store.failures['delete'] = _perValue;
      final Object error = await _errorOf(
        storage(migrate: true).write(_key, null),
      );
      expect((error as SecureAuthStorageException).operation, 'delete');
      expect(old.values, isEmpty);
      // The store still holds the session; the old copy cannot come back
      // through a move.
      store.failures.clear();
      store.secrets.clear();
      expect(await storage(migrate: true).read(_key), isNull);
    });

    test('sign-out with a failing old storage completes, reported', () async {
      old.writeFailure = const FileSystemException('read-only');
      await storage(migrate: true).write(_key, null);
      expect(issues.single.step, MigrationStep.deleteOld);
    });

    group('a sign-out whose old delete failed', () {
      // The session moved, the old copy stayed, and the user signed out.
      Future<void> signedOutWithACopyLeft() async {
        old.values[_key] = _session;
        old.writeFailure = const FileSystemException('read-only');
        final SecureAuthStorage s = storage(migrate: true);
        expect(await s.read(_key), _session);
        await s.write(_key, null);
        expect(old.values[_key], _session);
        issues.clear();
        old.calls.clear();
        store.calls.clear();
      }

      test('the next start does not move the old copy back', () async {
        await signedOutWithACopyLeft();
        expect(await storage(migrate: true).read(_key), isNull);
        expect(store.secrets.containsKey(_account), isFalse);
        expect(store.calls, <String>['read $_account', 'read $_signedOut']);
        // The delete is tried again, and reported again.
        expect(old.calls, <String>['read $_key', 'write $_key null']);
        expect(issues.single.step, MigrationStep.deleteOld);
        // And at every later start.
        expect(await storage(migrate: true).read(_key), isNull);
        expect(store.secrets.containsKey(_account), isFalse);
      });

      test('the entry: no slash, no secret, pinned', () async {
        await signedOutWithACopyLeft();
        expect(store.secrets, <String, String>{_signedOut: _markOf(_session)});
        expect(
          _signedOut,
          'firebase_auth_secure_storage.signed-out:'
          '50e6ae9c85a1c0db3383f7efdd907c8b85f4c2a07a3d40a0ebb8b8134b2da666',
        );
        expect(_signedOut, isNot(contains('/')));
        expect(_signedOut, isNot(contains(_key)));
      });

      test('the entry is removed once the old delete has succeeded', () async {
        await signedOutWithACopyLeft();
        old.writeFailure = null;
        expect(await storage(migrate: true).read(_key), isNull);
        expect(old.values, isEmpty);
        expect(store.secrets, isEmpty);
        expect(issues, isEmpty);
        expect(store.calls, <String>[
          'read $_account',
          'read $_signedOut',
          'delete $_signedOut',
        ]);
      });

      test('the entry that cannot be removed does not fail the read', () async {
        await signedOutWithACopyLeft();
        old.writeFailure = null;
        store.failures['delete'] = _perValue;
        expect(await storage(migrate: true).read(_key), isNull);
        expect(old.values, isEmpty);
      });

      test('the entry cannot be read: thrown, nothing moved', () async {
        await signedOutWithACopyLeft();
        int reads = 0;
        store.readFilter = (String? stored) {
          reads++;
          if (reads == 2) {
            throw _perValue;
          }
          return stored;
        };
        final Object error = await _errorOf(storage(migrate: true).read(_key));
        expect((error as SecureAuthStorageException).operation, 'read');
        expect(store.secrets.containsKey(_account), isFalse);
        expect(old.calls, <String>['read $_key']);
      });

      test('a sign-in does not remove the entry', () async {
        await signedOutWithACopyLeft();
        final SecureAuthStorage s = storage(migrate: true);
        await s.write(_key, 'new session');
        expect(store.secrets[_signedOut], _markOf(_session));
        expect(await s.read(_key), 'new session');
        expect(store.secrets[_signedOut], _markOf(_session));
        // A sign-out that stopped after the delete in the store (a crash):
        // the entry of the first sign-out still holds the old copy back.
        store.secrets.remove(_account);
        expect(await storage(migrate: true).read(_key), isNull);
        expect(store.secrets.containsKey(_account), isFalse);
      });

      test('a sign-in and another sign-out: still signed out', () async {
        await signedOutWithACopyLeft();
        final SecureAuthStorage s = storage(migrate: true);
        await s.write(_key, 'new session');
        await s.write(_key, null);
        expect(store.secrets, <String, String>{_signedOut: _markOf(_session)});
        expect(await storage(migrate: true).read(_key), isNull);
      });

      test('the entry cannot be written: the sign-out throws', () async {
        old.values[_key] = _session;
        old.writeFailure = const FileSystemException('read-only');
        store.failures['write'] = _perValue;
        final Object error = await _errorOf(
          storage(migrate: true).write(_key, null),
        );
        expect(error, isA<SecureAuthStorageException>());
        expect((error as SecureAuthStorageException).operation, 'delete');
        expect(error.isUnavailable, isFalse);
        expect('$error', isNot(contains('secret-refresh-token')));
        expect(issues.single.step, MigrationStep.deleteOld);
      });

      test('the store delete fails too: that error, entry written', () async {
        store.secrets[_account] = _session;
        old.values[_key] = 'old session';
        old.writeFailure = const FileSystemException('read-only');
        store.failures['delete'] = _perValue;
        final Object error = await _errorOf(
          storage(migrate: true).write(_key, null),
        );
        expect((error as SecureAuthStorageException).operation, 'delete');
        expect(error.cause, _perValue);
        expect(store.secrets[_signedOut], _markOf('old session'));
      });

      test('the store delete and the entry fail: the delete error', () async {
        old.writeFailure = const FileSystemException('read-only');
        store.failures['delete'] = _perValue;
        store.failures['write'] = _storeDown;
        final Object error = await _errorOf(
          storage(migrate: true).write(_key, null),
        );
        expect((error as SecureAuthStorageException).cause, _perValue);
      });

      test(
        'no entry when the old delete works, or without migrateFrom',
        () async {
          old.values[_key] = _session;
          final SecureAuthStorage s = storage(migrate: true);
          expect(await s.read(_key), _session);
          await s.write(_key, null);
          expect(await s.read(_key), isNull);
          expect(store.calls.where((String c) => c.endsWith(_signedOut)), [
            'read $_signedOut',
          ]);
          expect(store.secrets, isEmpty);

          store.calls.clear();
          old.values[_key] = _session;
          final SecureAuthStorage plain = storage();
          expect(await plain.read(_key), isNull);
          await plain.write(_key, _session);
          await plain.write(_key, null);
          expect(store.calls, <String>[
            'read $_account',
            'write $_account',
            'delete $_account',
          ]);
        },
      );

      test('an entry without migrateFrom is not looked at', () async {
        store.secrets[_signedOut] = 'signed-out';
        final SecureAuthStorage plain = storage();
        await plain.write(_key, _session);
        expect(await plain.read(_key), _session);
        expect(store.calls, <String>['write $_account', 'read $_account']);
      });

      test('the entry does not hold the copy', () async {
        await signedOutWithACopyLeft();
        expect(store.secrets[_signedOut], hasLength(64));
        expect(store.secrets[_signedOut], isNot(contains('secret')));
      });

      test('a later sign-out deleted the copy: a session that comes to the '
          'old storage afterwards is moved', () async {
        await signedOutWithACopyLeft();
        old.writeFailure = null;
        final SecureAuthStorage s = storage(migrate: true);
        await s.write(_key, 'session Y');
        await s.write(_key, null);
        expect(old.values, isEmpty);
        // A version that keeps the session in the old storage signs in.
        old.values[_key] = 'session Z';
        store.calls.clear();
        expect(await storage(migrate: true).read(_key), 'session Z');
        expect(store.secrets, <String, String>{_account: 'session Z'});
        expect(old.values, isEmpty);
        expect(store.calls, <String>[
          'read $_account',
          'read $_signedOut',
          'write $_account',
          'read $_account',
          'delete $_signedOut',
        ]);
      });

      test('the old storage fails a delete of a key it does not hold: no '
          'entry, and a later session is moved', () async {
        old.writeFailure = const FileSystemException('read-only');
        await storage(migrate: true).write(_key, null);
        expect(issues.single.step, MigrationStep.deleteOld);
        expect(store.secrets, isEmpty);
        expect(store.calls, <String>['delete $_account']);
        old.writeFailure = null;
        old.values[_key] = 'session Z';
        expect(await storage(migrate: true).read(_key), 'session Z');
      });

      test('the entry outlived its copy (the process ended before it was '
          'removed): a later session is moved', () async {
        await signedOutWithACopyLeft();
        old.writeFailure = null;
        store.failures['delete'] = _perValue;
        expect(await storage(migrate: true).read(_key), isNull);
        store.failures.clear();
        expect(old.values, isEmpty);
        expect(store.secrets, <String, String>{_signedOut: _markOf(_session)});

        old.values[_key] = 'session Z';
        expect(await storage(migrate: true).read(_key), 'session Z');
        expect(store.secrets, <String, String>{_account: 'session Z'});
      });

      test('another session in the old storage is moved, the signed-out one '
          'put back is not', () async {
        await signedOutWithACopyLeft();
        old.values[_key] = 'session Z';
        expect(await storage(migrate: true).read(_key), 'session Z');
        // The old delete still fails: the copy stays, with no entry.
        expect(store.secrets, <String, String>{_account: 'session Z'});
        expect(issues.single.step, MigrationStep.deleteOld);

        store.secrets.clear();
        issues.clear();
        await signedOutWithACopyLeft();
        expect(await storage(migrate: true).read(_key), isNull);
        expect(await storage(migrate: true).read(_key), isNull);
      });

      test(
        'a stale entry that cannot be removed does not fail the move',
        () async {
          await signedOutWithACopyLeft();
          old.values[_key] = 'session Z';
          store.failures['delete'] = _perValue;
          expect(await storage(migrate: true).read(_key), 'session Z');
          expect(store.secrets[_account], 'session Z');
        },
      );

      test('the copy can be neither deleted nor read at the sign-out: no copy '
          'comes back, until one is deleted', () async {
        old.values[_key] = _session;
        old.writeFailure = const FileSystemException('read-only');
        old.readFailure = const FileSystemException('unreadable');
        await storage(migrate: true).write(_key, null);
        expect(store.secrets, <String, String>{_signedOut: '*'});
        expect(issues.single.step, MigrationStep.deleteOld);

        // Readable again, still not deletable: held back, and from now on
        // the entry is about this copy.
        old.readFailure = null;
        expect(await storage(migrate: true).read(_key), isNull);
        expect(store.secrets, <String, String>{_signedOut: _markOf(_session)});
        expect(await storage(migrate: true).read(_key), isNull);

        // Deletable: the copy and the entry go.
        old.writeFailure = null;
        expect(await storage(migrate: true).read(_key), isNull);
        expect(old.values, isEmpty);
        expect(store.secrets, isEmpty);
      });

      test('an entry for any copy is removed with the copy', () async {
        old.values[_key] = _session;
        store.secrets[_signedOut] = '*';
        expect(await storage(migrate: true).read(_key), isNull);
        expect(old.values, isEmpty);
        expect(store.secrets, isEmpty);
      });

      test('an entry for any copy that cannot be narrowed stays', () async {
        old.values[_key] = _session;
        old.writeFailure = const FileSystemException('read-only');
        store.secrets[_signedOut] = '*';
        store.failures['write'] = _perValue;
        expect(await storage(migrate: true).read(_key), isNull);
        expect(store.secrets, <String, String>{_signedOut: '*'});
      });

      test('each key has its own entry', () async {
        await signedOutWithACopyLeft();
        old.values['other'] = 'other session';
        expect(await storage(migrate: true).read('other'), 'other session');
      });

      test(
        'a FileAuthStorage in a directory that is read-only',
        () async {
          final Directory dir = await Directory.systemTemp.createTemp(
            'ssd_readonly',
          );
          addTearDown(() {
            Process.runSync('chmod', <String>['-R', '700', dir.path]);
            dir.deleteSync(recursive: true);
          });
          final String path = '${dir.path}/old/session.json';
          await FileAuthStorage(path).write(_key, _session);
          await FileAuthStorage(path).write('other', 'other session');
          Process.runSync('chmod', <String>['500', '${dir.path}/old']);
          SecureAuthStorage start() => SecureAuthStorage(
            namespace: _ns,
            store: store,
            migrateFrom: FileAuthStorage(path),
            onMigrationIssue: issues.add,
          );

          final SecureAuthStorage first = start();
          expect(await first.read(_key), _session);
          await first.write(_key, null);
          expect(await start().read(_key), isNull);
          expect(File(path).readAsStringSync(), contains(_key));

          // The directory can be written again: the copy goes.
          Process.runSync('chmod', <String>['700', '${dir.path}/old']);
          expect(await start().read(_key), isNull);
          expect(File(path).readAsStringSync(), isNot(contains(_key)));
          expect(store.secrets, isEmpty);
          expect(await start().read('other'), 'other session');
        },
        skip: Platform.isWindows
            ? 'needs chmod'
            : _isRoot()
            ? 'root deletes from a 0500 directory'
            : null,
      );
    });

    test('a write queued behind a move is not overwritten by it', () async {
      old.values[_key] = 'old session';
      final SecureAuthStorage s = storage(migrate: true);
      final Future<String?> moving = s.read(_key);
      final Future<void> writing = s.write(_key, 'new session');
      expect(await moving, 'old session');
      await writing;
      expect(await s.read(_key), 'new session');
    });

    test('from a real FileAuthStorage, which deletes its file', () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'ssd_migration',
      );
      addTearDown(() => dir.delete(recursive: true));
      final String path = '${dir.path}/session.json';
      final FileAuthStorage file = FileAuthStorage(path);
      await file.write(_key, _session);
      final SecureAuthStorage s = SecureAuthStorage(
        namespace: _ns,
        store: store,
        migrateFrom: file,
        onMigrationIssue: issues.add,
      );
      expect(await s.read(_key), _session);
      expect(store.secrets[_account], _session);
      expect(File(path).existsSync(), isFalse);
      expect(issues, isEmpty);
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

/// The first 16 hex digits of the SHA-256 of `/usr/local/bin/tool`
/// (`printf %s /usr/local/bin/tool | shasum -a 256`).
const String _toolHash = 'a0c305c6d0861338';
