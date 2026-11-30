import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:secure_flow_store/secure_flow_store.dart';
import 'package:secure_flow_store/src/windows/dpapi_store.dart';
import 'package:test/test.dart';

const String _account =
    'firebase_auth_secure_storage:abc/firebase_auth_providers_dart:key';
const String _secret = '{"refreshToken":"secret-refresh-token","ünïcode":"✓"}';

/// A stand-in for DPAPI: the blob is the entropy's length, the entropy and
/// the data XOR 0x5A; a blob unprotected with another entropy fails as
/// DPAPI does (`ERROR_INVALID_DATA`).
class _FakeCipher implements DpapiCipher {
  int protects = 0;
  SecretStoreError? failure;

  @override
  Uint8List protect(Uint8List data, Uint8List entropy) {
    protects++;
    final SecretStoreError? failure = this.failure;
    if (failure != null) {
      throw failure;
    }
    return Uint8List.fromList(<int>[
      entropy.length,
      ...entropy,
      for (final int byte in data) byte ^ 0x5A,
    ]);
  }

  @override
  Uint8List unprotect(Uint8List blob, Uint8List entropy) {
    final int length = blob.isEmpty ? 0 : blob[0];
    if (blob.isEmpty ||
        blob.length < 1 + length ||
        !_same(blob.sublist(1, 1 + length), entropy)) {
      throw const SecretStoreError(
        function: 'CryptUnprotectData',
        status: 13,
        message: 'Win32 error 13',
      );
    }
    return Uint8List.fromList(<int>[
      for (final int byte in blob.sublist(1 + length)) byte ^ 0x5A,
    ]);
  }

  static bool _same(List<int> a, List<int> b) {
    if (a.length != b.length) {
      return false;
    }
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) {
        return false;
      }
    }
    return true;
  }
}

