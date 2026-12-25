// `terminate()` then `clearPersistence()` with the opener of this package, when the cache file could not be opened:
// a file SQLite refuses as damaged is deleted, with its side files.
@TestOn('vm')
library;

import 'dart:io';

import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
import 'package:cloud_firestore_dart_sqlite/cloud_firestore_dart_sqlite.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

int _names = 0;

void main() {
  late Directory directory;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('clear_failed_open_');
  });
  tearDown(() => directory.deleteSync(recursive: true));

  FirebaseApp newApp() {
    final FirebaseApp app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: 'key',
        appId: '1:1:dart:x',
        projectId: 'demo-test',
      ),
      name: 'clear-after-failed-open-${_names++}',
    );
    addTearDown(app.delete);
    return app;
  }

  FirebaseFirestore instance(FirebaseApp app) => FirebaseFirestore.instanceFor(
    app: app,
    openDatabase: sqliteOpener(directory: directory.path),
    // Nothing listens on port 1.
    settings: Settings(
      cacheSettings: PersistentCacheSettings(),
    ).withEmulator('127.0.0.1', 1),
  );

  test('control: a cache file that opened is deleted', () async {
    final FirebaseFirestore firestore = instance(newApp());
    expect(await firestore.getPendingWriteCount(), 0);
    await firestore.terminate();
    expect(directory.listSync(), isNotEmpty);
    await firestore.clearPersistence();
    expect(directory.listSync(), isEmpty);
  });

  test('a damaged cache file that failed to open is deleted', () async {
    final FirebaseApp app = newApp();
    FirebaseFirestore firestore = instance(app);
    // ignore: unawaited_futures
    firestore.doc('notes/a').set(<String, Object?>{'of': 'the earlier user'});
    expect(await firestore.getPendingWriteCount(), 1);
    await firestore.terminate();

    // The header only: the rest of the file, with the write, stays on disk.
    final File file = directory.listSync().whereType<File>().singleWhere(
      (File f) => f.path.endsWith('.db'),
    );
    final RandomAccessFile raw = file.openSync(mode: FileMode.append)
      ..setPositionSync(0);
    raw.writeFromSync(List<int>.filled(16, 0x41));
    raw.closeSync();
    for (final String suffix in <String>['-wal', '-shm']) {
      final File side = File('${file.path}$suffix');
      if (side.existsSync()) {
        side.deleteSync();
      }
    }
    File('${file.path}-journal').writeAsStringSync('left over');

    firestore = instance(app);
    await expectLater(firestore.getPendingWriteCount(), throwsA(anything));
    await firestore.terminate();
    await firestore.clearPersistence();
    expect(directory.listSync(), isEmpty);
  });
}
