// A cache that can't be opened: `FirebaseFirestore.instanceFor` returns at once and opens the cache in the background, so
// every operation, including the ones queued while the open was running, fails with the error of the open (before,
// the first queued one failed with `LateInitializationError: Field 'localStore'`). The pattern of
// `openWithMemoryFallback` (cloud_firestore_dart_sqlite) then works: wait for a first operation, terminate,
// create an instance with a memory cache.

@TestOn('vm')
library;

import 'dart:async';

import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';
import 'package:uuid/uuid.dart';

import '../../../util/test_hygiene.dart';
import 'clear_persistence_test.dart'
    show firestoreErrorWithCode, newApp, offlineSettings;

/// An opener that fails, after [delay], like the web opener when another tab holds the cache.
OpenDatabase failingOpener(Completer<void> opening, Duration delay) {
  return (
    String path, {
    int? version,
    OnConfigure? onConfigure,
    OnCreate? onCreate,
    OnVersionChange? onUpgrade,
    OnVersionChange? onDowngrade,
    OnOpen? onOpen,
  }) async {
    if (!opening.isCompleted) {
      opening.complete();
    }
    await Future<void>.delayed(delay);
    throw FirestoreException(
      message: 'The cache is open in another tab.',
      errorCode: FirestoreErrorCode.failedPrecondition,
    );
  };
}

void main() {
  checkTestsLeaveNothingBehind();

  test('operations queued while the cache fails to open fail with the error '
      'of the open', () async {
    final FirebaseApp app = newApp('init-error-${const Uuid().v4()}');
    addTearDown(app.delete);
    final Completer<void> opening = Completer<void>();
    final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
      app: app,
      settings: offlineSettings,
      openDatabase: failingOpener(opening, const Duration(milliseconds: 100)),
    );
    addTearDown(firestore.terminate);
    await opening.future;

    // Queued behind the initialization, which is still opening the cache.
    final List<Future<Object?>> operations = <Future<Object?>>[
      firestore.namedQuery('none'),
      firestore.doc('col/doc').get(GetOptions(source: Source.cache)),
      firestore.collection('col').get(GetOptions(source: Source.cache)),
      firestore.namedQuery('none'),
    ];
    for (final Future<Object?> operation in operations) {
      await expectLater(
        operation,
        throwsA(firestoreErrorWithCode(FirestoreErrorCode.failedPrecondition)),
      );
    }
    // And the operations requested afterwards.
    await expectLater(
      firestore.namedQuery('none'),
      throwsA(firestoreErrorWithCode(FirestoreErrorCode.failedPrecondition)),
    );
  });

  test('the fallback to a memory cache: wait for a first operation, '
      'terminate, create again', () async {
    final FirebaseApp app = newApp('fallback-${const Uuid().v4()}');
    addTearDown(app.delete);
    final FirebaseFirestore persistent = FirebaseFirestore.instanceFor(
      app: app,
      settings: offlineSettings,
      openDatabase: failingOpener(Completer<void>(), Duration.zero),
    );
    FirebaseFirestore firestore;
    try {
      await persistent.namedQuery('openWithMemoryFallback');
      fail('the cache opened');
    } on FirestoreException catch (e) {
      expect(e.errorCode, FirestoreErrorCode.failedPrecondition);
      await persistent.terminate();
      firestore = FirebaseFirestore.instanceFor(
        app: app,
        settings: offlineSettings.copyWith(
          cacheSettings: const MemoryCacheSettings(),
        ),
      );
    }
    addTearDown(firestore.terminate);
    expect(firestore, isNot(same(persistent)));
    expect(await firestore.namedQuery('none'), isNull);
  });
}
