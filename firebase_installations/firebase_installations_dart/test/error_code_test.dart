// The typed view of the exception codes and the test constructors.
@TestOn('vm')
library;

import 'dart:io';

import 'package:firebase_installations_dart/firebase_installations_dart.dart';
import 'package:firebase_installations_dart/io.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';

FirebaseInstallationsException _with(String code) =>
    FirebaseInstallationsException(code: code, message: 'm');

void main() {
  group('InstallationsErrorCode', () {
    test('maps every code the package throws and round-trips its string', () {
      // ignore: deprecated_member_use_from_same_package
      for (final String code in firebaseInstallationsExceptionCodes) {
        final InstallationsErrorCode value = _with(code).errorCode;
        expect(value, isNot(InstallationsErrorCode.unknown), reason: code);
        expect(value.code, code);
      }
      expect(
        InstallationsErrorCode.values.length - 1,
        // ignore: deprecated_member_use_from_same_package
        firebaseInstallationsExceptionCodes.length,
      );
    });

    test('maps kebab case to camel case names', () {
      expect(_with('bad-config').errorCode, InstallationsErrorCode.badConfig);
      expect(
        _with('too-many-requests').errorCode,
        InstallationsErrorCode.tooManyRequests,
      );
    });

    test('an unrecognised code is unknown', () {
      expect(_with('new-code').errorCode, InstallationsErrorCode.unknown);
      expect(_with('').errorCode, InstallationsErrorCode.unknown);
    });
  });

  group('test constructors', () {
    test('FirebaseInstallations.test takes the seams', () async {
      final FirebaseInstallations installations = FirebaseInstallations.test(
        newFisApp(),
        store: MemoryKeyValueStore(),
        clock: () => DateTime.utc(2026),
        random: () => 0.5,
        delay: (Duration duration) async {},
      );
      addTearDown(installations.close);
      expect(installations.headers, isEmpty);
    });

    test(
      'FileKeyValueStore.test takes the clock and the command runner',
      () async {
        final Directory dir = Directory.systemTemp.createTempSync(
          'fis_test_ctor_',
        );
        addTearDown(() => dir.deleteSync(recursive: true));
        final FileKeyValueStore store = FileKeyValueStore.test(
          dir.path,
          clock: () => DateTime.utc(2026),
        );
        addTearDown(store.close);
        await store.write('k', 'v');
        expect(await store.read('k'), 'v');
      },
    );
  });
}
