// The default storage of the sessions: the secure store, against a fake of the
// flutter_secure_storage plugin's method channel (the real flutter_secure_storage
// and SecureAuthStorage in front of it), with the old session file and the
// marker as real files in a temporary directory. When the store is unavailable
// the session is kept in memory and no file holds it: the tests named TB0 to
// TB9 are those of the design note of 2026-12-02, section B. TB8 (a real
// locked keyring) is not here and not in CI: the secure-storage-linux job runs
// the pure Dart packages on a Secret Service, and the Flutter plugin's native
// Linux code needs a built Linux app, so the error shapes of a locked keyring
// (KeyringLocked, secret_service_get_sync) are those of the plugin's source.
//
// On Android, iOS, macOS and Linux the plugin talks to native code over that
// channel, so the fake stands where the native side is. The Windows
// implementation is Dart (FFI): one DPAPI-encrypted map in
// flutter_secure_storage.dat, plus the legacy C++ Credential Manager path over
// the channel on every read and write. WindowsLikePlatform below reproduces
// that, with the map in memory and DPAPI's failure thrown in the shape of
// package:win32's WindowsException; DPAPI itself is not run.

import 'dart:async';
import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_auth_dart_platform/firebase_auth_dart_platform.dart';
import 'package:firebase_auth_dart_platform/src/secure_default_storage.dart';
import 'package:firebase_auth_dart_platform/src/storage.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    show AuthStorage, FileAuthStorage;
import 'package:firebase_auth_secure_storage_flutter/firebase_auth_secure_storage_flutter.dart'
    show SecureAuthStorage, SecureAuthStorageException;
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_backend.dart';

const MethodChannel _channel = MethodChannel(
  'plugins.it_nomads.com/flutter_secure_storage',
);

/// The native side of the plugin: values by key, the calls it received, and
/// failures to inject (thrown at every call until removed).
class FakeSecureStore {
  final Map<String, String> values = <String, String>{};
  final List<String> calls = <String>[];

  /// Failures by method, for every key.
  final Map<String, Exception> failures = <String, Exception>{};

  /// Failures of a read of one session key (whatever the namespace).
  final Map<String, Exception> readFailures = <String, Exception>{};

  /// What a read of one session key returns instead of the stored value.
  final Map<String, String> readOverride = <String, String>{};

  Future<Object?> handle(MethodCall call) async {
    calls.add(call.method);
    final Map<Object?, Object?> args = call.arguments as Map<Object?, Object?>;
    final String key = args['key']! as String;
    final String sessionKey = key.substring(key.indexOf('/') + 1);
    final Exception? failure =
        failures[call.method] ??
        (call.method == 'read' ? readFailures[sessionKey] : null);
    if (failure != null) {
      throw failure;
    }
    switch (call.method) {
      case 'read':
        final String? stored = values[key];
        return stored == null ? null : readOverride[sessionKey] ?? stored;
      case 'write':
        values[key] = args['value']! as String;
        return null;
      case 'delete':
        values.remove(key);
        return null;
    }
    throw MissingPluginException(call.method);
  }

  /// The value stored for the session key [key], whatever the namespace.
  String? valueOf(String key) {
    for (final MapEntry<String, String> entry in values.entries) {
      if (entry.key.endsWith('/$key')) {
        return entry.value;
      }
    }
    return null;
  }
}

/// A storage that records the keys it was asked for.
class RecordingStorage implements AuthStorage {
  RecordingStorage(this._inner);

  final AuthStorage _inner;
  final List<String> calls = <String>[];

  @override
  FutureOr<String?> read(String key) {
    calls.add('read $key');
    return _inner.read(key);
  }

  @override
  FutureOr<void> write(String key, String? value) {
    calls.add('write $key');
    return _inner.write(key, value);
  }
}

/// The shape of `WindowsException` of `package:win32` 6.x (the same
/// `toString()`); the class itself needs `dart:ffi`.
class WindowsException implements Exception {
  const WindowsException(this.hr, this.message);

  final int hr;
  final String message;

  @override
  String toString() =>
      'WindowsException HRESULT(0x${hr.toRadixString(16).toUpperCase()}): '
      '$message';
}

/// Behaves like `FlutterSecureStorageWindows` of flutter_secure_storage_windows
/// 4.2.2: the values live in one map (the DPAPI file, [dat] here), saved whole
/// at every change; a read of a key the map lacks asks the legacy channel
/// (then deletes it there), and every read and write deletes the key there.
/// [protectFailure] is thrown where `CryptProtectData` fails, and
/// [unprotectFailure] where `CryptUnprotectData` fails on a non-empty file,
/// which the plugin then deletes ("Delete corrupt file").
class WindowsLikePlatform extends MethodChannelFlutterSecureStorage {
  final Map<String, String> dat = <String, String>{};
  Exception? protectFailure;
  Exception? unprotectFailure;

  Map<String, String> _load() {
    final Exception? failure = unprotectFailure;
    if (failure != null && dat.isNotEmpty) {
      dat.clear();
      throw failure;
    }
    return Map<String, String>.of(dat);
  }

  void _save(Map<String, String> map) {
    final Exception? failure = protectFailure;
    if (failure != null) {
      throw failure;
    }
    dat
      ..clear()
      ..addAll(map);
  }

  @override
  Future<String?> read({
    required String key,
    required Map<String, String> options,
  }) async {
    final Map<String, String> map = _load();
    String? result = map[key];
    if (result == null) {
      final String? legacy = await super.read(key: key, options: options);
      if (legacy != null) {
        result = map[key] = legacy;
        _save(map);
      }
    }
    await super.delete(key: key, options: options);
    return result;
  }

  @override
  Future<void> write({
    required String key,
    required String value,
    required Map<String, String> options,
  }) async {
    _save(_load()..[key] = value);
    await super.delete(key: key, options: options);
  }

  @override
  Future<void> delete({
    required String key,
    required Map<String, String> options,
  }) async {
    final Map<String, String> map = _load();
    if (map.remove(key) != null) {
      _save(map);
    }
    await super.delete(key: key, options: options);
  }
}

const String _key = 'firebase_auth_providers_dart:api-key:[DEFAULT]';
const String _other = 'firebase_auth_providers_dart:api-key:second';
const String _session = '{"version":2,"refreshToken":"file"}';
const String _secureSession = '{"version":2,"refreshToken":"secure"}';

/// A refresh token no file may hold, and a session with it.
const String _token = 'refresh-token-kept-off-the-disk';
const String _tokenSession = '{"version":2,"refreshToken":"$_token"}';

