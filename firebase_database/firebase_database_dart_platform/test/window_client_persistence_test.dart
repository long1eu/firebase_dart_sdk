// A client made while its app's delete ran, with the SQLite persistence, then the app created
// again: the new client of the same database opens the cache file after the window client's close,
// so it is durable at once instead of waiting about 7.5 s for the file (a persistence object per
// call) or keeping its data in memory (one object for every call). On a core like the native
// ones, where a use comes while the delete runs.

import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:firebase_database_dart/firebase_database_dart.dart' as fs;
import 'package:firebase_database_dart_platform/firebase_database_dart_platform.dart';
import 'package:firebase_database_dart_platform/src/firebase_database.dart';
import 'package:firebase_database_dart_sqlite/firebase_database_dart_sqlite.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'harness.dart';
import 'recreated_app_pinned_support.dart';

void main() {
  registerForTests();

  late FirebasePlatform dartCore;
  late Directory directory;
  setUpAll(() {
    dartCore = FirebasePlatform.instance;
    FirebasePlatform.instance = NativeLikeCore();
  });
  tearDownAll(() => FirebasePlatform.instance = dartCore);
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('rtdb_window_');
  });
  tearDown(() => directory.delete(recursive: true));

  for (final bool shared in <bool>[false, true]) {
    final String how = shared
        ? 'one persistence object'
        : 'a persistence per call';
    test('$how: the client after the create again is durable without waiting '
        'for the file', () async {
      final List<String> printed = <String>[];
      final DebugPrintCallback savedPrint = debugPrint;
      final DartDatabaseConfig savedConfig = DartFirebaseDatabase.config;
      final fs.DatabasePersistence one = sqlitePersistence(directory.path);
      DartFirebaseDatabase.config = DartDatabaseConfig(
        persistenceFor: (int size) => shared
            ? one
            : sqlitePersistence(directory.path, cacheSizeBytes: size),
      );
      debugPrint = (String? message, {int? wrapWidth}) =>
          printed.add(message ?? '');
      try {
        final String name = shared ? 'p-shared' : 'p-per-call';
        final FirebaseApp app = await Firebase.initializeApp(
          name: name,
          options: options,
        );
        fs.FirebaseDatabase? window;
        duringDelete = (String deleting) {
          if (deleting == name) {
            window = FirebaseDatabaseDart.clientFor(app);
            window!.ref('w').set(1).ignore();
          }
        };
        try {
          await app.delete();
        } finally {
          duringDelete = null;
        }
        // The window client has its store open by now.
        await Future<void>.delayed(const Duration(milliseconds: 200));
        final FirebaseApp again = await Firebase.initializeApp(
          name: name,
          options: options,
        );
        final Stopwatch watch = Stopwatch()..start();
        final DatabaseReference ref = FirebaseDatabase.instanceFor(
          app: again,
        ).ref('a');
        ref.set(2).ignore();
        await ref.onValue.first.timeout(const Duration(seconds: 15));
        watch.stop();
        final fs.FirebaseDatabase client = FirebaseDatabaseDart.clientFor(
          again,
        );
        expect(window, isNotNull);
        expect(identical(client, window), isFalse);
        expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
        expect(client.persistenceEnabled, isTrue);
        expect(
          printed.where((String line) => line.contains('memory only')),
          isEmpty,
        );
        await again.delete();
      } finally {
        debugPrint = savedPrint;
        DartFirebaseDatabase.config = savedConfig;
      }
    });
  }
}
