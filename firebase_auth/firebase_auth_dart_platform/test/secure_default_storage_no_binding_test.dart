// The default storage before any binding exists (an app that uses Firebase
// before WidgetsFlutterBinding.ensureInitialized()): no plugin can be called,
// so the secure store counts as unavailable. Its own file, because the other
// tests need a binding and a binding cannot be removed.

import 'dart:io';

import 'package:firebase_auth_dart_platform/src/secure_default_storage.dart';
import 'package:firebase_auth_dart_platform/src/storage.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    show FileAuthStorage;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_secure_store.dart';

const String _key = 'firebase_auth_providers_dart:api-key:[DEFAULT]';
const String _session = '{"version":2,"uid":"b","refreshToken":"r"}';

void main() {
  test(
    'without a binding the sessions are kept in memory, with one line',
    () async {
      final List<String> printed = <String>[];
      final DebugPrintCallback saved = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) =>
          printed.add('$message');
      addTearDown(() => debugPrint = saved);

      final SecureDefaultStorage storage = secureDefaultStorage(null);
      expect(await storage.read('key'), isNull);
      await storage.write('key', 'session');
      expect(await storage.read('key'), 'session');
      expect(storage.usesMemory, isTrue);
      expect(
        printed.single,
        contains('WidgetsFlutterBinding.ensureInitialized()'),
      );
      expect(printed.single, contains('in memory until the program ends'));
    },
  );

  // Case 13 of the design note of 2026-12-06, "no binding": the store is
  // unavailable for the run, so a sign-in marks nothing (R6) and a sign-out
  // marks (R1). What the next run with the store then does with the mark is
  // in secure_default_storage_test.dart and
  // fallback_storage_signout_test.dart: this file can never have a store.
  group('without a binding, behind FallbackStorage:', () {
    late Directory dir;
    late String marker;
    late List<String> printed;
    late DebugPrintCallback saved;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('no_binding');
      marker = '${dir.path}/support/sessions.json.secure';
      printed = <String>[];
      saved = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) =>
          printed.add('$message');
      resetMemoryAnnouncement();
    });

    tearDown(() {
      debugPrint = saved;
      dir.deleteSync(recursive: true);
    });

    test('a path lookup that works (the FFI generation of the path plugin): '
        'the sign-in writes no file, the sign-out marks', () async {
      final FallbackStorage app = FallbackStorage(
        secureDefaultStorage(null, markerFile: () => marker),
      );
      expect(await app.read(_key), isNull);
      await app.write(_key, _session);
      expect(await app.read(_key), _session);
      expect(dir.listSync(recursive: true), isEmpty);

      await app.write(_key, null);
      expect(await app.read(_key), isNull);
      expect(marksIn(marker), <String, Object?>{_key: 'sign-out'});
      expect(printed, hasLength(1), reason: 'the line about memory');
    });

    test('a path lookup that throws an Error (the channel generation): the '
        'sign-out prints, returns normally and marks nothing', () async {
      final FallbackStorage app = FallbackStorage(
        secureDefaultStorage(
          null,
          markerFile: () => throw StateError('no binding, $_key'),
        ),
      );
      await app.write(_key, _session);
      expect(await app.read(_key), _session);
      expect(printed, hasLength(1), reason: 'the line about memory');

      await app.write(_key, null);
      expect(await app.read(_key), isNull);
      expect(dir.listSync(recursive: true), isEmpty);
      expect(printed, hasLength(2));
      expect(printed.last, contains('could not be recorded in the marker'));
      expect(
        printed.last,
        contains('The path of the marker of the secure store could not be'),
      );
      expect(printed.join(), isNot(contains(_key)));
    });

    test('the desktop wiring: the old session file is untouched by the '
        'sign-in and deleted from by the sign-out', () async {
      final String sessionFile = '${dir.path}/app/sessions.json';
      final FileAuthStorage old = FileAuthStorage(sessionFile);
      await old.write(_key, 'old copy');
      final FallbackStorage app = FallbackStorage(
        secureDefaultStorage(sessionFile),
      );
      expect(await app.read(_key), isNull);
      await app.write(_key, _session);
      expect(await old.read(_key), 'old copy');
      expect(File('$sessionFile.secure').existsSync(), isFalse);

      await app.write(_key, null);
      expect(await old.read(_key), isNull);
      expect(marksIn('$sessionFile.secure'), <String, Object?>{
        _key: 'sign-out',
      });
    });
  });
}
