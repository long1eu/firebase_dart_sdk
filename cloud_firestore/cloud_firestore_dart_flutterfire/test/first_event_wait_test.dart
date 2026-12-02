// FlutterFireAuthTokenProvider.getAccessToken and a source that never
// reports its user: the wait for the first event runs out once, and later
// calls answer at once (review of 2026-12-03, minor 1).

import 'dart:async';

import 'package:cloud_firestore_dart_flutterfire/cloud_firestore_dart_flutterfire.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:flutter_test/flutter_test.dart';

class _User implements IdTokenUser {
  @override
  String get uid => 'alice';

  @override
  Future<String?> getIdToken({required bool forceRefresh}) async =>
      'alice-token';
}

const Duration _timeout = Duration(milliseconds: 300);

void main() {
  test('a silent source: the first call waits userChangeTimeout, the next '
      'ones do not wait again', () async {
    IdTokenUser? current;
    bool ready = false;
    final StreamController<IdTokenUser?> changes =
        StreamController<IdTokenUser?>.broadcast(sync: true);
    final FlutterFireAuthTokenProvider provider =
        FlutterFireAuthTokenProvider.fromSource(
          currentUser: () => current,
          idTokenChanges: changes.stream,
          userChangeTimeout: _timeout,
        );
    unawaited(provider.ready.then((_) => ready = true));
    final Stopwatch watch = Stopwatch()..start();
    await expectLater(
      provider.getAccessToken(forceRefresh: false),
      throwsA(isA<FirebaseNoSignedInUserException>()),
    );
    // Control: the first call did wait.
    expect(watch.elapsed, greaterThanOrEqualTo(_timeout));

    for (int call = 0; call < 3; call++) {
      watch.reset();
      await expectLater(
        provider.getAccessToken(forceRefresh: false),
        throwsA(isA<FirebaseNoSignedInUserException>()),
      );
      expect(watch.elapsed, lessThan(_timeout), reason: 'waited again');
    }
    await pumpEventQueue();
    expect(ready, isFalse, reason: 'no event came');

    // The source speaks at last: the provider follows it.
    current = _User();
    changes.add(current);
    expect(
      (await provider.getAccessToken(forceRefresh: false)).token,
      'alice-token',
    );
    await provider.dispose();
  });
}
