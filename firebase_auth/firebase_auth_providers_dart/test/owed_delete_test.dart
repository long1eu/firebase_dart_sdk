// A sign-out whose delete the storage refused is owed. Two things must hold while it is owed:
//
// * the session is not taken back when the storage reports a change another tab made (an
//   ObservableAuthStorage): the stored session of the owed user is skipped, and the delete is tried again;
// * a sign-out the backend forced (a revoked refresh token, a disabled account) throws the error of the backend,
//   not that of the storage; the delete is owed all the same.
//
// And two things about when it is owed:
//
// * a signOut issued while the delete of another signOut is under way does not report the sign-out as done when
//   that delete fails: it tries the delete again and throws too;
// * once another tab has stored the session of another user over the owed one, or has signed out (the storage
//   reports a change after the delete failed, and is empty), nothing is owed any more: a fresh sign-in of the
//   first user in another tab is followed.
//
// The storage is the only fake: one browser storage whose deletes (or every write) can be made to fail, and which
// tells its listeners about the writes of "another tab" (writeElsewhere).

import 'dart:async';

import 'package:firebase_app_dart/firebase_app_dart.dart' show AuthTokenChange;
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:test/test.dart';

import 'fakes.dart';
import 'harness.dart';

const String _key = 'firebase_auth_providers_dart:$apiKey';
const String _uidA = 'uid-of-a@x.com';
const String _uidB = 'uid-of-b@x.com';

class _Refused implements Exception {
  const _Refused(this.operation);

  final String operation;

  @override
  String toString() => 'the storage refused the $operation';
}

/// A storage whose deletes and session writes can be refused. It counts its calls.
class _Store implements AuthStorage {
  final Map<String, String> values = <String, String>{};
  bool failDeletes = false;
  bool failWrites = false;
  bool failReads = false;
  int deletes = 0;
  int reads = 0;

  /// While set, a delete that has arrived waits for it before it fails or deletes.
  Completer<void>? holdDeletes;

  /// Completes when a delete has arrived.
  final Completer<void> deleteArrived = Completer<void>();

  @override
  FutureOr<String?> read(String key) {
    reads++;
    if (failReads) {
      throw const _Refused('read');
    }
    return values[key];
  }

  @override
  Future<void> write(String key, String? value) async {
    if (value == null) {
      deletes++;
      if (!deleteArrived.isCompleted) {
        deleteArrived.complete();
      }
      await holdDeletes?.future;
      if (failDeletes) {
        throw const _Refused('delete');
      }
      values.remove(key);
      return;
    }
    if (failWrites) {
      throw const _Refused('write');
    }
    values[key] = value;
  }
}

/// [_Store] as the storage of one tab of a browser: it reports the writes of the other tabs.
class _TabStore extends _Store implements ObservableAuthStorage {
  final StreamController<String> _changes = StreamController<String>.broadcast(
    sync: true,
  );

  /// Another tab stored [value] (or deleted the session, for null).
  void writeElsewhere(String key, String? value) {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
    _changes.add(key);
  }

  @override
  Future<({bool written, String? existing})> writeIf(
    String key,
    String value,
    bool Function(String? existing) replaces,
  ) => writeIfByReadThenWrite(this, key, value, replaces);

  @override
  Stream<void> changes(String key) =>
      _changes.stream.where((String changed) => changed == key);
}

Future<void> _settle() async {
  for (int i = 0; i < 5; i++) {
    await pump();
  }
}

/// The stored session of [uid], as another tab would write it.
String _sessionOf(
  String uid, {
  String refreshToken = 'refresh-of-another-tab',
}) => '{"version":2,"uid":"$uid","refreshToken":"$refreshToken"}';

Matcher get _throwsRefused => throwsA(isA<_Refused>());

