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
import 'dart:convert';
import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_auth_dart_platform/firebase_auth_dart_platform.dart';
import 'package:firebase_auth_dart_platform/src/secure_default_storage.dart';
import 'package:firebase_auth_dart_platform/src/storage.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    show AuthStorage, FileAuthStorage;
import 'package:firebase_auth_secure_storage_flutter/firebase_auth_secure_storage_flutter.dart'
    show
        AndroidOptions,
        FlutterSecureStorage,
        IOSOptions,
        KeychainAccessibility,
        SecureAuthStorage,
        SecureAuthStorageException;
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_backend.dart';
import 'fake_secure_store.dart';

const MethodChannel _channel = secureStoreChannel;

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
  late String mobileMarker;
  late List<String> printed;
  late DebugPrintCallback savedDebugPrint;

  setUp(() {
    store = FakeSecureStore();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, store.handle);
    dir = Directory.systemTemp.createTempSync('secure_default_storage');
    sessionFile = '${dir.path}/app/firebase_auth_dart_platform/sessions.json';
    mobileMarker =
        '${dir.path}/support/firebase_auth_dart_platform/sessions.json.secure';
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

  /// What the marker file of the desktop wiring says for [key].
  Future<String?> markOf(String key) async =>
      marksIn('$sessionFile.secure')?[key] as String?;

  /// Makes [folder] read-only until the test ends: a file in it can be read
  /// and no longer replaced.
  void readOnly(String folder) {
    Directory(folder).createSync(recursive: true);
    chmod('500', folder);
    addTearDown(() => chmod('700', folder));
  }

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

  /// A new process on Android or iOS: what `defaultStorage` builds there,
  /// with the marker in the application support directory and no session
  /// file.
  SecureDefaultStorage mobile() {
    resetMemoryAnnouncement();
    store.calls.clear();
    return secureDefaultStorage(null, markerFile: () => mobileMarker);
  }

  /// A store error that is not "unavailable": a probe that meets it throws.
  PlatformException refusal() => PlatformException(code: 'refused');

  /// Every call of the store throws, the probe's too, with an error that
  /// says nothing about the next run (an iPhone that is locked for now).
  void probeThrows() {
    store.failures['read'] = refusal();
    store.failures['write'] = refusal();
    store.failures['delete'] = refusal();
  }

  /// The store is unavailable for the run (no plugin).
  void noPlugin() {
    store.failures['read'] = MissingPluginException('read');
    store.failures['write'] = MissingPluginException('write');
    store.failures['delete'] = MissingPluginException('delete');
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

  test('25, the options of the store the marker relies on: not '
      'synchronizable, the default accessibility, the default Android '
      'options', () {
    final FlutterSecureStorage storage =
        SecureAuthStorage.defaultSecureStorage();
    // The Keychain item does not travel to another device through iCloud.
    expect(storage.iOptions.synchronizable, isFalse);
    expect(storage.iOptions.toMap()['synchronizable'], 'false');
    expect(
      storage.iOptions.accessibility,
      IOSOptions.defaultOptions.accessibility,
    );
    expect(storage.iOptions.accessibility, KeychainAccessibility.unlocked);
    expect(storage.mOptions.synchronizable, isFalse);
    // Among them resetOnError, which empties a store whose key did not
    // survive a restore.
    expect(storage.aOptions, same(AndroidOptions.defaultOptions));
    expect(storage.aOptions.toMap(), AndroidOptions.defaultOptions.toMap());
  });

  group('migration from the session file', () {
    test('TB4: a session in the old file moves to the secure store, and the '
        'file loses it', () async {
      await seedFile(_key, _session);
      final SecureDefaultStorage storage = secureDefaultStorage(sessionFile);
      expect(await storage.read(_key), _session);
      expect(store.valueOf(_key), _session);
      // Read back and compared before the file lost it.
      // The read between them asks whether the key was signed out while the
      // file could not delete it.
      expect(store.calls, <String>[
        ..._probeCalls,
        'read',
        'read',
        'write',
        'read',
      ]);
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
      // The marker in a directory of its own, read-only: it reads as "no
      // file" and cannot be written.
      final String marker = '${dir.path}/read-only/sessions.json.secure';
      readOnly(File(marker).parent.path);
      SecureDefaultStorage start() =>
          secureDefaultStorage(sessionFile, markerFile: () => marker);
      final SecureDefaultStorage storage = start();

      expect(await storage.read(_key), _tokenSession);
      expect(store.valueOf(_key), _tokenSession);
      expect(_filesContaining(dir, _token), isEmpty);
      expect(printed.single, contains('marker of the secure store could not'));
      expect(printed.single, isNot(contains(_key)));

      await storage.write(_key, null);
      expect(store.valueOf(_key), isNull);
      expect(printed.join(), isNot(contains(_key)));

      expect(await start().read(_key), isNull);
      expect(store.valueOf(_key), isNull);
      expect(_filesContaining(dir, _token), isEmpty);
      expect(File(marker).existsSync(), isFalse);
    }, skip: noReadOnly);

    test('a session file and a marker that cannot be written: a sign-out is '
        'not undone at the next start', () async {
      await seedFile(_key, _tokenSession);
      // Neither the session file nor the marker next to it can be replaced
      // or deleted.
      readOnly(File(sessionFile).parent.path);
      SecureDefaultStorage start() => secureDefaultStorage(sessionFile);
      final SecureDefaultStorage storage = start();

      expect(await storage.read(_key), _tokenSession);
      await storage.write(_key, null);
      expect(store.valueOf(_key), isNull);
      expect(await fileValue(_key), _tokenSession);
      expect(File('$sessionFile.secure').existsSync(), isFalse);

      expect(await start().read(_key), isNull);
      expect(store.valueOf(_key), isNull);
      expect(printed.join(), isNot(contains(_key)));
    }, skip: noReadOnly);

    test('a marker that cannot be read: nothing moves out of the old file, '
        'and the read throws', () async {
      await seedFile(_key, _tokenSession);
      // A directory where the marker file should be.
      File('$sessionFile.secure/in-the-way').createSync(recursive: true);
      await expectLater(
        secureDefaultStorage(sessionFile).read(_key),
        throwsA(isA<FileSystemException>()),
      );
      expect(store.values, isEmpty);
      expect(await fileValue(_key), _tokenSession);
    });

    test('a marker that cannot be written and a session in both: a sign-out '
        'deletes the file\'s copy too', () async {
      await seedFile(_key, _tokenSession);
      seedSecure(_key, _secureSession);
      File('$sessionFile.secure/in-the-way').createSync(recursive: true);
      // The storage `SecureAuthStorage` deletes from at a sign-out.
      // R5: a mark that cannot be read counts as `sign-out`.
      final SecureStoreMarker marker = SecureStoreMarker.at(
        '$sessionFile.secure',
      );
      final List<String> replaced = <String>[];
      marker.onReplace = replaced.add;
      final MarkingFileStorage old = MarkingFileStorage(
        FileAuthStorage(sessionFile),
        marker,
      );
      await old.write(_key, null);
      expect(await fileValue(_key), isNull);
      expect(_filesContaining(dir, _token), isEmpty);
      expect(printed.single, contains('marker of the secure store could not'));
      expect(replaced, isEmpty, reason: 'no `secure` was written');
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
      // R6: a sign-in in a run without the store leaves the old file.
      expect(await fileValue(_key), _session);
      expect(File('$sessionFile.secure').existsSync(), isFalse);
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
      expect(await fileValue(_key), _session);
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
      // legacy); the session: read (legacy read, delete), the entry of a
      // sign-out (legacy read, delete), move (write, delete), read back
      // (delete).
      expect(store.calls, <String>[
        'delete',
        'delete',
        'delete',
        'read',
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

        // R6: the sign-in wrote no file at all.
        expect(dir.listSync(recursive: true), isEmpty);
        expect(store.values, isEmpty);

        // The sign-out is what marks: the directory then holds the marker
        // and nothing with the token.
        await storage.write(_key, null);
        expect(await storage.read(_key), isNull);
        await storage.write(_key, _tokenSession);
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

    test('TB2, TB3: an old sessions.json is not read; a sign-in leaves it '
        'and marks nothing (R6); the next run with the store restores the '
        'session of before', () async {
      await seedFile(_key, _tokenSession);
      lockKeyring();
      // As secureDefaultStorage builds it, with the calls of the file counted.
      final RecordingStorage file = RecordingStorage(
        FileAuthStorage(sessionFile),
      );
      final SecureStoreMarker marker = SecureStoreMarker.at(
        '$sessionFile.secure',
      );
      final SecureDefaultStorage storage = SecureDefaultStorage(
        secure: SecureAuthStorage(
          migrateFrom: MarkingFileStorage(file, marker),
        ),
        direct: SecureAuthStorage(),
        legacyFile: file,
        marker: marker,
      );

      // TB2.
      expect(await storage.read(_key), isNull);
      expect(await storage.read(_key), isNull);
      await storage.write(_key, _secureSession);
      expect(await storage.read(_key), _secureSession);
      expect(file.calls, isEmpty);
      expect(await fileValue(_key), _tokenSession);
      expect(await markOf(_key), isNull);
      expect(File('$sessionFile.secure').existsSync(), isFalse);

      // TB3: the user of before was never signed out (X12).
      store.failures.clear();
      final SecureDefaultStorage unlocked = restart();
      expect(await unlocked.read(_key), _tokenSession);
      expect(unlocked.usesMemory, isFalse);
      expect(store.valueOf(_key), _tokenSession);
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

    test('a marker that cannot be read fails neither the sign-in nor the '
        'sign-out of a run without the store, and the sign-out deletes the '
        'old entry all the same', () async {
      await seedFile(_key, _tokenSession);
      // A directory where the marker file should be.
      File('$sessionFile.secure/in-the-way').createSync(recursive: true);
      lockKeyring();
      final SecureDefaultStorage storage = restart();

      await storage.write(_key, _secureSession);
      expect(await storage.read(_key), _secureSession);
      expect(await fileValue(_key), _tokenSession);
      expect(printed, hasLength(1));

      // R1, the store unavailable, the mark failing: printed, not thrown.
      await storage.write(_key, null);
      expect(await storage.read(_key), isNull);
      expect(File(sessionFile).existsSync(), isFalse);
      expect(printed, hasLength(2));
      expect(printed.last, contains('could not be recorded in the marker'));
      expect(printed.last, isNot(contains(_key)));
    });

    test('an old file that cannot be deleted from: the sign-out succeeds and '
        'the line names no session key', () async {
      lockKeyring();
      final SecureDefaultStorage storage = SecureDefaultStorage(
        secure: SecureAuthStorage(),
        direct: SecureAuthStorage(),
        legacyFile: _ThrowingStorage(),
        marker: SecureStoreMarker.at('$sessionFile.secure'),
      );
      await storage.write(_key, _tokenSession);
      expect(await storage.read(_key), _tokenSession);
      expect(await markOf(_key), isNull);
      expect(printed, hasLength(1));

      await storage.write(_key, null);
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
        // R2: the mark stays until the next session is written.
        expect(await markOf(_key), 'sign-out');
        expect(File(sessionFile).existsSync(), isFalse);
      },
    );

    test('X12 (decided): a sign-in to another account in a locked run, with '
        'no sign-out, is not persisted and marks nothing: the next start '
        'restores the account of before', () async {
      await restart().write(_key, _session);
      expect(await markOf(_key), 'secure');

      lockKeyring();
      final SecureDefaultStorage locked = restart();
      expect(await locked.read(_key), isNull);
      await locked.write(_key, _secureSession);
      expect(await markOf(_key), 'secure');

      store.failures.clear();
      expect(await restart().read(_key), _session);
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
      expect(await markOf(_key), 'sign-out');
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
      void markerReadOnly() => readOnly(File(markerFile()).parent.path);

      test('the delete and the mark both fail: the sign-out throws', () async {
        await restart().write(_key, _session);
        final FallbackStorage app = FallbackStorage(restart());
        expect(await app.read(_key), _session);
        markerReadOnly();
        store.failures['delete'] = refused();

        await expectLater(app.write(_key, null), throwsDelete());
        expect(store.valueOf(_key), _session);
        expect(await markOf(_key), 'secure');
        expect(printed.single, contains('could not be recorded in the marker'));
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

      test('no marker at all (no place for its file): the sign-out throws, '
          'and a second one deletes', () async {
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

      test('R4: a session the store refuses after a good probe is thrown and '
          'marks nothing; FallbackStorage keeps it in memory and, not knowing '
          'whose session the store holds, deletes it through R1', () async {
        final SecureDefaultStorage storage = restart();
        expect(await storage.read(_key), isNull);
        store.writeFailures[_key] = PlatformException(
          code: 'Libsecret error',
          message: 'secret_password_store_sync: timeout',
        );
        await expectLater(
          storage.write(_key, _session),
          throwsA(isA<SecureAuthStorageException>()),
        );
        // The mark of a session, written before the store was asked: not
        // `sign-out`.
        expect(await markOf(_key), 'secure');

        final FallbackStorage app = FallbackStorage(restart());
        await app.write(_key, _secureSession);
        expect(await app.read(_key), _secureSession);
        expect(store.valueOf(_key), isNull);
        expect(await markOf(_key), 'sign-out');
      });
    });

    test('a crash between the move and the delete from the file: the next '
        'start reads the store and deletes the file', () async {
      await SecureAuthStorage().write(_key, _secureSession);
      await seedFile(_key, _session);
      await SecureStoreMarker.at(markerFile()).mark(_key, SessionMark.secure);

      expect(await restart().read(_key), _secureSession);
      expect(File(sessionFile).existsSync(), isFalse);
    });

    test('a marked session is never restored from the file', () async {
      await seedFile(_key, _session);
      await SecureStoreMarker.at(markerFile()).mark(_key, SessionMark.secure);

      expect(await restart().read(_key), isNull);
      expect(store.values, isEmpty);
      expect(File(sessionFile).existsSync(), isFalse);
    });

    test('a marked session with a locked keyring: the file is not read even '
        'when it holds a session', () async {
      await seedFile(_key, _session);
      await SecureStoreMarker.at(markerFile()).mark(_key, SessionMark.secure);
      lockKeyring();
      expect(await restart().read(_key), isNull);
      expect(await fileValue(_key), _session);
    });

    test('no mark and a locked keyring: memory, and the write is not '
        'marked (R6); the next run with the store starts signed out, as it '
        'was', () async {
      lockKeyring();
      final SecureDefaultStorage first = restart();
      expect(await first.read(_key), isNull);
      await first.write(_key, _session);
      expect(dir.listSync(recursive: true), isEmpty);
      expect(printed.single, contains('kept in memory until the program ends'));

      store.failures.clear();
      expect(await restart().read(_key), isNull);
      expect(store.values, isEmpty);
      expect(await markOf(_key), isNull);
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
      await locked.write(_key, null);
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
      expect(await markOf(_key), 'secure');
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
      expect(await markOf(key), 'sign-out');
    });

    for (final TargetPlatform platform in <TargetPlatform>[
      TargetPlatform.android,
      TargetPlatform.iOS,
    ]) {
      test('G1, ${platform.name} (the marker in the application support '
          'directory): signOut returns normally when the store refuses the '
          'delete, and the next start is signed out', () async {
        debugDefaultTargetPlatformOverride = platform;
        final FirebaseApp app = await newApp(
          'signout-mobile-${platform.name}',
          mobile(),
        );
        final String key = DartFirebaseAuth.storageKeyOf(app);
        final FirebaseAuth auth = FirebaseAuth.instanceFor(app: app);
        expect(await auth.authStateChanges().first, isNull);
        await auth.signInWithEmailAndPassword(
          email: 'ada@example.com',
          password: 'pw',
        );
        expect(marksIn(mobileMarker), <String, Object?>{key: 'secure'});
        final List<String?> states = <String?>[];
        final StreamSubscription<User?> s = auth
            .authStateChanges()
            .skip(1)
            .listen((User? user) => states.add(user?.uid));

        store.failures['delete'] = refusedDelete();
        await auth.signOut();
        await pumpEventQueue();
        expect(auth.currentUser, isNull);
        expect(states, <String?>[null]);
        expect(store.valueOf(key), contains(refreshToken));
        expect(marksIn(mobileMarker), <String, Object?>{key: 'sign-out'});
        expect(printed, isEmpty);
        // No session file, and no token in any file.
        expect(_filesContaining(dir, refreshToken), isEmpty);
        expect(File(sessionFile).existsSync(), isFalse);

        // The app ends before any retry: the gap of before the marker.
        store.failures.clear();
        final FirebaseAuth next = await nextRun(app, mobile());
        expect(next.currentUser, isNull);
        expect(store.valueOf(key), isNull);
        expect(marksIn(mobileMarker), <String, Object?>{key: 'sign-out'});
        await s.cancel();
      });
    }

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
      // R6: the sign-in wrote no file (TB6 is the control of the scan).
      expect(dir.listSync(recursive: true), isEmpty);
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

  // The cases of the design note of 2026-12-06 (the marker on Android and
  // iOS), section 9, by their numbers there. 11, 13 and 14 need the client:
  // fallback_storage_signout_test.dart. 24 is 'G1' in the group above.
  for (final bool desktop in <bool>[false, true]) {
    group('the rules of the marker, '
        '${desktop ? 'desktop wiring' : 'mobile wiring'}:', () {
      SecureDefaultStorage start() => desktop ? restart() : mobile();
      String markerPath() => desktop ? '$sessionFile.secure' : mobileMarker;
      Object? markNow(String key) => marksIn(markerPath())?[key];

      Matcher throwsStoreError() => throwsA(isA<SecureAuthStorageException>());

      /// The marker's directory becomes read-only: a mark that is not in the
      /// file already cannot be written.
      void markerReadOnly() => readOnly(File(markerPath()).parent.path);

      Iterable<String> notRecorded() => printed.where(
        (String line) => line.contains('could not be recorded in the marker'),
      );

      test('1, G1: the delete is refused, the sign-out returns normally and '
          'the file says sign-out; the next start deletes', () async {
        final SecureDefaultStorage storage = start();
        await storage.write(_key, _session);
        expect(markNow(_key), 'secure');

        store.deleteFailures[_key] = refusal();
        await storage.write(_key, null);
        expect(store.valueOf(_key), _session);
        expect(markNow(_key), 'sign-out');
        expect(printed, isEmpty);

        store.deleteFailures.clear();
        expect(await start().read(_key), isNull);
        expect(store.valueOf(_key), isNull);
      });

      test('2, G2: a run without the store, B in and out: the file is '
          'unchanged after the sign-in and says sign-out after the sign-out; '
          'the next start with the store deletes A', () async {
        await start().write(_key, _session);
        if (desktop) {
          await seedFile(_key, _tokenSession);
        }
        final String before = File(markerPath()).readAsStringSync();

        noPlugin();
        final SecureDefaultStorage run = start();
        expect(await run.read(_key), isNull);
        await run.write(_key, _secureSession);
        expect(File(markerPath()).readAsStringSync(), before);
        if (desktop) {
          expect(await fileValue(_key), _tokenSession);
        }
        await run.write(_key, null);
        expect(markNow(_key), 'sign-out');
        if (desktop) {
          expect(await fileValue(_key), isNull);
        }
        expect(store.valueOf(_key), _session);

        store.failures.clear();
        expect(await start().read(_key), isNull);
        expect(store.valueOf(_key), isNull);
      });

      test('3, R1 order: the file says sign-out before the probe and before '
          'the delete reach the store', () async {
        await start().write(_key, _session);
        final SecureDefaultStorage storage = start();
        final List<String> seen = <String>[];
        store.onCall = (String method, String sessionKey) => seen.add(
          '$method ${sessionKey == _key ? 'session' : 'probe'}: '
          '${markNow(_key)}',
        );
        await storage.write(_key, null);
        expect(seen.first, 'write probe: sign-out');
        expect(seen, contains('delete session: sign-out'));
        expect(seen, everyElement(endsWith(': sign-out')));
      });

      test('4, G3: the delete reports success and the store keeps the value; '
          'the next start deletes it', () async {
        final SecureDefaultStorage storage = start();
        await storage.write(_key, _session);
        store.loseDeletes = true;
        await storage.write(_key, null);
        expect(store.valueOf(_key), _session);

        store.loseDeletes = false;
        expect(await start().read(_key), isNull);
        expect(store.valueOf(_key), isNull);
      });

      test('5, R1 with an unreadable marker: the delete still reaches the '
          'store; it returns when the store deleted and rethrows when it '
          'refused', () async {
        // A directory where the marker file should be.
        File('${markerPath()}/in-the-way').createSync(recursive: true);
        store.seed(_key, _session);
        await start().write(_key, null);
        expect(store.valueOf(_key), isNull);
        expect(notRecorded(), hasLength(1));
        expect(printed.join(), isNot(contains(_key)));

        store.seed(_key, _session);
        store.deleteFailures[_key] = refusal();
        await expectLater(start().write(_key, null), throwsStoreError());
        expect(store.valueOf(_key), _session);
      });

      test('6, 20, R1 with the store usable and the mark failing: returns '
          'when the store deleted, rethrows when it refused', () async {
        store.seed(_key, _session);
        markerReadOnly();
        await start().write(_key, null);
        expect(store.valueOf(_key), isNull);
        expect(File(markerPath()).existsSync(), isFalse);
        expect(notRecorded(), hasLength(1));

        store.seed(_key, _session);
        store.deleteFailures[_key] = refusal();
        await expectLater(start().write(_key, null), throwsStoreError());
        expect(File(markerPath()).existsSync(), isFalse);
      }, skip: noReadOnly);

      test('6, 20, R1 with the store unavailable: the mark is written, or it '
          'fails and that is printed, not thrown', () async {
        noPlugin();
        final SecureDefaultStorage storage = start();
        await storage.write(_key, null);
        expect(markNow(_key), 'sign-out');
        expect(notRecorded(), isEmpty);

        markerReadOnly();
        await storage.write(_other, null);
        expect(markNow(_other), isNull);
        expect(notRecorded(), hasLength(1));
        expect(printed.join(), isNot(contains(_other)));
      }, skip: noReadOnly);

      test('6, 20, R1 with a probe that throws: returns normally when the '
          'mark is written, rethrows when it is not', () async {
        probeThrows();
        final SecureDefaultStorage storage = start();
        await storage.write(_key, null);
        expect(markNow(_key), 'sign-out');
        expect(printed, isEmpty);

        markerReadOnly();
        await expectLater(storage.write(_other, null), throwsStoreError());
        expect(markNow(_other), isNull);
        expect(notRecorded(), hasLength(1));
      }, skip: noReadOnly);

      test('8, R2: the mark stays sign-out after a sign-out and after the '
          'delete the next start completes; the next sign-in sets '
          'secure', () async {
        final SecureDefaultStorage storage = start();
        await storage.write(_key, _session);
        await storage.write(_key, null);
        expect(markNow(_key), 'sign-out');
        await storage.write(_key, _session);
        expect(markNow(_key), 'secure');

        store.deleteFailures[_key] = refusal();
        await storage.write(_key, null);
        expect(markNow(_key), 'sign-out');
        store.deleteFailures.clear();

        final SecureDefaultStorage next = start();
        expect(await next.read(_key), isNull);
        expect(store.valueOf(_key), isNull);
        expect(markNow(_key), 'sign-out');
        // Every read deletes again (G3).
        store.calls.clear();
        expect(await next.read(_key), isNull);
        expect(store.calls, <String>['delete']);
        expect(markNow(_key), 'sign-out');

        await next.write(_key, _secureSession);
        expect(markNow(_key), 'secure');
        expect(await start().read(_key), _secureSession);
      });

      test('9, R3: over a sign-out mark with the delete still refused, the '
          'session of B is not written and the mark stays; the next start '
          'does not restore A', () async {
        final SecureDefaultStorage storage = start();
        await storage.write(_key, _session);
        store.deleteFailures[_key] = refusal();
        await storage.write(_key, null);

        final SecureDefaultStorage run = start();
        await expectLater(run.write(_key, _secureSession), throwsStoreError());
        expect(markNow(_key), 'sign-out');
        expect(store.valueOf(_key), _session);

        store.deleteFailures.clear();
        expect(await start().read(_key), isNull);
        expect(store.valueOf(_key), isNull);
      });

      test('9, R3: over a sign-out mark the session is deleted before it is '
          'marked secure and written', () async {
        final SecureDefaultStorage storage = start();
        await storage.write(_key, _session);
        store.loseDeletes = true;
        await storage.write(_key, null);
        store.loseDeletes = false;

        final List<String> seen = <String>[];
        store.onCall = (String method, String sessionKey) {
          if (sessionKey == _key) {
            seen.add('$method: ${markNow(_key)}');
          }
        };
        await storage.write(_key, _secureSession);
        expect(seen, <String>['delete: sign-out', 'write: secure']);
        expect(store.valueOf(_key), _secureSession);
      });

      test('10, X1 (known): a store that loses both the delete and the write '
          'of R3 restores A at the next start', () async {
        final SecureDefaultStorage storage = start();
        await storage.write(_key, _session);
        store.loseDeletes = true;
        store.loseWrites = true;
        await storage.write(_key, null);
        await storage.write(_key, _secureSession);
        expect(markNow(_key), 'secure');

        store.loseDeletes = false;
        store.loseWrites = false;
        expect(await start().read(_key), _session);
      });

      final Map<String, List<int>> damaged = <String, List<int>>{
        'empty': <int>[],
        'not UTF-8': <int>[0x7b, 0xff, 0xfe, 0x7d],
        'not JSON': utf8.encode('secure'),
        'a JSON array': utf8.encode('["secure"]'),
        '{}': utf8.encode('{}'),
        'a value that is not a string': utf8.encode('{"$_key":5}'),
        'an unknown value': utf8.encode('{"$_key":"later"}'),
        'a * that is not sign-out': utf8.encode('{"*":"secure"}'),
      };

      void damage(List<int> bytes) => File(markerPath())
        ..createSync(recursive: true)
        ..writeAsBytesSync(bytes);

      for (final MapEntry<String, List<int>> form in damaged.entries) {
        test('15, a damaged marker (${form.key}): both sessions read null '
            'and are deleted, the file is {"*":"sign-out"}; a sign-in '
            'deletes first and marks its key secure; the other key still '
            'reads null', () async {
          store.seed(_key, _session);
          store.seed(_other, _session);
          damage(form.value);

          final SecureDefaultStorage storage = start();
          expect(await storage.read(_key), isNull);
          expect(await storage.read(_other), isNull);
          expect(store.values, isEmpty);
          expect(File(markerPath()).readAsStringSync(), '{"*":"sign-out"}');

          final List<String> seen = <String>[];
          store.onCall = (String method, String sessionKey) =>
              seen.add('$method ${sessionKey == _key ? 'session' : 'other'}');
          await storage.write(_key, _secureSession);
          store.onCall = null;
          expect(seen, <String>['delete session', 'write session']);
          expect(marksIn(markerPath()), <String, Object?>{
            '*': 'sign-out',
            _key: 'secure',
          });

          // Whatever the store holds for the other key later.
          store.seed(_other, _session);
          final SecureDefaultStorage next = start();
          expect(await next.read(_other), isNull);
          expect(store.valueOf(_other), isNull);
          expect(await next.read(_key), _secureSession);
        });
      }

      test('16, a damaged marker and the first operation is a sign-out, the '
          'store usable: the file has *, and the other key reads null at the '
          'next start', () async {
        store.seed(_key, _session);
        store.seed(_other, _session);
        damage(utf8.encode('{"$_key":'));
        await start().write(_key, null);
        expect(marksIn(markerPath()), containsPair('*', 'sign-out'));
        expect(store.valueOf(_key), isNull);

        expect(await start().read(_other), isNull);
        expect(store.values, isEmpty);
      });

      test('16, a damaged marker and the first operation is a sign-out, the '
          'store unavailable: the file has *, and the other key reads null '
          'at the next start', () async {
        store.seed(_key, _session);
        store.seed(_other, _session);
        damage(utf8.encode('{"$_key":'));
        noPlugin();
        await start().write(_key, null);
        expect(marksIn(markerPath()), containsPair('*', 'sign-out'));

        store.failures.clear();
        final SecureDefaultStorage next = start();
        expect(await next.read(_other), isNull);
        expect(await next.read(_key), isNull);
        expect(store.values, isEmpty);
      });

      test('19, a damaged marker that cannot be repaired: the read throws '
          'and no session is touched', () async {
        store.seed(_key, _session);
        damage(utf8.encode('damaged'));
        markerReadOnly();
        final SecureDefaultStorage storage = start();
        await expectLater(
          storage.read(_key),
          throwsA(isA<FileSystemException>()),
        );
        expect(store.valueOf(_key), _session);
        expect(store.calls, _probeCalls);
        expect(File(markerPath()).readAsStringSync(), 'damaged');
      }, skip: noReadOnly);

      test('20, a sign-in whose secure mark cannot be written: the write '
          'throws before the store gets the session; behind FallbackStorage '
          'it stays in memory, and the session of a user it does not know '
          'is deleted through R1', () async {
        store.seed(_key, _session);
        markerReadOnly();
        await expectLater(
          start().write(_key, _secureSession),
          throwsA(isA<FileSystemException>()),
        );
        expect(store.valueOf(_key), _session);

        printed.clear();
        final FallbackStorage app = FallbackStorage(start());
        await app.write(_key, _secureSession);
        expect(await app.read(_key), _secureSession);
        expect(store.valueOf(_key), isNull);
        expect(
          printed.where((String line) => line.contains('kept in memory')),
          hasLength(1),
        );
        expect(printed.join(), isNot(contains(_key)));
      }, skip: noReadOnly);

      test('20, a first read with an unreadable marker throws and touches '
          'no session', () async {
        store.seed(_key, _session);
        File('${markerPath()}/in-the-way').createSync(recursive: true);
        final SecureDefaultStorage storage = start();
        await expectLater(
          storage.read(_key),
          throwsA(isA<FileSystemException>()),
        );
        expect(store.valueOf(_key), _session);
        expect(store.calls, _probeCalls);
      });

      test('22, X3 (known): the marker file is deleted while a sign-out is '
          'owed: the session is restored; a second sign-out after the wipe '
          'writes the mark again', () async {
        final SecureDefaultStorage storage = start();
        await storage.write(_key, _session);
        store.deleteFailures[_key] = refusal();
        await storage.write(_key, null);
        expect(markNow(_key), 'sign-out');

        File(markerPath()).deleteSync();
        store.deleteFailures.clear();
        expect(await start().read(_key), _session);

        // The same, and the app signs out again after the wipe.
        store.deleteFailures[_key] = refusal();
        await storage.write(_key, null);
        File(markerPath()).deleteSync();
        await storage.write(_key, null);
        expect(markNow(_key), 'sign-out');
        store.deleteFailures.clear();
        expect(await start().read(_key), isNull);
        expect(store.valueOf(_key), isNull);
      });
    });
  }

  group('the marker file', () {
    late String file;
    late SecureStoreMarker marker;
    late List<String> replaced;

    setUp(() {
      file = mobileMarker;
      replaced = <String>[];
      marker = SecureStoreMarker.at(file)..onReplace = replaced.add;
    });

    test('a mark is written only when the file differs, and read from the '
        'file at every call', () async {
      expect(await marker.markOf(_key), isNull);
      await marker.mark(_key, SessionMark.secure);
      await marker.mark(_key, SessionMark.secure);
      expect(replaced, <String>['{"$_key":"secure"}']);
      expect(File(file).readAsStringSync(), '{"$_key":"secure"}');

      // Another writer of the file is seen at the next call: nothing is kept.
      File(file).writeAsStringSync('{"$_key":"sign-out"}');
      expect(await marker.markOf(_key), SessionMark.signOut);
      File(file).deleteSync();
      expect(await marker.markOf(_key), isNull);
    });

    test(
      'the file is owner-only, and no other file is left',
      () async {
        await marker.mark(_key, SessionMark.signOut);
        final Directory folder = File(file).parent;
        expect(folder.listSync().map((FileSystemEntity e) => e.path), <String>[
          file,
        ]);
        expect(File(file).statSync().modeString(), 'rw-------');
      },
      skip: Platform.isWindows,
    );

    test('a replace renames a complete new file from a staging directory next '
        'to the marker; nothing is written in place', () async {
      await marker.mark(_other, SessionMark.secure);
      final String old = File(file).readAsStringSync();
      final Directory folder = File(file).parent;
      List<String> names() => <String>[
        for (final FileSystemEntity entity in folder.listSync(
          followLinks: false,
        ))
          entity.path.substring(folder.path.length + 1),
      ]..sort();

      // The path of the marker is a link to the file: a write in place
      // would go through the link and change its target.
      final String target = '${dir.path}/target';
      File(file).renameSync(target);
      Link(file).createSync(target);

      // The moment before the rename.
      final List<String> texts = <String>[];
      late List<String> entries;
      late String atPath;
      late String staged;
      marker.onReplace = (String text) {
        texts.add(text);
        entries = names();
        atPath = File(file).readAsStringSync();
        staged = File(
          '${folder.path}/${entries.first}/sessions.json.secure',
        ).readAsStringSync();
      };
      await marker.mark(_key, SessionMark.signOut);

      // The staging directory was in the directory of the marker, with the
      // whole new text, while the path still gave the whole old text.
      expect(entries, hasLength(2));
      expect(entries.first, matches(r'^\.sessions\.json\.secure\..+\.d$'));
      expect(entries.last, 'sessions.json.secure');
      expect(atPath, old);
      expect(staged, texts.single);

      // A file took the place of the link, and the target is as it was.
      expect(
        FileSystemEntity.typeSync(file, followLinks: false),
        FileSystemEntityType.file,
      );
      expect(File(file).readAsStringSync(), texts.single);
      expect(marksIn(file), <String, Object?>{
        _other: 'secure',
        _key: 'sign-out',
      });
      expect(File(target).readAsStringSync(), old);
      expect(names(), <String>['sessions.json.secure']);
    }, skip: Platform.isWindows);

    test('a staging directory left by a killed process is deleted at the next '
        'replace once it is old; a fresh one, another directory and a link '
        'are left alone', () async {
      await marker.mark(_other, SessionMark.secure);
      final String folder = File(file).parent.path;
      const String old = '202001010000';
      void touch(List<String> arguments) {
        final ProcessResult result = Process.runSync('touch', arguments);
        expect(result.exitCode, 0, reason: '${result.stderr}');
      }

      final String left = '$folder/.sessions.json.secure.1_a.d';
      File('$left/sessions.json.secure')
        ..createSync(recursive: true)
        ..writeAsStringSync('{"$_key":"sec');
      touch(<String>['-t', old, left]);

      final String fresh = '$folder/.sessions.json.secure.2_b.d';
      Directory(fresh).createSync();

      final String unrelated = '$folder/.sessions.json.3_c.d';
      Directory(unrelated).createSync();
      touch(<String>['-t', old, unrelated]);

      final String outside = '${dir.path}/outside';
      File('$outside/kept').createSync(recursive: true);
      touch(<String>['-t', old, outside]);
      final String link = '$folder/.sessions.json.secure.4_d.d';
      Link(link).createSync(outside);
      touch(<String>['-h', '-t', old, link]);

      await marker.mark(_key, SessionMark.signOut);

      expect(Directory(left).existsSync(), isFalse);
      expect(Directory(fresh).existsSync(), isTrue);
      expect(Directory(unrelated).existsSync(), isTrue);
      expect(Link(link).existsSync(), isTrue);
      expect(File('$outside/kept').existsSync(), isTrue);
      expect(marksIn(file), <String, Object?>{
        _other: 'secure',
        _key: 'sign-out',
      });
    }, skip: Platform.isWindows);

    test('the wiring of Android and iOS: the default storage has no session '
        'file, and its marker is in the application support directory that '
        'path_provider gives', () async {
      const MethodChannel pathProvider = MethodChannel(
        'plugins.flutter.io/path_provider',
      );
      final List<String> asked = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProvider, (MethodCall call) async {
            asked.add(call.method);
            return '${dir.path}/support';
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pathProvider, null),
      );

      final SecureDefaultStorage storage =
          defaultStorageFor(web: false, mobile: true) as SecureDefaultStorage;
      expect(storage.legacyFile, isNull);
      expect(storage.marker, isNotNull);
      // Nothing is asked before the first use.
      expect(asked, isEmpty);

      await storage.write(_key, _session);
      expect(asked.toSet(), <String>{'getApplicationSupportDirectory'});
      expect(marksIn(file), <String, Object?>{_key: 'secure'});
      await storage.write(_key, null);
      expect(marksIn(file), <String, Object?>{_key: 'sign-out'});
      expect(store.valueOf(_key), isNull);
    });

    test('17, damaged after the first use: the next operation of any kind '
        'repairs it', () async {
      final Map<String, Future<void> Function()> operations =
          <String, Future<void> Function()>{
            'a read of a mark': () => marker.markOf(_key),
            'a secure mark': () => marker.mark(_key, SessionMark.secure),
            'a sign-out mark': () => marker.mark(_key, SessionMark.signOut),
          };
      for (final MapEntry<String, Future<void> Function()> operation
          in operations.entries) {
        await marker.mark(_key, SessionMark.secure);
        File(file).writeAsStringSync('{"$_key":"secure"');
        await operation.value();
        expect(
          marksIn(file),
          containsPair('*', 'sign-out'),
          reason: operation.key,
        );
        expect(
          await marker.markOf(_other),
          SessionMark.signOut,
          reason: operation.key,
        );
        File(file).deleteSync();
      }
    });

    test('17, a token refresh with the mark already secure reads the file '
        'and writes nothing', () async {
      final SecureDefaultStorage storage = SecureDefaultStorage(
        secure: SecureAuthStorage(),
        direct: SecureAuthStorage(),
        marker: marker,
      );
      await storage.write(_key, _session);
      expect(replaced, hasLength(1));
      await storage.write(_key, _secureSession);
      expect(replaced, hasLength(1));
      expect(store.valueOf(_key), _secureSession);

      // Read at the write: a file damaged in between is seen.
      File(file).writeAsStringSync('');
      await storage.write(_key, _session);
      expect(marksIn(file), <String, Object?>{'*': 'sign-out', _key: 'secure'});
    });

    test('18, the repair is one step: one replace, with exactly '
        '{"*":"sign-out"}, and no file in which the other key reads '
        'secure', () async {
      File(file)
        ..createSync(recursive: true)
        ..writeAsStringSync('{"k1": 5, "k2": "secure"}');
      expect(await marker.markOf('k2'), SessionMark.signOut);
      expect(replaced, <String>['{"*":"sign-out"}']);
      expect(File(file).readAsStringSync(), '{"*":"sign-out"}');
      expect(await marker.markOf('k1'), SessionMark.signOut);
      expect(replaced, hasLength(1));
    });

    test('21, the path lookup throws an Exception, then an Error, then '
        'works: the first two reads throw a FileSystemException with a '
        'fixed text, the third restores', () async {
      store.seed(_key, _session);
      int lookups = 0;
      String locate() {
        lookups++;
        if (lookups == 1) {
          throw Exception('text of the plugin, $_key');
        }
        if (lookups == 2) {
          throw StateError('Binding has not yet been initialized, $_key');
        }
        return file;
      }

      SecureDefaultStorage start() =>
          secureDefaultStorage(null, markerFile: locate);
      for (int i = 0; i < 2; i++) {
        await expectLater(
          start().read(_key),
          throwsA(
            isA<FileSystemException>()
                .having(
                  (FileSystemException e) => e.message,
                  'message',
                  'The path of the marker of the secure store could not be '
                      'found',
                )
                .having(
                  (FileSystemException e) => '$e',
                  'text',
                  isNot(contains(_key)),
                ),
          ),
        );
        expect(store.valueOf(_key), _session);
      }
      expect(await start().read(_key), _session);
      expect(lookups, 3);
    });

    test('21, a sign-in while the path lookup fails stays in memory and '
        'does not fail; the path is asked at each use', () async {
      bool fails = true;
      int lookups = 0;
      final SecureDefaultStorage storage = secureDefaultStorage(
        null,
        markerFile: () {
          lookups++;
          return fails ? throw StateError('no binding') : file;
        },
      );
      final FallbackStorage app = FallbackStorage(storage);
      await app.write(_key, _session);
      expect(await app.read(_key), _session);
      expect(store.valueOf(_key), isNull);
      expect(File(file).existsSync(), isFalse);

      fails = false;
      final int before = lookups;
      await storage.write(_other, _session);
      expect(lookups, greaterThan(before));
      expect(marksIn(file), containsPair(_other, 'secure'));
    });

    test('23, the marker refuses the key *', () async {
      expect(() => marker.markOf('*'), throwsArgumentError);
      expect(() => marker.mark('*', SessionMark.secure), throwsArgumentError);
      expect(() => marker.mark('*', SessionMark.signOut), throwsArgumentError);
      expect(File(file).existsSync(), isFalse);
    });

    test('two markers of one file are ordered in the isolate: no mark is '
        'lost', () async {
      final SecureStoreMarker second = SecureStoreMarker.at(file);
      await Future.wait(<Future<void>>[
        for (int i = 0; i < 10; i++)
          (i.isEven ? marker : second).mark('key-$i', SessionMark.secure),
      ]);
      expect(marksIn(file), hasLength(10));
    });
  });

  group('the helper of the old session file (R5)', () {
    late SecureStoreMarker marker;
    late List<String> replaced;
    late FileAuthStorage file;

    SecureDefaultStorage start() {
      resetMemoryAnnouncement();
      return SecureDefaultStorage(
        secure: SecureAuthStorage(
          migrateFrom: MarkingFileStorage(file, marker),
        ),
        direct: SecureAuthStorage(),
        legacyFile: file,
        marker: marker,
      );
    }

    setUp(() {
      replaced = <String>[];
      marker = SecureStoreMarker.at('$sessionFile.secure')
        ..onReplace = replaced.add;
      file = FileAuthStorage(sessionFile);
    });

    /// The texts written after the first one that marks the key `sign-out`.
    Iterable<String> afterSignOut() => replaced.skipWhile(
      (String text) => !text.contains('"$_key":"sign-out"'),
    );

    test('12, a sign-out, refused or not, and the start after it: no secure '
        'is written after sign-out', () async {
      final SecureDefaultStorage storage = start();
      await storage.write(_key, _session);
      // An install from before the marker left a copy in the old file.
      await seedFile(_key, _tokenSession);

      store.deleteFailures[_key] = refusal();
      await storage.write(_key, null);
      store.deleteFailures.clear();
      await storage.write(_key, null);
      expect(await fileValue(_key), isNull);
      expect(await start().read(_key), isNull);

      expect(afterSignOut(), isNotEmpty);
      expect(afterSignOut(), everyElement(contains('"$_key":"sign-out"')));
      expect(await markOf(_key), 'sign-out');
    });

    test('7, R1 second try: the mark fails once and the delete is refused: '
        'the sign-out returns normally and the file says sign-out, never '
        'secure', () async {
      final _FailingMarker failing = _FailingMarker('$sessionFile.secure')
        ..onReplace = replaced.add;
      marker = failing;
      final SecureDefaultStorage storage = start();
      await storage.write(_key, _session);

      failing.failures = 1;
      store.deleteFailures[_key] = refusal();
      await storage.write(_key, null);
      expect(failing.asked.where((SessionMark m) => m == SessionMark.signOut), [
        SessionMark.signOut,
        SessionMark.signOut,
      ]);
      expect(await markOf(_key), 'sign-out');
      expect(afterSignOut(), everyElement(contains('"$_key":"sign-out"')));
      expect(store.valueOf(_key), _session);
      expect(printed.single, contains('could not be recorded in the marker'));

      store.deleteFailures.clear();
      expect(await start().read(_key), isNull);
    });

    test('R1 second try after a delete that succeeded: the mark fails once, '
        'the store deletes, and the file says sign-out when the sign-out '
        'returns', () async {
      final _FailingMarker failing = _FailingMarker('$sessionFile.secure')
        ..onReplace = replaced.add;
      marker = failing;
      final SecureDefaultStorage storage = start();
      await storage.write(_key, _session);

      failing.failures = 1;
      failing.asked.clear();
      await storage.write(_key, null);
      expect(store.valueOf(_key), isNull);
      expect(
        failing.asked.where((SessionMark m) => m == SessionMark.signOut),
        hasLength(2),
      );
      // Written by the sign-out itself, not owed to a later write.
      expect(await markOf(_key), 'sign-out');
      expect(replaced.last, contains('"$_key":"sign-out"'));
      expect(printed.single, contains('could not be recorded in the marker'));
    });

    test('an owed mark ends with the next session the store takes: it is '
        'not written over that session at a later write', () async {
      final _FailingMarker failing = _FailingMarker('$sessionFile.secure');
      marker = failing;
      final SecureDefaultStorage storage = start();
      await storage.write(_key, _session);

      // A signs out: the mark fails twice and the delete is refused.
      failing.failures = 3;
      store.deleteFailures[_key] = refusal();
      await expectLater(
        storage.write(_key, null),
        throwsA(isA<SecureAuthStorageException>()),
      );
      store.deleteFailures.clear();

      // The next user signs in while the mark still cannot be written: the
      // owed mark is tried and fails, and the session replaces the one of A.
      await storage.write(_key, _secureSession);
      expect(failing.failures, 0);
      expect(store.valueOf(_key), _secureSession);
      expect(await markOf(_key), 'secure');

      // The marker works again. A token refresh of that user: no sign-out
      // mark, and no delete, which the store would even refuse.
      failing.asked.clear();
      store.calls.clear();
      store.deleteFailures[_key] = refusal();
      final List<String> sessionCalls = <String>[];
      store.onCall = (String method, String sessionKey) {
        if (sessionKey == _key) {
          sessionCalls.add(method);
        }
      };
      await storage.write(_key, _tokenSession);
      expect(failing.asked, isNot(contains(SessionMark.signOut)));
      expect(sessionCalls, <String>['write']);
      expect(store.valueOf(_key), _tokenSession);
      expect(await markOf(_key), 'secure');

      store.deleteFailures.clear();
      store.onCall = null;
      expect(await start().read(_key), _tokenSession);
    });

    test('R1 step 4: a mark that failed twice is owed, and the next write '
        'of the key writes it before anything else', () async {
      final _FailingMarker failing = _FailingMarker('$sessionFile.secure');
      marker = failing;
      final SecureDefaultStorage storage = start();
      await storage.write(_key, _session);

      failing.failures = 2;
      store.deleteFailures[_key] = refusal();
      await expectLater(
        storage.write(_key, null),
        throwsA(isA<SecureAuthStorageException>()),
      );
      expect(await markOf(_key), 'secure');

      // The session of the next user: the mark first, so that R3 deletes.
      await expectLater(
        storage.write(_key, _secureSession),
        throwsA(isA<SecureAuthStorageException>()),
      );
      expect(await markOf(_key), 'sign-out');
      expect(store.valueOf(_key), _session);
    });

    test('12, the file says * and the old file holds a session of a key '
        'never read: deleted from the old file, never moved', () async {
      await seedFile(_other, _tokenSession);
      File('$sessionFile.secure').writeAsStringSync('{"*":"sign-out"}');

      // The helper alone, as the move would call it.
      await MarkingFileStorage(file, marker).write(_key, null);
      expect(replaced, isEmpty);

      expect(await start().read(_other), isNull);
      expect(await fileValue(_other), isNull);
      expect(store.values, isEmpty);
      expect(_filesContaining(dir, _token), isEmpty);
      expect(replaced, isEmpty);
      expect(
        File('$sessionFile.secure').readAsStringSync(),
        '{"*":"sign-out"}',
      );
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

/// The real marker, whose next [failures] `sign-out` marks fail before they
/// reach the file (a disk that is full for a moment).
class _FailingMarker extends SecureStoreMarker {
  _FailingMarker(String file) : super(() => file);

  int failures = 0;

  /// The marks that were asked for.
  final List<SessionMark> asked = <SessionMark>[];

  @override
  Future<void> mark(String key, SessionMark mark) {
    asked.add(mark);
    if (mark == SessionMark.signOut && failures > 0) {
      failures--;
      return Future<void>.error(
        const FileSystemException('No space left on device'),
      );
    }
    return super.mark(key, mark);
  }
}