/// The API key of the apps of the tests through FirebaseAuth: no printed line
/// may contain it.
const String _apiKey = 'AIzaApiKeyKeptOutOfTheLogs';

/// The storage of each app of the tests through FirebaseAuth, by app name:
/// `FirebaseAuthDart.use` is called once for the file.
final Map<String, AuthStorage> _storageOf = <String, AuthStorage>{};

final FakeBackend _backend = FakeBackend();

/// The paths of the files under [dir] whose content contains [text].
List<String> _filesContaining(Directory dir, String text) => <String>[
  for (final FileSystemEntity entity in dir.listSync(recursive: true))
    if (entity is File && entity.readAsStringSync().contains(text)) entity.path,
];

/// The calls of a probe that succeeds.
const List<String> _probeCalls = <String>['write', 'read', 'delete'];

PlatformException _keyringLocked() => PlatformException(code: 'KeyringLocked');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    FirebaseAuthDart.use(
      storageFor: (FirebaseApp app) => _storageOf[app.name]!,
      httpClient: _backend.client,
      useDartCore: true,
    );
  });

  late FakeSecureStore store;
  late Directory dir;
  late String sessionFile;
  late List<String> printed;
  late DebugPrintCallback savedDebugPrint;

  setUp(() {
    store = FakeSecureStore();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, store.handle);
    dir = Directory.systemTemp.createTempSync('secure_default_storage');
    sessionFile = '${dir.path}/app/firebase_auth_dart_platform/sessions.json';
    printed = <String>[];
    savedDebugPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) => printed.add('$message');
    resetMemoryAnnouncement();
  });

  tearDown(() {
    FlutterSecureStoragePlatform.instance = MethodChannelFlutterSecureStorage();
    debugPrint = savedDebugPrint;
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
    dir.deleteSync(recursive: true);
  });

  Future<void> seedFile(String key, String value) =>
      FileAuthStorage(sessionFile).write(key, value);

  Future<String?> fileValue(String key) =>
      FileAuthStorage(sessionFile).read(key);

  void seedSecure(String key, String value) =>
      store.values['firebase_auth_secure_storage:sandbox/$key'] = value;

  Future<String?> markOf(String key) =>
      FileAuthStorage('$sessionFile.secure').read(key);

  void lockKeyring() {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    store.failures['read'] = _keyringLocked();
    store.failures['write'] = _keyringLocked();
    store.failures['delete'] = _keyringLocked();
  }

  /// A new process: a new default storage over the same store and files.
  SecureDefaultStorage restart() {
    resetMemoryAnnouncement();
    store.calls.clear();
    return secureDefaultStorage(sessionFile);
  }

  Future<FirebaseApp> newApp(String name, AuthStorage storage) {
    _storageOf[name] = storage;
    return Firebase.initializeApp(
      name: name,
      options: const FirebaseOptions(
        apiKey: _apiKey,
        appId: '1:1:web:1',
        messagingSenderId: '1',
        projectId: 'demo-unit',
      ),
    );
  }

  group('the secure store is the default', () {
    test('defaultStorage is the secure default, one object, no I/O', () {
      expect(defaultStorage(), isA<SecureDefaultStorage>());
      expect(defaultStorage(), same(defaultStorage()));
      expect(store.calls, isEmpty);
    });

    test('TB0 (control): with the store available the session is in the '
        'store, and no sessions.json is created', () async {
      final SecureDefaultStorage storage = secureDefaultStorage(sessionFile);
      await storage.write(_key, _tokenSession);
      expect(store.valueOf(_key), _tokenSession);
      expect(await storage.read(_key), _tokenSession);
      expect(File(sessionFile).existsSync(), isFalse);
      expect(_filesContaining(dir, _token), isEmpty);
      expect(storage.usesMemory, isFalse);
      expect(printed, isEmpty);
    });

    test(
      'without a file system nothing is read but the secure store',
      () async {
        final SecureDefaultStorage storage = secureDefaultStorage(null);
        expect(await storage.read(_key), isNull);
        expect(store.calls, <String>[..._probeCalls, 'read']);
      },
    );
  });

  group('migration from the session file', () {
    test('TB4: a session in the old file moves to the secure store, and the '
        'file loses it', () async {
      await seedFile(_key, _session);
      final SecureDefaultStorage storage = secureDefaultStorage(sessionFile);
      expect(await storage.read(_key), _session);
      expect(store.valueOf(_key), _session);
      // Read back and compared before the file lost it.
      expect(store.calls, <String>[..._probeCalls, 'read', 'write', 'read']);
      expect(File(sessionFile).existsSync(), isFalse);
    });

    test('TB5: an old file, a run without the store and without a write, '
        'then a run with the store: the session is restored into the '
        'store', () async {
      await seedFile(_key, _tokenSession);
      lockKeyring();
      final SecureDefaultStorage locked = restart();
      expect(await locked.read(_key), isNull);
      expect(locked.usesMemory, isTrue);
      expect(await fileValue(_key), _tokenSession);
      expect(await markOf(_key), isNull);

      store.failures.clear();
      expect(await restart().read(_key), _tokenSession);
      expect(store.valueOf(_key), _tokenSession);
      expect(File(sessionFile).existsSync(), isFalse);
    });

    test('when both hold a session, the secure one wins and the file loses '
        'its copy', () async {
      await seedFile(_key, _tokenSession);
      seedSecure(_key, _secureSession);
      final SecureDefaultStorage storage = secureDefaultStorage(sessionFile);
      expect(await storage.read(_key), _secureSession);
      expect(store.valueOf(_key), _secureSession);
      expect(await fileValue(_key), isNull);
      expect(_filesContaining(dir, _token), isEmpty);
    });

    test('a marker that cannot be written: the moved session is deleted from '
        'the file all the same, and a sign-out is not undone at the next '
        'start', () async {
      await seedFile(_key, _tokenSession);
      // A directory where the marker file should be: its write fails.
      File('$sessionFile.secure/in-the-way').createSync(recursive: true);
      final SecureDefaultStorage storage = secureDefaultStorage(sessionFile);

      expect(await storage.read(_key), _tokenSession);
      expect(store.valueOf(_key), _tokenSession);
      expect(_filesContaining(dir, _token), isEmpty);
      expect(printed.single, contains('marker of the secure store could not'));
      expect(printed.single, isNot(contains(_key)));

      await storage.write(_key, null);
      expect(store.valueOf(_key), isNull);

      expect(await restart().read(_key), isNull);
      expect(store.valueOf(_key), isNull);
      expect(_filesContaining(dir, _token), isEmpty);
    });

    test('a marker that cannot be written and a session in both: a sign-out '
        'deletes the file\'s copy too', () async {
      await seedFile(_key, _tokenSession);
      seedSecure(_key, _secureSession);
      File('$sessionFile.secure/in-the-way').createSync(recursive: true);
      // The storage `SecureAuthStorage` deletes from at a sign-out.
      final MarkingFileStorage old = MarkingFileStorage(
        FileAuthStorage(sessionFile),
        SecureStoreMarker(FileAuthStorage('$sessionFile.secure')),
      );
      await old.write(_key, null);
      expect(await fileValue(_key), isNull);
      expect(_filesContaining(dir, _token), isEmpty);
      expect(printed.single, contains('marker of the secure store could not'));
    });
  });

  group('the probe', () {
    test('macOS without the entitlement: reads answer null, writes fail; the '
        'session is kept in memory, with one line', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      store.failures['write'] = PlatformException(
        code: 'Unexpected security result code',
        message: 'A required entitlement is not present.',
        details: -34018,
      );
      await seedFile(_key, _session);
      final SecureDefaultStorage storage = secureDefaultStorage(sessionFile);

      expect(await storage.read(_key), isNull);
      expect(storage.usesMemory, isTrue);
      await storage.write(_key, _secureSession);
      expect(await storage.read(_key), _secureSession);
      expect(File(sessionFile).existsSync(), isFalse);
      expect(store.calls, <String>['write']);
      expect(store.values, isEmpty);
      expect(printed, hasLength(1));
      expect(
        printed.single,
        contains('(macOS, write, Unexpected security result code)'),
      );
      expect(printed.single, contains('errSecMissingEntitlement'));
      expect(printed.single, contains('kept in memory until the program ends'));
      // Not the free text of the plugin.
      expect(printed.single, isNot(contains('A required entitlement')));
    });

    test('a successful probe leaves no entry behind', () async {
      final SecureDefaultStorage storage = secureDefaultStorage(sessionFile);
      expect(await storage.read(_key), isNull);
      expect(store.calls, <String>[..._probeCalls, 'read']);
      expect(store.values, isEmpty);
      // The probe never touches the session file.
      expect(File(sessionFile).existsSync(), isFalse);
    });

    test('a read-back that fails as unavailable: the entry is deleted, and '
        'the run uses memory', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      store.readFailures[SecureDefaultStorage.probeKey] = _keyringLocked();
      await seedFile(_key, _session);
      final SecureDefaultStorage storage = secureDefaultStorage(sessionFile);
      expect(await storage.read(_key), isNull);
      expect(storage.usesMemory, isTrue);
      expect(await fileValue(_key), _session);
      expect(store.calls, <String>['write', 'read', 'delete']);
      expect(store.values, isEmpty);
      expect(printed, hasLength(1));
    });

    test('a read-back that differs: the entry is deleted and the error is '
        'thrown; the next operation probes again', () async {
      store.readOverride[SecureDefaultStorage.probeKey] = 'something else';
      final SecureDefaultStorage storage = secureDefaultStorage(sessionFile);
      await expectLater(
        storage.read(_key),
        throwsA(
          isA<SecureAuthStorageException>().having(
            (SecureAuthStorageException e) => '$e',
            'message',
            contains('probe value read back'),
          ),
        ),
      );
      expect(store.values, isEmpty);
      expect(storage.usesMemory, isFalse);
      expect(printed, isEmpty);

      store.readOverride.clear();
      store.calls.clear();
      await storage.write(_key, _secureSession);
      expect(store.calls, <String>[..._probeCalls, 'write']);
      expect(store.valueOf(_key), _secureSession);
    });

    test('a probe error that is not "unavailable" is thrown: no fallback, the '
        'entry deleted, the file not used', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      store.readFailures[SecureDefaultStorage.probeKey] = PlatformException(
        code: 'Libsecret error',
        message: 'secret_password_lookupv_sync: timeout',
      );
      await seedFile(_key, _session);
      final SecureDefaultStorage storage = secureDefaultStorage(sessionFile);
      await expectLater(
        storage.read(_key),
        throwsA(isA<SecureAuthStorageException>()),
      );
      expect(storage.usesMemory, isFalse);
      expect(store.values, isEmpty);
      expect(printed, isEmpty);
      expect(await fileValue(_key), _session);
    });

    test('callers that start while the probe runs wait for it: one probe, '
        'and the store when it succeeds', () async {
      seedSecure(_key, _secureSession);
      final SecureDefaultStorage storage = secureDefaultStorage(sessionFile);
      final List<String?> values = await Future.wait(<Future<String?>>[
        storage.read(_key),
        storage.read(_other),
      ]);
      expect(values, <String?>[_secureSession, null]);
      expect(store.calls.where((String c) => c == 'write'), hasLength(1));
      expect(store.calls.where((String c) => c == 'delete'), hasLength(1));
    });
  });

  group('Windows (DPAPI)', () {
    late WindowsLikePlatform windows;

    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      windows = WindowsLikePlatform();
      FlutterSecureStoragePlatform.instance = windows;
    });

    test('without an interactive logon (SSH, a service) CryptProtectData is '
        'refused: the session is kept in memory, with one line', () async {
      windows.protectFailure = const WindowsException(
        0x80070005,
        'Failure on CryptProtectData()',
      );
      await seedFile(_key, _session);
      final SecureDefaultStorage storage = secureDefaultStorage(sessionFile);

      expect(await storage.read(_key), isNull);
      expect(storage.usesMemory, isTrue);
      await storage.write(_key, _secureSession);
      expect(await storage.read(_key), _secureSession);
      expect(File(sessionFile).existsSync(), isFalse);
      expect(windows.dat, isEmpty);
      // The probe's write failed before the legacy path was reached.
      expect(store.calls, isEmpty);
      expect(printed, hasLength(1));
      expect(printed.single, contains('(windows, write, WindowsException)'));
      expect(printed.single, contains('interactive logon'));
      expect(printed.single, contains('kept in memory until the program ends'));
    });

    test(
      'without an interactive logon, a file of an earlier desktop session '
      'cannot be decrypted either: memory, and the plugin has deleted it',
      () async {
        windows
          ..dat['firebase_auth_secure_storage:x/$_key'] = _secureSession
          ..protectFailure = const WindowsException(
            0x80070005,
            'Failure on CryptProtectData()',
          )
          ..unprotectFailure = const WindowsException(
            0x80070005,
            'Failure on CryptUnprotectData()',
          );
        await seedFile(_key, _session);
        final SecureDefaultStorage storage = secureDefaultStorage(sessionFile);
        expect(await storage.read(_key), isNull);
        expect(storage.usesMemory, isTrue);
        expect(printed.single, contains('(windows, write, WindowsException)'));
        expect(windows.dat, isEmpty);
        expect(await fileValue(_key), _session);
      },
    );

    test(
      'another DPAPI failure of the probe is thrown: memory is not used',
      () async {
        windows.protectFailure = const WindowsException(
          0x8007000E,
          'Failure on CryptProtectData()',
        );
        final SecureDefaultStorage storage = secureDefaultStorage(sessionFile);
        await expectLater(
          storage.read(_key),
          throwsA(isA<SecureAuthStorageException>()),
        );
        expect(storage.usesMemory, isFalse);
        expect(printed, isEmpty);
      },
    );

    test('with an interactive logon the session goes to the DPAPI map, and '
        'the legacy channel is asked on every read and write', () async {
      await seedFile(_key, _session);
      final SecureDefaultStorage storage = secureDefaultStorage(sessionFile);

      expect(await storage.read(_key), _session);
      expect(storage.usesMemory, isFalse);
      expect(windows.dat.length, 1);
      expect(windows.dat.keys.single, endsWith('/$_key'));
      expect(windows.dat.values.single, _session);
      expect(File(sessionFile).existsSync(), isFalse);
      // Probe: write (delete legacy), read (delete legacy), delete (delete
      // legacy); the session: read (legacy read, delete), move (write,
      // delete), read back (delete).
      expect(store.calls, <String>[
        'delete',
        'delete',
        'delete',
        'read',
        'delete',
        'delete',
        'delete',
      ]);
      expect(printed, isEmpty);
    });
  });

  group('an unavailable secure store', () {
    // Each shape of "unavailable" the harness has; the Windows one is a
    // failure of the Dart implementation, not of the channel.
    final Map<String, void Function()> shapes = <String, void Function()>{
      'no plugin': () => TestDefaultBinaryMessengerBinding
          .instance
          .defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, null),
      'a locked keyring': () => lockKeyring(),
      'no Secret Service': () {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        store.failures['write'] = PlatformException(
          code: 'Libsecret error',
          message: 'secret_service_get_sync: Cannot autolaunch D-Bus',
        );
      },
      'macOS without the keychain entitlement': () {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        store.failures['write'] = PlatformException(
          code: 'Unexpected security result code',
          message: 'A required entitlement is not present.',
          details: -34018,
        );
      },
      'Windows, DPAPI access denied': () {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        FlutterSecureStoragePlatform.instance = WindowsLikePlatform()
          ..protectFailure = const WindowsException(
            0x80070005,
            'Failure on CryptProtectData()',
          );
      },
    };
    for (final MapEntry<String, void Function()> shape in shapes.entries) {
      test('TB1 (${shape.key}): after a sign-in no file holds the refresh '
          'token, and a second storage restores nothing', () async {
        shape.value();
        final SecureDefaultStorage storage = secureDefaultStorage(sessionFile);

        expect(await storage.read(_key), isNull);
        expect(storage.usesMemory, isTrue);
        await storage.write(_key, _tokenSession);
        // Signed in for the run.
        expect(await storage.read(_key), _tokenSession);

        // The directory holds the marker and nothing with the token.
        expect(File(sessionFile).existsSync(), isFalse);
        expect(await markOf(_key), 'sign-out');
        expect(
          _filesContaining(dir, 'sign-out').single,
          endsWith('sessions.json.secure'),
        );
        expect(_filesContaining(dir, _token), isEmpty);
        expect(store.values, isEmpty);

        // A second storage object on the same directory.
        expect(await secureDefaultStorage(sessionFile).read(_key), isNull);
        expect(printed.single, contains('secure store is unavailable'));
        expect(
          printed.single,
          contains('kept in memory until the program ends'),
        );
        expect(printed.single, contains('pass storageFor'));
        expect(printed.single, isNot(contains('\n')));
      });
    }

    test('TB2, TB3: an old sessions.json is not read; a sign-in deletes its '
        'entry and marks it; the next run with the store starts signed '
        'out', () async {
      await seedFile(_key, _tokenSession);
      lockKeyring();
      // As secureDefaultStorage builds it, with the reads of the file counted.
      final RecordingStorage file = RecordingStorage(
        FileAuthStorage(sessionFile),
      );
      final SecureStoreMarker marker = SecureStoreMarker(
        FileAuthStorage('$sessionFile.secure'),
      );
      final SecureDefaultStorage storage = SecureDefaultStorage(
        secure: SecureAuthStorage(
          migrateFrom: MarkingFileStorage(file, marker),
        ),
        direct: SecureAuthStorage(),
        legacyFile: file,
        marker: marker,
      );

      // TB2. Counted before the sign-in: deleting the entry reads the file.
      expect(await storage.read(_key), isNull);
      expect(await storage.read(_key), isNull);
      expect(file.calls, isEmpty);
      expect(await fileValue(_key), _tokenSession);

      await storage.write(_key, _secureSession);
      expect(await storage.read(_key), _secureSession);
      expect(await fileValue(_key), isNull);
      expect(await markOf(_key), 'sign-out');
      expect(_filesContaining(dir, 'refreshToken'), isEmpty);

      // TB3.
      store.failures.clear();
      final SecureDefaultStorage unlocked = restart();
      expect(await unlocked.read(_key), isNull);
      expect(unlocked.usesMemory, isFalse);
      expect(store.valueOf(_key), isNull);
      expect(await fileValue(_key), isNull);
      expect(await markOf(_key), 'secure');
    });

    test('a sign-out in a run without the store deletes the old entry '
        'too', () async {
      await seedFile(_key, _tokenSession);
      lockKeyring();
      await restart().write(_key, null);
      expect(File(sessionFile).existsSync(), isFalse);
      expect(await markOf(_key), 'sign-out');

      store.failures.clear();
      expect(await restart().read(_key), isNull);
      expect(store.values, isEmpty);
    });

    test('without a file system there is no marker, and memory all the '
        'same', () async {
      store.failures['read'] = MissingPluginException('read');
      final SecureDefaultStorage storage = secureDefaultStorage(null);
      expect(await storage.read(_key), isNull);
      await storage.write(_key, _session);
      expect(await storage.read(_key), _session);
      expect(printed.single, contains('in memory until the program ends'));
      expect(dir.listSync(recursive: true), isEmpty);
    });

    test('TB7: one line per process, not per storage or per call, without '
        'the session, the token or the session key', () async {
      lockKeyring();
      final SecureDefaultStorage first = secureDefaultStorage(sessionFile);
      final SecureDefaultStorage second = secureDefaultStorage(sessionFile);
      await first.read(_key);
      await first.write(_key, _tokenSession);
      await first.read(_other);
      await second.read(_key);
      await second.write(_other, _tokenSession);
      await second.write(_key, null);
      expect(second.usesMemory, isTrue);
      expect(printed, hasLength(1));
      expect(printed.single, contains('(linux, write, KeyringLocked)'));
      expect(printed.single, contains('unlock the login keyring'));
      expect(printed.single, isNot(contains(_token)));
      expect(printed.single, isNot(contains('refreshToken')));
      expect(printed.single, isNot(contains(_key)));
      expect(printed.single, isNot(contains('api-key')));
    });

    test(
      'operations started before the first answer go to the same place',
      () async {
        store.failures['read'] = MissingPluginException('read');
        await seedFile(_other, _session);
        final SecureDefaultStorage storage = secureDefaultStorage(sessionFile);
        final List<String?> values = await Future.wait(<Future<String?>>[
          storage.read(_key),
          storage.read(_other),
        ]);
        expect(values, <String?>[null, null]);
        // One probe (write, failed read, delete of the entry) for both.
        expect(store.calls, <String>['write', 'read', 'delete']);
        expect(store.values, isEmpty);
      },
    );

    test('a marker that cannot be written does not fail the sign-in, and the '
        'old entry is deleted all the same', () async {
      await seedFile(_key, _tokenSession);
      // A directory where the marker file should be: its write fails.
      File('$sessionFile.secure/in-the-way').createSync(recursive: true);
      lockKeyring();
      final SecureDefaultStorage storage = restart();

      await storage.write(_key, _secureSession);
      expect(await storage.read(_key), _secureSession);
      expect(File(sessionFile).existsSync(), isFalse);
      expect(printed, hasLength(2));
      expect(printed.last, contains('could not be recorded in the marker'));
      expect(printed.last, isNot(contains(_key)));
    });

    test('an old file that cannot be deleted from: the sign-in succeeds and '
        'the line names no session key', () async {
      lockKeyring();
      final SecureDefaultStorage storage = SecureDefaultStorage(
        secure: SecureAuthStorage(),
        direct: SecureAuthStorage(),
        legacyFile: _ThrowingStorage(),
        marker: SecureStoreMarker(FileAuthStorage('$sessionFile.secure')),
      );
      await storage.write(_key, _tokenSession);
      expect(await storage.read(_key), _tokenSession);
      expect(await markOf(_key), 'sign-out');
      expect(printed, hasLength(2));
      expect(printed.last, contains('could not be deleted from the old'));
      expect(printed.last, contains('_ThrowingStorageException'));
      expect(printed.last, isNot(contains(_key)));
      expect(printed.last, isNot(contains(_token)));
    });
  });

  group('the marker of the secure store', () {
    String markerFile() => '$sessionFile.secure';

    setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.linux);

    test(
      'regression: a sign-in and a sign-out in a run where the keyring is '
      'locked; at the next start the old session does not come back',
      () async {
        // Run 1 moves the session from the file into the store.
        await seedFile(_key, _session);
        expect(await restart().read(_key), _session);
        expect(File(sessionFile).existsSync(), isFalse);
        expect(await markOf(_key), 'secure');

        // Run 2: the keyring is locked. Signed out, a new sign-in and a
        // sign-out stay in memory; nothing goes to the file.
        lockKeyring();
        final SecureDefaultStorage locked = restart();
        expect(await locked.read(_key), isNull);
        expect(locked.usesMemory, isTrue);
        await locked.write(_key, _secureSession);
        expect(await locked.read(_key), _secureSession);
        expect(File(sessionFile).existsSync(), isFalse);
        await locked.write(_key, null);
        expect(await markOf(_key), 'sign-out');
        expect(store.valueOf(_key), _session);
        expect(
          printed.single,
          contains('kept in memory until the program ends'),
        );
        expect(printed.single, contains('KeyringLocked'));

        // Run 3: the store works; the sign-out is completed before any read.
        store.failures.clear();
        final SecureDefaultStorage unlocked = restart();
        expect(await unlocked.read(_key), isNull);
        expect(store.calls, <String>[..._probeCalls, 'delete']);
        expect(store.valueOf(_key), isNull);
        expect(await markOf(_key), 'secure');
        expect(File(sessionFile).existsSync(), isFalse);
      },
    );

    test('a sign-in to another account in the locked run is not persisted, '
        'and the old account does not come back after it', () async {
      await restart().write(_key, _session);
      expect(await markOf(_key), 'secure');

      lockKeyring();
      final SecureDefaultStorage locked = restart();
      expect(await locked.read(_key), isNull);
      await locked.write(_key, _secureSession);

      store.failures.clear();
      expect(await restart().read(_key), isNull);
      expect(store.values, isEmpty);
    });

    test(
      'marked and the probe fails with an error that is not "unavailable": '
      'a sign-out through FallbackStorage is completed at the next start',
      () async {
        await restart().write(_key, _session);

        store.readFailures[SecureDefaultStorage.probeKey] = PlatformException(
          code: 'Libsecret error',
          message: 'secret_password_lookupv_sync: timeout',
        );
        final FallbackStorage app = FallbackStorage(restart());
        await expectLater(
          app.read(_key),
          throwsA(isA<SecureAuthStorageException>()),
        );
        await app.write(_key, null);
        // The delete went to the store (no memory in between), so a read
        // asks the store again: it fails like the probe, never with the
        // session.
        await expectLater(
          app.read(_key),
          throwsA(isA<SecureAuthStorageException>()),
        );
        expect(await markOf(_key), 'sign-out');

        store.readFailures.clear();
        expect(await restart().read(_key), isNull);
        expect(store.values, isEmpty);
      },
    );

    test('a sign-out the store refuses after a good probe (through '
        'FallbackStorage) is completed at the next start', () async {
      await restart().write(_key, _session);

      final FallbackStorage app = FallbackStorage(restart());
      expect(await app.read(_key), _session);
      store.failures['delete'] = PlatformException(
        code: 'Libsecret error',
        message: 'secret_password_clear_sync: timeout',
      );
      // The mark was written: the sign-out is reported as done.
      await app.write(_key, null);
      // In the same run a read deletes before it answers: while the store
      // refuses, it throws, and never returns the session.
      await expectLater(
        app.read(_key),
        throwsA(isA<SecureAuthStorageException>()),
      );
      expect(store.valueOf(_key), _session);
      expect(await markOf(_key), 'sign-out');

      store.failures.clear();
      expect(await restart().read(_key), isNull);
      expect(store.valueOf(_key), isNull);
    });

    test('the same run, once the store deletes again: a read completes the '
        'sign-out', () async {
      await restart().write(_key, _session);
      final FallbackStorage app = FallbackStorage(restart());
      expect(await app.read(_key), _session);
      store.failures['delete'] = PlatformException(
        code: 'Libsecret error',
        message: 'secret_password_clear_sync: timeout',
      );
      await app.write(_key, null);
      store.failures.clear();
      expect(await app.read(_key), isNull);
      expect(store.valueOf(_key), isNull);
      expect(await markOf(_key), 'secure');
    });

    group('a sign-out the store refuses and the mark', () {
      Matcher throwsDelete() => throwsA(
        isA<SecureAuthStorageException>().having(
          (SecureAuthStorageException e) => e.operation,
          'operation',
          'delete',
        ),
      );

      PlatformException refused() => PlatformException(
        code: 'Libsecret error',
        message: 'secret_password_clear_sync: timeout',
      );

      /// Makes the directory of the marker read-only: the mark can be read
      /// and no longer written.
      void markerReadOnly() {
        final String folder = File(markerFile()).parent.path;
        void chmod(String mode) => expect(
          Process.runSync('chmod', <String>[mode, folder]).exitCode,
          0,
        );
        chmod('500');
        addTearDown(() => chmod('700'));
      }

      // No chmod on Windows; root writes to a read-only directory.
      final bool noReadOnly =
          Platform.isWindows || Platform.environment['USER'] == 'root';

      test('the delete and the mark both fail: the sign-out throws', () async {
        await restart().write(_key, _session);
        final FallbackStorage app = FallbackStorage(restart());
        expect(await app.read(_key), _session);
        markerReadOnly();
        store.failures['delete'] = refused();

        await expectLater(app.write(_key, null), throwsDelete());
        expect(store.valueOf(_key), _session);
        expect(await markOf(_key), 'secure');
        expect(
          printed.single,
          contains('could not be recorded in the marker'),
        );
        expect(printed.single, isNot(contains(_key)));
      }, skip: noReadOnly);

      test('the probe fails with an error that is not "unavailable" and the '
          'mark fails: the sign-out throws', () async {
        await restart().write(_key, _session);
        markerReadOnly();
        store.readFailures[SecureDefaultStorage.probeKey] = PlatformException(
          code: 'Libsecret error',
          message: 'secret_password_lookupv_sync: timeout',
        );
        final FallbackStorage app = FallbackStorage(restart());
        await expectLater(
          app.write(_key, null),
          throwsA(isA<SecureAuthStorageException>()),
        );
        expect(store.valueOf(_key), _session);
        expect(await markOf(_key), 'secure');
      }, skip: noReadOnly);

      test('no marker (Android and iOS have no session file): the sign-out '
          'throws, and a second one deletes', () async {
        final SecureDefaultStorage storage = secureDefaultStorage(null);
        final FallbackStorage app = FallbackStorage(storage);
        await app.write(_key, _session);
        expect(await app.read(_key), _session);
        store.failures['delete'] = refused();

        await expectLater(app.write(_key, null), throwsDelete());
        expect(store.valueOf(_key), _session);
        expect(printed, isEmpty);

        store.failures.clear();
        await app.write(_key, null);
        expect(store.valueOf(_key), isNull);
      });

      test('a session the store refuses is thrown whatever the mark says, '
          'and FallbackStorage keeps it in memory', () async {
        final SecureDefaultStorage storage = restart();
        expect(await storage.read(_key), isNull);
        store.failures['write'] = PlatformException(
          code: 'Libsecret error',
          message: 'secret_password_store_sync: timeout',
        );
        await expectLater(
          storage.write(_key, _session),
          throwsA(isA<SecureAuthStorageException>()),
        );
        expect(await markOf(_key), 'sign-out');

        final FallbackStorage app = FallbackStorage(restart());
        await app.write(_key, _secureSession);
        expect(await app.read(_key), _secureSession);
        expect(store.valueOf(_key), isNull);
      });
    });

    test('a crash between the move and the delete from the file: the next '
        'start reads the store and deletes the file', () async {
      await SecureAuthStorage().write(_key, _secureSession);
      await seedFile(_key, _session);
      await FileAuthStorage(markerFile()).write(_key, 'secure');

      expect(await restart().read(_key), _secureSession);
      expect(File(sessionFile).existsSync(), isFalse);
    });

    test('a marked session is never restored from the file', () async {
      await seedFile(_key, _session);
      await FileAuthStorage(markerFile()).write(_key, 'secure');

      expect(await restart().read(_key), isNull);
      expect(store.values, isEmpty);
      expect(File(sessionFile).existsSync(), isFalse);
    });

    test('a marked session with a locked keyring: the file is not read even '
        'when it holds a session', () async {
      await seedFile(_key, _session);
      await FileAuthStorage(markerFile()).write(_key, 'secure');
      lockKeyring();
      expect(await restart().read(_key), isNull);
      expect(await fileValue(_key), _session);
    });

    test('no mark and a locked keyring: memory, and the write is marked; '
        'the next run with the store starts signed out', () async {
      lockKeyring();
      final SecureDefaultStorage first = restart();
      expect(await first.read(_key), isNull);
      await first.write(_key, _session);
      expect(File(sessionFile).existsSync(), isFalse);
      expect(await markOf(_key), 'sign-out');
      expect(printed.single, contains('kept in memory until the program ends'));

      store.failures.clear();
      expect(await restart().read(_key), isNull);
      expect(store.values, isEmpty);
      expect(await markOf(_key), 'secure');
    });

    test('no mark and the probe fails with an error that is not '
        '"unavailable": a sign-out through FallbackStorage is not undone by '
        'the old file at the next start', () async {
      await seedFile(_key, _session);
      store.readFailures[SecureDefaultStorage.probeKey] = PlatformException(
        code: 'Libsecret error',
        message: 'secret_password_lookupv_sync: timeout',
      );
      final FallbackStorage app = FallbackStorage(restart());
      await app.write(_key, null);
      expect(await markOf(_key), 'sign-out');
      expect(File(sessionFile).existsSync(), isFalse);

      store.readFailures.clear();
      expect(await restart().read(_key), isNull);
      expect(store.values, isEmpty);
    });

    test('marks are per session: an unmarked app still moves from the file '
        'when another one is marked', () async {
      await restart().write(_key, _session);
      await seedFile(_other, _secureSession);
      expect(await restart().read(_other), _secureSession);
      expect(await markOf(_other), 'secure');
      expect(File(sessionFile).existsSync(), isFalse);
    });

    test('the marker never holds a session', () async {
      await seedFile(_key, _session);
      await restart().read(_key);
      lockKeyring();
      final SecureDefaultStorage locked = restart();
      await locked.write(_key, _secureSession);
      final String text = File(markerFile()).readAsStringSync();
      expect(text, isNot(contains('refreshToken')));
      expect(text, '{"$_key":"sign-out"}');
    });

    test('Windows without an interactive logon: a marked session is kept in '
        'memory, not in the file', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final WindowsLikePlatform windows = WindowsLikePlatform();
      FlutterSecureStoragePlatform.instance = windows;
      await restart().write(_key, _session);
      expect(windows.dat.values.single, _session);

      windows
        ..protectFailure = const WindowsException(
          0x80070005,
          'Failure on CryptProtectData()',
        )
        ..unprotectFailure = const WindowsException(
          0x80070005,
          'Failure on CryptUnprotectData()',
        );
      final SecureDefaultStorage denied = restart();
      expect(await denied.read(_key), isNull);
      expect(denied.usesMemory, isTrue);
      await denied.write(_key, _secureSession);
      expect(File(sessionFile).existsSync(), isFalse);
      expect(printed.single, contains('(windows, write, WindowsException)'));
      expect(await markOf(_key), 'sign-out');
    });
  });

  group('errors that are not "unavailable" are thrown', () {
    final Map<String, (TargetPlatform, PlatformException)> errors =
        <String, (TargetPlatform, PlatformException)>{
          'Linux, a value that cannot be parsed': (
            TargetPlatform.linux,
            PlatformException(code: 'StorageError', message: 'parse error'),
          ),
          'iOS, a locked device': (
            TargetPlatform.iOS,
            PlatformException(
              code: 'Unexpected security result code',
              details: -25308,
            ),
          ),
          'Android, a key that cannot be unwrapped': (
            TargetPlatform.android,
            PlatformException(
              code: 'Exception encountered',
              message: 'Failed to unwrap key',
            ),
          ),
        };
    for (final MapEntry<String, (TargetPlatform, PlatformException)> entry
        in errors.entries) {
      test('${entry.key}: the read of a session throws, the file is not '
          'used', () async {
        debugDefaultTargetPlatformOverride = entry.value.$1;
        store.readFailures[_key] = entry.value.$2;
        await seedFile(_other, _session);
        final SecureDefaultStorage storage = secureDefaultStorage(sessionFile);
        await expectLater(
          storage.read(_key),
          throwsA(isA<SecureAuthStorageException>()),
        );
        expect(storage.usesMemory, isFalse);
        expect(printed, isEmpty);

        // The store stays the place of the sessions: no session in the file
        // replaces the stored one, and the next sign-in goes to the store,
        // even when the store then fails as if it were unavailable.
        store.readFailures.clear();
        store.failures['write'] = MissingPluginException('write');
        await expectLater(
          storage.write(_key, _secureSession),
          throwsA(isA<SecureAuthStorageException>()),
        );
        store.failures.clear();
        await storage.write(_key, _secureSession);
        expect(store.valueOf(_key), _secureSession);
        expect(await fileValue(_key), isNull);
      });
    }

    test('a store that becomes unavailable after it answered: the error is '
        'thrown, and FallbackStorage keeps the session in memory', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      final SecureDefaultStorage storage = secureDefaultStorage(sessionFile);
      expect(await storage.read(_key), isNull);

      store.failures['write'] = _keyringLocked();
      await expectLater(
        storage.write(_key, _session),
        throwsA(isA<SecureAuthStorageException>()),
      );
      expect(storage.usesMemory, isFalse);

      final FallbackStorage app = FallbackStorage(storage);
      await app.write(_key, _session);
      expect(await app.read(_key), _session);
      expect(File(sessionFile).existsSync(), isFalse);
      expect(printed.single, contains('kept in memory until the program ends'));
    });

    test('FallbackStorage prints neither the text of the storage\'s error '
        'nor the session key', () async {
      final FallbackStorage app = FallbackStorage(_ThrowingStorage());
      await app.write(_key, _tokenSession);
      expect(await app.read(_key), _tokenSession);
      expect(printed.single, contains('_ThrowingStorageException'));
      expect(printed.single, contains('kept in memory until the program'));
      expect(printed.single, isNot(contains(_key)));
      expect(printed.single, isNot(contains(_token)));
    });

    test('a failed move out of the old file is printed without the session '
        'key', () async {
      // An old file that cannot be read: not UTF-8.
      File(sessionFile)
        ..createSync(recursive: true)
        ..writeAsBytesSync(<int>[0xff, 0xfe, 0xfd]);
      final SecureDefaultStorage storage = secureDefaultStorage(sessionFile);
      expect(await storage.read(_key), isNull);
      expect(printed.single, contains('could not be read from the old'));
      expect(printed.single, isNot(contains(_key)));
      expect(printed.single, isNot(contains('api-key')));
    });
  });

  group('through FirebaseAuth', () {
    const String refreshToken = 'refresh:uid-of-ada@example.com';

    PlatformException refusedDelete() => PlatformException(
      code: 'Libsecret error',
      message: 'secret_password_clear_sync: timeout',
    );

    /// The next run of [app]: a new client, a new FallbackStorage and a new
    /// default storage ([storage]) over the same store and files.
    Future<FirebaseAuth> nextRun(FirebaseApp app, AuthStorage storage) async {
      final String name = app.name;
      await app.delete();
      resetMemoryAnnouncement();
      final FirebaseAuth auth = FirebaseAuth.instanceFor(
        app: await newApp(name, storage),
      );
      await auth.authStateChanges().first;
      return auth;
    }

    test('a sign-out the store refuses, with the marker (Linux, macOS, '
        'Windows): signOut does not throw, and the next start is signed '
        'out', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      final FirebaseApp app = await newApp(
        'signout-marker',
        secureDefaultStorage(sessionFile),
      );
      final String key = DartFirebaseAuth.storageKeyOf(app);
      final FirebaseAuth auth = FirebaseAuth.instanceFor(app: app);
      expect(await auth.authStateChanges().first, isNull);
      await auth.signInWithEmailAndPassword(
        email: 'ada@example.com',
        password: 'pw',
      );
      expect(store.valueOf(key), contains(refreshToken));

      store.failures['delete'] = refusedDelete();
      await auth.signOut();
      expect(auth.currentUser, isNull);
      expect(store.valueOf(key), contains(refreshToken));
      expect(await markOf(key), 'sign-out');
      // In the same run nothing is loaded again: the read deletes first, and
      // fails while the store refuses.
      await expectLater(
        FirebaseAuthDart.userAuthFor(app).restore(),
        throwsA(isA<SecureAuthStorageException>()),
      );
      expect(auth.currentUser, isNull);

      store.failures.clear();
      final FirebaseAuth next = await nextRun(
        app,
        secureDefaultStorage(sessionFile),
      );
      expect(next.currentUser, isNull);
      expect(store.valueOf(key), isNull);
      expect(await markOf(key), 'secure');
    });

    test('a sign-out the store refuses, without a marker (Android, iOS): '
        'signOut throws the SecureAuthStorageException of the delete with '
        'the user signed out, and a second signOut deletes', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final FirebaseApp app = await newApp(
        'signout-no-marker',
        secureDefaultStorage(null),
      );
      final String key = DartFirebaseAuth.storageKeyOf(app);
      final FirebaseAuth auth = FirebaseAuth.instanceFor(app: app);
      expect(await auth.authStateChanges().first, isNull);
      await auth.signInWithEmailAndPassword(
        email: 'ada@example.com',
        password: 'pw',
      );
      final List<String?> states = <String?>[];
      final StreamSubscription<User?> s = auth
          .authStateChanges()
          .skip(1)
          .listen((User? user) => states.add(user?.uid));

      store.failures['delete'] = refusedDelete();
      await expectLater(
        auth.signOut(),
        throwsA(
          isA<SecureAuthStorageException>().having(
            (SecureAuthStorageException e) => e.operation,
            'operation',
            'delete',
          ),
        ),
      );
      await pumpEventQueue();
      expect(auth.currentUser, isNull);
      expect(states, <String?>[null]);
      expect(store.valueOf(key), contains(refreshToken));
      expect(printed, isEmpty);

      store.failures.clear();
      await auth.signOut();
      expect(store.valueOf(key), isNull);
      final FirebaseAuth next = await nextRun(app, secureDefaultStorage(null));
      expect(next.currentUser, isNull);
      await s.cancel();
    });

    test('KNOWN GAP, without a marker: the app ends before a retry succeeds, '
        'and the next start restores the session', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final FirebaseApp app = await newApp(
        'signout-no-marker-gap',
        secureDefaultStorage(null),
      );
      final FirebaseAuth auth = FirebaseAuth.instanceFor(app: app);
      expect(await auth.authStateChanges().first, isNull);
      await auth.signInWithEmailAndPassword(
        email: 'ada@example.com',
        password: 'pw',
      );
      store.failures['delete'] = refusedDelete();
      await expectLater(
        auth.signOut(),
        throwsA(isA<SecureAuthStorageException>()),
      );
      store.failures.clear();
      final FirebaseAuth next = await nextRun(app, secureDefaultStorage(null));
      expect(next.currentUser?.uid, 'uid-of-ada@example.com');
    });

    test('TB9: a sign-in with the store unavailable succeeds, and neither a '
        'file nor a printed line holds a token', () async {
      lockKeyring();
      final FirebaseApp app = await newApp(
        'tb9',
        secureDefaultStorage(sessionFile),
      );
      final FirebaseAuth auth = FirebaseAuth.instanceFor(app: app);
      expect(await auth.authStateChanges().first, isNull);

      await auth.signInWithEmailAndPassword(
        email: 'ada@example.com',
        password: 'pw',
      );
      expect(auth.currentUser?.uid, 'uid-of-ada@example.com');
      final String idToken = (await auth.currentUser!.getIdToken())!;

      expect(File(sessionFile).existsSync(), isFalse);
      expect(_filesContaining(dir, refreshToken), isEmpty);
      expect(_filesContaining(dir, idToken), isEmpty);
      expect(_filesContaining(dir, 'refreshToken'), isEmpty);
      // The marker is the file there is: the scan had something to read.
      expect(_filesContaining(dir, 'sign-out'), hasLength(1));
      expect(store.values, isEmpty);

      expect(
        printed.where((String line) => line.contains('is unavailable')),
        hasLength(1),
      );
      for (final String secret in <String>[
        refreshToken,
        idToken,
        DartFirebaseAuth.storageKeyOf(app),
        _apiKey,
      ]) {
        expect(printed.join(' '), isNot(contains(secret)));
      }

      // A new process on the same directory restores nothing.
      expect(await restart().read(DartFirebaseAuth.storageKeyOf(app)), isNull);
    });

    test('TB6: an explicit FileAuthStorage with the store unavailable keeps '
        'the session in that file, and the store is not probed', () async {
      lockKeyring();
      final RecordingStorage file = RecordingStorage(
        FileAuthStorage(sessionFile),
      );
      final FirebaseApp app = await newApp('tb6', file);
      final FirebaseAuth auth = FirebaseAuth.instanceFor(app: app);
      expect(await auth.authStateChanges().first, isNull);
      expect(file.calls, <String>[
        'read ${DartFirebaseAuth.storageKeyOf(app)}',
      ]);

      await auth.signInWithEmailAndPassword(
        email: 'ada@example.com',
        password: 'pw',
      );
      // The control of the scan of TB1 and TB9: it finds a token on disk.
      expect(
        _filesContaining(dir, refreshToken).single,
        endsWith('sessions.json'),
      );
      expect(store.calls, isEmpty);
      expect(printed, isEmpty);
    });
  });
}

/// What [_ThrowingStorage] throws; its text must never be printed.
class _ThrowingStorageException implements Exception {
  @override
  String toString() => 'text of the storage with $_key and $_token';
}

/// A storage of an app (or an old file) whose calls fail.
class _ThrowingStorage implements AuthStorage {
  @override
  Future<String?> read(String key) async => throw _ThrowingStorageException();

  @override
  Future<void> write(String key, String? value) async =>
      throw _ThrowingStorageException();
}