void main() {
  late Directory root;
  late String dir;
  late _FakeCipher cipher;
  late DpapiSecretStore store;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('ssd_dpapi');
    dir = '${root.path}${Platform.pathSeparator}firebase_auth_secure_storage';
    cipher = _FakeCipher();
    store = DpapiSecretStore(directory: () => dir, cipher: cipher);
  });

  tearDown(() => root.delete(recursive: true));

  test(
    'the constructor resolves nothing; the first call creates the directory',
    () async {
      int resolved = 0;
      final DpapiSecretStore lazy = DpapiSecretStore(
        directory: () {
          resolved++;
          return dir;
        },
        cipher: cipher,
      );
      expect(resolved, 0);
      expect(Directory(dir).existsSync(), isFalse);
      await lazy.write(_account, _secret);
      await lazy.read(_account);
      expect(resolved, 1);
      expect(Directory(dir).existsSync(), isTrue);
    },
  );

  test('round trip, including non-ASCII text', () async {
    expect(await store.read(_account), isNull);
    await store.write(_account, _secret);
    expect(await store.read(_account), _secret);
  });

  test(
    'one file per account, named by a hash, without the plain text',
    () async {
      await store.write(_account, _secret);
      await store.write('other', 'x');
      final List<FileSystemEntity> files = Directory(dir).listSync();
      expect(files, hasLength(2));
      final File file = File(store.fileOf(_account));
      expect(file.existsSync(), isTrue);
      // The file name only: the directory may hold a drive letter (C:\).
      final String name = file.path.split(Platform.pathSeparator).last;
      expect(name, matches(RegExp(r'^[0-9a-f]{32}\.dpapi$')));
      expect(name, isNot(contains(':')));
      expect(name, isNot(contains('firebase_auth')));
      final String raw = latin1.decode(file.readAsBytesSync());
      expect(raw, isNot(contains('secret-refresh-token')));
    },
  );

  test('a write replaces the value and leaves no temporary file', () async {
    await store.write(_account, 'first');
    await store.write(_account, 'second');
    expect(await store.read(_account), 'second');
    expect(Directory(dir).listSync(), hasLength(1));
  });

  test('delete removes the file; deleting nothing succeeds', () async {
    await store.write(_account, _secret);
    await store.delete(_account);
    expect(await store.read(_account), isNull);
    expect(File(store.fileOf(_account)).existsSync(), isFalse);
    await store.delete(_account);
    await store.delete('never written');
  });

  test('a file moved onto another account does not decrypt', () async {
    await store.write(_account, _secret);
    File(store.fileOf(_account)).renameSync(store.fileOf('another'));
    await expectLater(
      store.read('another'),
      throwsA(
        isA<SecretStoreError>()
            .having(
              (SecretStoreError e) => e.function,
              'function',
              'CryptUnprotectData',
            )
            .having(
              (SecretStoreError e) => '$e',
              'text',
              isNot(contains('secret')),
            ),
      ),
    );
  });

  test('a failed encryption writes nothing', () async {
    cipher.failure = const SecretStoreError(
      function: 'CryptProtectData',
      status: 5,
      message: 'access denied',
    );
    await expectLater(
      store.write(_account, _secret),
      throwsA(isA<SecretStoreError>()),
    );
    expect(Directory(dir).existsSync(), isFalse);
  });

  test('a refused encryption without files there is unavailable', () async {
    cipher.failure = const SecretStoreError(
      function: 'CryptProtectData',
      status: 5,
      message: 'access denied',
    );
    final Object error = await store
        .write(_account, _secret)
        .then<Object>((_) => fail('wrote'), onError: (Object e) => e);
    expect((error as SecretStoreError).function, 'CryptProtectData');
    expect(
      classifySecretStoreFailure(error, platform: 'windows'),
      SecretStoreFailure.unavailable,
    );
  });

  test('a refused encryption next to existing files is locked', () async {
    await store.write('other/account', 'written in the desktop session');
    cipher.failure = const SecretStoreError(
      function: 'CryptProtectData',
      status: 5,
      message: 'access denied',
    );
    final Object error = await store
        .write(_account, _secret)
        .then<Object>((_) => fail('wrote'), onError: (Object e) => e);
    expect((error as SecretStoreError).function, dpapiProtectExisting);
    expect(error.status, 5);
    expect(
      classifySecretStoreFailure(error, platform: 'windows'),
      SecretStoreFailure.locked,
    );
  });

  test(
    'another encryption error next to existing files stays as it is',
    () async {
      await store.write('other/account', 'value');
      cipher.failure = const SecretStoreError(
        function: 'CryptProtectData',
        status: 13,
        message: 'invalid data',
      );
      final Object error = await store
          .write(_account, _secret)
          .then<Object>((_) => fail('wrote'), onError: (Object e) => e);
      expect((error as SecretStoreError).function, 'CryptProtectData');
    },
  );

  test(
    'a file that cannot be read is a SecretStoreError, not a null',
    () async {
      Directory(store.fileOf(_account)).createSync(recursive: true);
      await expectLater(
        store.read(_account),
        throwsA(
          isA<SecretStoreError>().having(
            (SecretStoreError e) => e.function,
            'function',
            'File.read',
          ),
        ),
      );
    },
  );

  test('a directory that cannot be resolved fails the call', () async {
    final DpapiSecretStore broken = DpapiSecretStore(
      directory: () => throw const SecretStoreError(
        function: 'LOCALAPPDATA',
        message: 'not set',
      ),
      cipher: cipher,
    );
    await expectLater(broken.read(_account), throwsA(isA<SecretStoreError>()));
  });

  test('decrypted bytes that are not UTF-8 fail without the bytes', () async {
    final File file = File(store.fileOf(_account));
    file.parent.createSync(recursive: true);
    final Uint8List entropy = utf8.encode(_account);
    file.writeAsBytesSync(<int>[
      entropy.length,
      ...entropy,
      0xFF ^ 0x5A,
      0xFE ^ 0x5A,
    ]);
    await expectLater(
      store.read(_account),
      throwsA(
        isA<SecretStoreError>().having(
          (SecretStoreError e) => e.message,
          'message',
          'the stored secret is not UTF-8 text',
        ),
      ),
    );
  });

  test('a write does not use a shared temporary name', () async {
    // The temporary name of earlier versions, taken by something else.
    final Directory shared = Directory('${store.fileOf(_account)}.tmp')
      ..createSync(recursive: true);
    await store.write(_account, _secret);
    expect(await store.read(_account), _secret);
    expect(shared.existsSync(), isTrue);
  });

  test(
    'another process\'s temporary file is neither used nor removed',
    () async {
      final File foreign = File('${store.fileOf(_account)}.999.deadbeef.tmp')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(<int>[1, 2, 3]);
      await store.write(_account, _secret);
      expect(await store.read(_account), _secret);
      expect(foreign.readAsBytesSync(), <int>[1, 2, 3]);
      final List<String> names = <String>[
        for (final FileSystemEntity e in Directory(dir).listSync())
          e.path.split(Platform.pathSeparator).last,
      ];
      expect(names.where((String n) => n.endsWith('.tmp')), hasLength(1));
    },
  );

  test('two writes of one account at once leave one whole value', () async {
    await Future.wait(<Future<void>>[
      store.write(_account, 'value a'),
      store.write(_account, 'value b'),
    ]);
    expect(await store.read(_account), anyOf('value a', 'value b'));
    expect(Directory(dir).listSync(), hasLength(1));
  });

  test(
    'a corrupt file fails as a typed error, not unavailable, and stays',
    () async {
      final File file = File(store.fileOf(_account))
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(<int>[0xFF, 0x00, 0x42]);
      Object? error;
      try {
        await store.read(_account);
      } on SecretStoreError catch (e) {
        error = e;
      }
      expect(error, isA<SecretStoreError>());
      final SecretStoreError failure = error! as SecretStoreError;
      expect(failure.function, 'CryptUnprotectData');
      expect(
        classifySecretStoreFailure(failure, platform: 'windows'),
        isNot(SecretStoreFailure.unavailable),
      );
      expect(file.readAsBytesSync(), <int>[0xFF, 0x00, 0x42]);
      await store.delete(_account);
      expect(file.existsSync(), isFalse);
    },
  );

  test('an empty file fails the same way', () async {
    File(store.fileOf(_account))
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(<int>[]);
    await expectLater(
      store.read(_account),
      throwsA(
        isA<SecretStoreError>().having(
          (SecretStoreError e) => e.function,
          'function',
          'CryptUnprotectData',
        ),
      ),
    );
  });
}
