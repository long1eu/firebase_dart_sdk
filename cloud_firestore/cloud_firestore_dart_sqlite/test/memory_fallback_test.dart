@TestOn('vm')
library;

import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
import 'package:cloud_firestore_dart_sqlite/cloud_firestore_dart_sqlite.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

int _apps = 0;

/// An opener whose every open fails with a `failed-precondition` caused by
/// [cause].
OpenDatabase failingOpener(Object? cause) {
  return (
    String name, {
    int? version,
    OnConfigure? onConfigure,
    OnCreate? onCreate,
    OnVersionChange? onUpgrade,
    OnVersionChange? onDowngrade,
    OnOpen? onOpen,
  }) async {
    throw FirestoreException(
      errorCode: FirestoreErrorCode.failedPrecondition,
      message: 'cannot open $name',
      cause: cause,
    );
  };
}

void main() {
  late FirebaseApp app;

  setUp(() {
    app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: 'demo-key',
        appId: '1:1234567890:dart:fallback',
        projectId: 'demo-fallback',
      ),
      name: 'fallback-${_apps++}',
    );
  });

  tearDown(() async {
    await FirebaseFirestore.instanceFor(app: app).terminate();
    await app.delete();
  });

  Future<FirebaseFirestore> open(Object? cause) => openWithMemoryFallback(
    app: app,
    openDatabase: failingOpener(cause),
    settings: Settings(cacheSettings: PersistentCacheSettings()),
  );

  test('a locked cache falls back to a memory cache', () async {
    final FirebaseFirestore firestore = await open(
      const SqliteCacheLockedException(
        name: 'db',
        lockTimeout: Duration(seconds: 2),
      ),
    );
    expect(firestore.persistentCacheIndexManager, isNull);
  });

  test('a failed-precondition of another opener still falls back', () async {
    final FirebaseFirestore firestore = await open(null);
    expect(firestore.persistentCacheIndexManager, isNull);
  });

  test('a failed-precondition caused by another cache error is rethrown', () {
    expect(
      open(SqliteOpfsException('disk I/O error', 10)),
      throwsA(
        isA<FirestoreException>().having(
          (FirestoreException e) => e.cause,
          'cause',
          isA<SqliteOpfsException>(),
        ),
      ),
    );
  });
}