void main() {
  late FakeBackend backend;

  setUp(() => backend = FakeBackend());

  group('an owed delete and the changes of other tabs', () {
    late _TabStore store;
    late FirebaseAuth auth;

    setUp(() {
      store = _TabStore();
      auth = backend.create(storage: store);
    });

    tearDown(() => auth.dispose());

    Future<void> signOutIsRefused() async {
      await auth.signInWithEmailAndPassword(email: 'a@x.com', password: 'pw');
      expect(store.values[_key], contains(_uidA));
      store.failDeletes = true;
      await expectLater(auth.signOut(), _throwsRefused);
      expect(auth.currentUser, isNull);
      expect(store.values[_key], contains(_uidA));
    }

    test(
      'control: without an owed delete, a session another tab stores is taken over',
      () async {
        store.writeElsewhere(_key, _sessionOf(_uidA));
        await _settle();
        expect(auth.uid, _uidA);
      },
    );

    test(
      'the session whose delete is owed is not taken back, and the delete is tried again',
      () async {
        await signOutIsRefused();
        final List<String?> states = <String?>[];
        final StreamSubscription<User?> s = auth
            .authStateChanges()
            .skip(1)
            .listen((User? user) => states.add(user?.uid));
        final int deletes = store.deletes;

        // Another tab stores its hourly token refresh of the same user.
        store.writeElsewhere(_key, _sessionOf(_uidA));
        await _settle();

        expect(auth.currentUser, isNull);
        expect(auth.refreshToken, isNull);
        expect(states, isEmpty);
        expect(store.deletes, deletes + 1, reason: 'one more try, no loop');

        // The storage deletes again: the next change completes the sign-out.
        store.failDeletes = false;
        store.writeElsewhere(_key, _sessionOf(_uidA));
        await _settle();
        expect(auth.currentUser, isNull);
        expect(store.values[_key], isNull);
        expect(states, isEmpty);

        // Settled: a session another tab stores now is a sign-in there, and is followed again.
        store.writeElsewhere(_key, _sessionOf(_uidA));
        await _settle();
        expect(auth.uid, _uidA);
        await s.cancel();
      },
    );

    test('a sign-in of another user in another tab is still followed', () async {
      await signOutIsRefused();
      store.writeElsewhere(_key, _sessionOf(_uidB));
      await _settle();
      expect(auth.uid, _uidB);
      // The stored session is B's now: signing B out deletes it, and nothing of A is left.
      store.failDeletes = false;
      await auth.signOut();
      expect(store.values[_key], isNull);
    });

    test('a sign-out in another tab settles the owed delete: a fresh sign-in of the same user elsewhere is '
        'followed, not deleted', () async {
      await signOutIsRefused();
      // Another tab signs out, and its delete is accepted: the storage reports the change and is empty.
      store.writeElsewhere(_key, null);
      await _settle();
      expect(auth.currentUser, isNull);
      final int deletes = store.deletes;

      // The same user signs in afresh in another tab, while this tab's storage would still refuse a delete.
      store.writeElsewhere(
        _key,
        _sessionOf(_uidA, refreshToken: 'fresh-sign-in-of-a'),
      );
      await _settle();
      expect(auth.uid, _uidA);
      expect(auth.refreshToken, 'fresh-sign-in-of-a');
      expect(
        store.deletes,
        deletes,
        reason: 'no delete is owed, so none is tried',
      );
      expect(store.values[_key], contains('fresh-sign-in-of-a'));

      // Nothing is owed: a sign-out now is an ordinary one.
      store.failDeletes = false;
      await auth.signOut();
      expect(store.values[_key], isNull);
    });

    test(
      'after a sign-out in another tab, signOut here has nothing left to try',
      () async {
        await signOutIsRefused();
        store.writeElsewhere(_key, null);
        await _settle();
        final int deletes = store.deletes;
        // The storage still refuses deletes; nothing is owed, so signOut with nobody signed in does not ask it.
        await auth.signOut();
        expect(store.deletes, deletes);
      },
    );

    test(
      'an owed delete of a user not known is settled by a sign-out in another tab too',
      () async {
        store.values[_key] = _sessionOf(_uidB);
        store.failReads = true;
        await expectLater(auth.restore(), _throwsRefused);
        store.failReads = false;
        store.failDeletes = true;
        await expectLater(auth.signOut(), _throwsRefused);

        store.writeElsewhere(_key, null);
        await _settle();
        final int deletes = store.deletes;
        store.writeElsewhere(
          _key,
          _sessionOf(_uidB, refreshToken: 'fresh-sign-in-of-b'),
        );
        await _settle();
        expect(auth.uid, _uidB);
        expect(store.deletes, deletes);
      },
    );

    test(
      'a sign-out in another tab reported before the delete here has failed does not settle it',
      () async {
        await auth.signInWithEmailAndPassword(email: 'a@x.com', password: 'pw');
        store.failDeletes = true;
        final Completer<void> release = store.holdDeletes = Completer<void>();
        final Future<void> thrown = expectLater(auth.signOut(), _throwsRefused);
        await store.deleteArrived.future;
        // While the delete of this tab is inside the storage, another tab signs out. The read of that change waits
        // for the delete, which then fails: no change was reported after the failure, so the entry is kept. (A
        // storage that answers from memory after a failed write shows "nothing" in the same order of events while
        // it still holds the session; that case runs with the real FallbackStorage in firebase_auth_dart_platform.)
        store.writeElsewhere(_key, null);
        await _settle();
        store.holdDeletes = null;
        release.complete();
        await thrown;
        await _settle();
        expect(auth.currentUser, isNull);

        // Still owed: a session of that user stored elsewhere is not taken over, and the delete is tried again.
        final int deletes = store.deletes;
        store.writeElsewhere(
          _key,
          _sessionOf(_uidA, refreshToken: 'fresh-sign-in-of-a'),
        );
        await _settle();
        expect(auth.currentUser, isNull);
        expect(store.deletes, deletes + 1);
        store.failDeletes = false;
        await auth.signOut();
        expect(store.values[_key], isNull);
      },
    );

    test(
      'an owed delete of a user not known (after a restore that could not read) skips any stored '
      'session',
      () async {
        // The storage holds a session this instance could not read; the sign-out that follows deletes it unseen.
        store.values[_key] = _sessionOf(_uidB);
        store.failReads = true;
        await expectLater(auth.restore(), _throwsRefused);
        store.failReads = false;
        store.failDeletes = true;
        await expectLater(auth.signOut(), _throwsRefused);
        expect(auth.currentUser, isNull);

        store.writeElsewhere(_key, _sessionOf(_uidB));
        await _settle();
        expect(
          auth.currentUser,
          isNull,
          reason: 'the delete is owed, whoever the storage held',
        );

        store.failDeletes = false;
        store.writeElsewhere(_key, _sessionOf(_uidB));
        await _settle();
        expect(auth.currentUser, isNull);
        expect(store.values[_key], isNull);
      },
    );

    test('once another tab has stored another user over the owed session, a fresh sign-in of the first user '
        'in another tab is followed', () async {
      await signOutIsRefused();
      // Still owed: the session left behind is not taken back.
      store.writeElsewhere(_key, _sessionOf(_uidA));
      await _settle();
      expect(auth.currentUser, isNull);

      // Another tab signs in B: the storage holds B, and A's session is gone from it.
      store.writeElsewhere(_key, _sessionOf(_uidB));
      await _settle();
      expect(auth.uid, _uidB);

      // A signs in afresh in another tab: followed, like any sign-in elsewhere.
      store.writeElsewhere(
        _key,
        _sessionOf(_uidA, refreshToken: 'fresh-sign-in-of-a'),
      );
      await _settle();
      expect(auth.uid, _uidA);
      expect(auth.refreshToken, 'fresh-sign-in-of-a');

      // Nothing is owed: a sign-out now is an ordinary one.
      store.failDeletes = false;
      await auth.signOut();
      expect(store.values[_key], isNull);
    });

    test(
      'ACCEPTED: after another user replaced the owed session, a tab still on the first user that writes '
      'its old session back is followed (the last writer wins in a shared storage)',
      () async {
        await signOutIsRefused();
        final String left = store.values[_key]!;
        store.writeElsewhere(_key, _sessionOf(_uidB));
        await _settle();
        expect(auth.uid, _uidB);

        // A tab that read the storage before B was stored writes the session of the refused sign-out back.
        store.writeElsewhere(_key, left);
        await _settle();
        expect(
          auth.uid,
          _uidA,
          reason:
              'not owed any more; staying on B while the storage holds A is no safer',
        );
      },
    );

    test(
      'the same after the other user signed out again elsewhere, with nobody signed in here',
      () async {
        await signOutIsRefused();
        store.writeElsewhere(_key, _sessionOf(_uidB));
        await _settle();
        expect(auth.uid, _uidB);
        store.writeElsewhere(_key, null);
        await _settle();
        expect(auth.currentUser, isNull);
        final int deletes = store.deletes;

        store.writeElsewhere(
          _key,
          _sessionOf(_uidA, refreshToken: 'fresh-sign-in-of-a'),
        );
        await _settle();
        expect(auth.uid, _uidA);
        expect(
          store.deletes,
          deletes,
          reason: 'no delete is owed, so none is tried',
        );
      },
    );

    test(
      'while a user whose write failed is signed in, the owed session does not replace it',
      () async {
        await signOutIsRefused();
        store.failWrites = true;
        // The client alone rethrows a failed write; the user is signed in in memory.
        await expectLater(
          auth.signInWithEmailAndPassword(email: 'b@x.com', password: 'pw'),
          throwsNotSaved(isA<_Refused>()),
        );
        expect(auth.uid, _uidB);
        store.writeElsewhere(_key, _sessionOf(_uidA));
        await _settle();
        expect(auth.uid, _uidB);
      },
    );
  });

  group('two signOut calls at once, with a storage that refuses the delete', () {
    late _Store store;
    late FirebaseAuth auth;

    setUp(() async {
      store = _Store();
      auth = backend.create(storage: store);
      await auth.signInWithEmailAndPassword(email: 'a@x.com', password: 'pw');
    });

    tearDown(() => auth.dispose());

    Future<void> retryDeletes() async {
      expect(auth.currentUser, isNull);
      expect(store.values[_key], contains(_uidA), reason: 'the delete failed');
      store.failDeletes = false;
      await auth.signOut();
      expect(store.values[_key], isNull);
    }

    test('issued together: both throw the error of the storage', () async {
      store.failDeletes = true;
      final Future<void> first = auth.signOut();
      final Future<void> second = auth.signOut();
      await Future.wait(<Future<void>>[
        expectLater(first, _throwsRefused),
        expectLater(second, _throwsRefused),
      ]);
      await retryDeletes();
    });

    test(
      'the second is issued while the delete of the first is in the storage: both throw',
      () async {
        store.failDeletes = true;
        final Completer<void> release = store.holdDeletes = Completer<void>();
        final Future<void> first = auth.signOut();
        await store.deleteArrived.future;
        expect(auth.currentUser, isNull);
        final Future<void> second = auth.signOut();
        await _settle();
        store.holdDeletes = null;
        release.complete();
        await Future.wait(<Future<void>>[
          expectLater(first, _throwsRefused),
          expectLater(second, _throwsRefused),
        ]);
        expect(
          store.deletes,
          2,
          reason: 'the second call tried the delete again, once',
        );
        await retryDeletes();
      },
    );

    test(
      'the storage recovers before the second tries again: the first throws, the second has deleted',
      () async {
        store.failDeletes = true;
        final Completer<void> release = store.holdDeletes = Completer<void>();
        final Future<void> first = auth.signOut();
        await store.deleteArrived.future;
        final Future<void> second = auth.signOut();
        await _settle();
        // The second delete is held too, until the storage works again.
        final Completer<void> releaseSecond = store.holdDeletes =
            Completer<void>();
        release.complete();
        await expectLater(first, _throwsRefused);
        store.failDeletes = false;
        store.holdDeletes = null;
        releaseSecond.complete();
        await second;
        expect(
          store.values[_key],
          isNull,
          reason: 'done is only said once the session is deleted',
        );
        expect(store.deletes, 2);
      },
    );

    test(
      'control: with a storage that deletes, both complete and one delete is made',
      () async {
        await Future.wait(<Future<void>>[auth.signOut(), auth.signOut()]);
        expect(auth.currentUser, isNull);
        expect(store.values[_key], isNull);
        expect(store.deletes, 1);
      },
    );
  });

  group('a sign-out the backend forced, with a storage that refuses the delete', () {
    late _Store store;
    late FirebaseAuth auth;

    setUp(() {
      store = _Store();
      auth = backend.create(storage: store);
    });

    tearDown(() => auth.dispose());

    Future<void> owedIsRetried() async {
      expect(auth.currentUser, isNull);
      expect(store.values[_key], isNotNull, reason: 'the delete failed');
      // Owed: restore loads nothing while the delete fails, and signOut tries it again.
      await expectLater(auth.restore(), _throwsRefused);
      expect(auth.currentUser, isNull);
      store.failDeletes = false;
      await auth.signOut();
      expect(store.values[_key], isNull);
    }

    for (final String message in <String>[
      'TOKEN_EXPIRED',
      'USER_DISABLED',
      'USER_NOT_FOUND',
    ]) {
      test(
        'a refresh the backend rejects with $message throws the error of the backend',
        () async {
          await auth.signInAnonymously();
          final List<String> tokens = <String>[];
          auth.onTokenChanged.listen(
            (AuthTokenChange c) => tokens.add(c.token),
          );
          backend.on('token', (_) => errorResponse(message));
          store.failDeletes = true;
          await expectLater(
            auth.getAccessToken(forceRefresh: true),
            throwsAuth(
              message == 'USER_DISABLED'
                  ? 'user-disabled'
                  : 'user-token-expired',
            ),
          );
          expect(tokens, <String>['']);
          await owedIsRetried();
        },
      );
    }

    test('an operation of a disabled user throws user-disabled', () async {
      await auth.signInAnonymously();
      backend.on('accounts:lookup', (_) => errorResponse('USER_DISABLED'));
      store.failDeletes = true;
      await expectLater(auth.reload(), throwsAuth('user-disabled'));
      await owedIsRetried();
    });

    test('control: signOut itself throws the error of the storage', () async {
      await auth.signInAnonymously();
      store.failDeletes = true;
      await expectLater(auth.signOut(), _throwsRefused);
      await owedIsRetried();
    });

    test(
      'deleteCurrentUser throws the error of the storage, after the account is deleted',
      () async {
        await auth.signInAnonymously();
        backend.on('accounts:delete', (_) => jsonResponse(<String, Object?>{}));
        store.failDeletes = true;
        await expectLater(auth.deleteCurrentUser(), _throwsRefused);
        expect(backend.methods, contains('accounts:delete'));
        await owedIsRetried();
      },
    );
  });
}
