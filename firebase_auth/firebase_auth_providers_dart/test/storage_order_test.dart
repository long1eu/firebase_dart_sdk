// The order of the storage calls: a write, a delete or a move that is under way when the instance is disposed, when
// the user signs out or in, or when the storage changes, must not delete the next user's session or leave an earlier
// user stored in place of a later one. The calls of all instances on one storage key run one after the other.
//
// The stores below do NOT order their calls (a held call lands when released, after the calls behind it): the first
// group shows that, so a test that passes here passes because of FirebaseUserAuth, not because of the store.

import 'dart:async';
import 'dart:io';

import 'package:firebase_app_dart/firebase_app_dart.dart' show GetTokenResult;
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:test/test.dart';

import 'fakes.dart';
import 'harness.dart';

const String key = 'firebase_auth_providers_dart:$apiKey';
const String uidA = 'anon-user';
const String uidB = 'uid-of-b@example.com';
const String uidC = 'uid-of-c@example.com';

/// A store whose calls can be held one by one, in the order they arrive (0, 1, ...). A held call does its work when
/// it is released, so calls behind it may land first.
class HeldStore implements AuthStorage {
  final Map<String, String> values = <String, String>{};

  /// The calls, as they arrive: `read`, `write <uid>` or `delete`.
  final List<String> calls = <String>[];

  final Map<int, Completer<void>> _holds = <int, Completer<void>>{};
  final Map<int, Completer<void>> _entered = <int, Completer<void>>{};

  /// A write (also a delete) that stores its value, then throws: it may have landed, the caller cannot tell.
  bool landThenFail = false;

  /// Every write (also a delete) throws without storing anything.
  bool failWrites = false;

  /// Every delete throws without deleting anything; a write of a session is stored.
  bool failDeletes = false;

  /// Holds the next call; returns the release.
  Completer<void> holdNext() => hold(calls.length);

  /// Holds call number [n].
  Completer<void> hold(int n) {
    _entered[n] = Completer<void>();
    return _holds[n] = Completer<void>();
  }

  /// Completes when the held call [n] has arrived.
  Future<void> entered(int n) => _entered[n]!.future;

  /// The number of the last held call.
  int get lastHeld => _holds.keys.reduce((int a, int b) => a > b ? a : b);

  Future<void> _wait(int n) async {
    final Completer<void>? hold = _holds[n];
    if (hold != null) {
      _entered[n]!.complete();
      await hold.future;
    }
  }

  @override
  Future<String?> read(String key) async {
    final int n = calls.length;
    calls.add('read');
    await _wait(n);
    return values[key];
  }

  @override
  Future<void> write(String key, String? value) async {
    final int n = calls.length;
    calls.add(value == null ? 'delete' : 'write ${_uidIn(value)}');
    await _wait(n);
    if (failWrites || (failDeletes && value == null)) {
      throw StateError('the store refused the write');
    }
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
    if (landThenFail) {
      throw StateError('the store failed after the write');
    }
  }

  /// The uid of the session stored under [key], or null.
  String? get storedUid {
    final String? value = values[key];
    return value == null ? null : _uidIn(value);
  }

  static String _uidIn(String value) => value.contains(uidB)
      ? uidB
      : value.contains(uidC)
      ? uidC
      : value.contains(uidA)
      ? uidA
      : '?';
}

/// [HeldStore] as the storage of one tab of a browser: it reports what the other tabs store.
class TabStore extends HeldStore implements ObservableAuthStorage {
  final StreamController<String> _changes = StreamController<String>.broadcast(
    sync: true,
  );

  /// Another tab signed out: the session is gone, and this tab is told.
  void signedOutElsewhere() {
    values.remove(key);
    _changes.add(key);
  }

  @override
  Stream<void> changes(String key) =>
      _changes.stream.where((String changed) => changed == key);
}

/// A wrapper with no state of its own, a new object for every instance, over one stored item: what
/// `firebase_auth_dart_platform`'s `forApp` builds (`FallbackStorage` around the storage of `storageFor`).
class Wrapper implements AuthStorage {
  Wrapper(this.inner);

  final AuthStorage inner;

  @override
  FutureOr<String?> read(String key) => inner.read(key);

  @override
  FutureOr<void> write(String key, String? value) => inner.write(key, value);
}

/// Lets [future] fail without an unhandled error; returns it.
Future<T> quiet<T>(Future<T> future) {
  future.ignore();
  return future;
}

Future<void> settle(Iterable<Future<Object?>> futures) => Future.wait(
  futures.map((Future<Object?> f) => f.then((_) {}, onError: (Object _) {})),
);

void main() {
  late FakeBackend backend;
  late HeldStore store;
  final List<FirebaseUserAuth> instances = <FirebaseUserAuth>[];

  setUp(() {
    backend = FakeBackend();
    store = HeldStore();
  });

  tearDown(() async {
    for (final FirebaseUserAuth auth in instances) {
      await auth.dispose();
    }
    instances.clear();
  });

  FirebaseUserAuth create(AuthStorage storage) {
    final FirebaseUserAuth auth = backend.create(storage: storage);
    instances.add(auth);
    return auth;
  }

  Future<UserCredential> signInB(FirebaseUserAuth auth) =>
      auth.signInWithEmailAndPassword(email: 'b@example.com', password: 'p');

  Future<UserCredential> signInC(FirebaseUserAuth auth) =>
      auth.signInWithEmailAndPassword(email: 'c@example.com', password: 'p');

  /// Lets everything that can run without the held call run.
  Future<void> turns() async {
    for (int i = 0; i < 10; i++) {
      await pump();
    }
  }

  Future<void> until(bool Function() test) async {
    for (int i = 0; i < 100 && !test(); i++) {
      await pump();
    }
    expect(test(), isTrue);
  }

  /// From now on a token refresh answers with a new refresh token, so that the client stores the session again
  /// (a refresh that keeps the refresh token writes nothing).
  void rotateRefreshTokens() {
    int serial = 0;
    backend.on('token', (Map<String, Object?> body) {
      final String uid = (body['refresh_token']! as String).split(':')[1];
      return jsonResponse(<String, Object?>{
        'id_token': idToken(
          uid,
          expires: backend.clock.now.add(const Duration(hours: 1)),
          tag: 'rotated${serial++}',
        ),
        'refresh_token': 'refresh:$uid:$serial',
        'expires_in': '3600',
        'user_id': uid,
      });
    });
  }

  /// A new instance over [storage], B signed in and stored, a token-refresh write of B held inside [store], and
  /// A signed in: the write of A waits its turn behind the held one. Returns the instance and the release.
  Future<(FirebaseUserAuth, Completer<void>)> writeOfAWaits([
    AuthStorage? storage,
  ]) async {
    final FirebaseUserAuth one = create(storage ?? store);
    await signInB(one);
    rotateRefreshTokens();
    final Completer<void> release = store.holdNext();
    unawaited(quiet(one.getAccessToken(forceRefresh: true)));
    await store.entered(store.lastHeld);
    unawaited(quiet(one.signInAnonymously()));
    await until(() => one.uid == uidA);
    expect(store.storedUid, uidB, reason: 'control: A is not stored yet');
    return (one, release);
  }

  group('control: the test store does not order its calls', () {
    test('a held write lands after a later one', () async {
      final Completer<void> release = store.holdNext();
      final Future<void> first = store.write(key, 'session of $uidA');
      await store.entered(0);
      await store.write(key, 'session of $uidB');
      expect(store.storedUid, uidB);
      release.complete();
      await first;
      expect(store.storedUid, uidA, reason: 'the earlier write landed last');
    });

    test('a held delete removes a later write', () async {
      store.values[key] = 'session of $uidA';
      final Completer<void> release = store.holdNext();
      final Future<void> delete = store.write(key, null);
      await store.entered(0);
      await store.write(key, 'session of $uidB');
      release.complete();
      await delete;
      expect(store.storedUid, isNull);
    });
  });

  group('a write in flight at dispose lands before the next instance', () {
    for (final bool wrapped in <bool>[false, true]) {
      final String through = wrapped
          ? 'through a new wrapper per instance'
          : 'on one storage object';
      AuthStorage storageFor() => wrapped ? Wrapper(store) : store;

      /// Disposes [one] while its held call is in flight, then lets a new instance restore and sign in B before
      /// the call is released; B must be the stored and current user.
      Future<void> nextInstanceSignsInB(
        FirebaseUserAuth one,
        Completer<void> release,
      ) async {
        await store.entered(store.lastHeld);
        await one.dispose();
        final FirebaseUserAuth two = create(storageFor());
        final Future<void> restoring = quiet(two.restore());
        final Future<UserCredential> signIn = quiet(signInB(two));
        await pump();
        release.complete();
        await settle(<Future<Object?>>[restoring]);
        await signIn;
        expect(two.uid, uidB);
        expect(store.storedUid, uidB);
        // A new start restores B.
        final FirebaseUserAuth three = create(storageFor());
        await three.restore();
        expect(three.uid, uidB);
      }

      test('the sign-in write of A, $through', () async {
        final FirebaseUserAuth one = create(storageFor());
        final Completer<void> release = store.holdNext();
        final Future<UserCredential> signIn = quiet(one.signInAnonymously());
        await nextInstanceSignsInB(one, release);
        await settle(<Future<Object?>>[signIn]);
        // Control: the held call was A's write, and it did land (before B's).
        expect(
          store.calls,
          containsAllInOrder(<String>['write $uidA', 'write $uidB']),
        );
      });

      test('the sign-out delete of A, $through', () async {
        final FirebaseUserAuth one = create(storageFor());
        await one.signInAnonymously();
        final Completer<void> release = store.holdNext();
        final Future<void> signOut = quiet(one.signOut());
        await nextInstanceSignsInB(one, release);
        await settle(<Future<Object?>>[signOut]);
        expect(
          store.calls,
          containsAllInOrder(<String>['write $uidA', 'delete', 'write $uidB']),
        );
      });

      test('the refresh write of A (a new refresh token), $through', () async {
        backend.on(
          'token',
          (Map<String, Object?> body) => jsonResponse(<String, Object?>{
            'id_token': idToken(
              uidA,
              expires: backend.clock.now.add(const Duration(hours: 1)),
            ),
            'refresh_token': 'refresh:$uidA:2',
            'expires_in': '3600',
          }),
        );
        final FirebaseUserAuth one = create(storageFor());
        await one.signInAnonymously();
        final Completer<void> release = store.holdNext();
        final Future<GetTokenResult> refresh = quiet(
          one.getAccessToken(forceRefresh: true),
        );
        await nextInstanceSignsInB(one, release);
        await settle(<Future<Object?>>[refresh]);
        expect(
          store.calls.where((String c) => c == 'write $uidA'),
          hasLength(2),
          reason: 'control: the refresh wrote A',
        );
      });
    }
  });

  group('setStorage under way at dispose', () {
    /// [one] moves from [store] to a memory storage; the call [hold] of [store]'s or the target's calls is held,
    /// [one] is disposed, a new instance over [store] signs in B, and the call is released.
    Future<void> run({
      required bool restoreFirst,
      required bool holdTarget,
    }) async {
      final FirebaseUserAuth first = create(store);
      await first.signInAnonymously();
      await first.dispose();

      final HeldStore target = HeldStore();
      final FirebaseUserAuth one = create(Wrapper(store));
      final Completer<void> release;
      final Future<void> moving;
      if (restoreFirst) {
        // Held at the read of the restore, which setStorage waits for.
        release = store.holdNext();
        unawaited(quiet(one.restore()));
        moving = quiet(one.setStorage(target));
        await store.entered(store.lastHeld);
      } else {
        await one.restore();
        expect(one.uid, uidA);
        if (holdTarget) {
          release = target.holdNext();
          moving = quiet(one.setStorage(target));
          await target.entered(target.lastHeld);
        } else {
          // Held at the delete from the old storage, after the switch.
          release = store.hold(store.calls.length);
          moving = quiet(one.setStorage(target));
          await store.entered(store.lastHeld);
        }
      }
      await one.dispose();
      final FirebaseUserAuth two = create(Wrapper(store));
      final Future<void> restoring = quiet(two.restore());
      final Future<UserCredential> signIn = quiet(signInB(two));
      await pump();
      release.complete();
      await settle(<Future<Object?>>[moving, restoring]);
      await signIn;
      expect(store.storedUid, uidB, reason: 'the next user is not deleted');
      final FirebaseUserAuth three = create(store);
      await three.restore();
      expect(three.uid, uidB);
      if (holdTarget || restoreFirst) {
        await expectLater(
          moving,
          throwsA(isA<FirebaseUserAuthDisposedError>()),
        );
        expect(
          store.calls.where((String c) => c == 'delete'),
          isEmpty,
          reason: 'nothing is deleted from the old storage after dispose',
        );
      } else {
        // Control: the delete was issued before dispose and did run, before B's write.
        expect(
          store.calls,
          containsAllInOrder(<String>['delete', 'write $uidB']),
        );
      }
    }

    test(
      'held at the restore it waits for',
      () => run(restoreFirst: true, holdTarget: false),
    );
    test(
      'held at the write to the new storage',
      () => run(restoreFirst: false, holdTarget: true),
    );
    test(
      'held at the delete from the old storage',
      () => run(restoreFirst: false, holdTarget: false),
    );
  });

  group('restore in flight', () {
    Future<FirebaseUserAuth> storedA() async {
      final FirebaseUserAuth first = create(store);
      await first.signInAnonymously();
      await first.dispose();
      return create(store);
    }

    test('control: without a sign-out the held restore loads A', () async {
      final FirebaseUserAuth two = await storedA();
      final Completer<void> release = store.holdNext();
      final Future<void> restoring = two.restore();
      await store.entered(store.lastHeld);
      expect(two.uid, isNull);
      release.complete();
      await restoring;
      expect(two.uid, uidA);
    });

    test('a sign-out during the restore signs A out and deletes it', () async {
      final FirebaseUserAuth two = await storedA();
      final List<String?> states = <String?>[];
      two.authStateChanges().listen((AuthUser? u) => states.add(u?.uid));
      final Completer<void> release = store.holdNext();
      final Future<void> restoring = quiet(two.restore());
      await store.entered(store.lastHeld);
      final Future<void> signOut = two.signOut();
      await pump();
      release.complete();
      await settle(<Future<Object?>>[restoring]);
      await signOut;
      await pump();
      expect(two.uid, isNull);
      expect(store.storedUid, isNull);
      expect(states.last, isNull);
      // A later restore finds nothing.
      await two.restore();
      expect(two.uid, isNull);
    });

    test('a sign-in during the restore wins; A is never loaded', () async {
      final FirebaseUserAuth two = await storedA();
      final List<String?> states = <String?>[];
      two.authStateChanges().listen((AuthUser? u) => states.add(u?.uid));
      final Completer<void> release = store.holdNext();
      final Future<void> restoring = quiet(two.restore());
      await store.entered(store.lastHeld);
      final Future<UserCredential> signIn = signInB(two);
      await pump();
      release.complete();
      await settle(<Future<Object?>>[restoring]);
      await signIn;
      await pump();
      expect(two.uid, uidB);
      expect(store.storedUid, uidB);
      expect(states, isNot(contains(uidA)));
    });
  });

  group('two live instances on one storage', () {
    test('a sign-out of A leaves the session B signed in since', () async {
      final FirebaseUserAuth one = create(store);
      await one.signInAnonymously();
      final FirebaseUserAuth two = create(store);
      await signInB(two);
      await one.signOut();
      expect(store.storedUid, uidB);
    });

    test('control: a sign-out of the stored user deletes it', () async {
      final FirebaseUserAuth one = create(store);
      final FirebaseUserAuth two = create(store);
      await signInB(two);
      await one.signInAnonymously();
      await one.signOut();
      expect(store.storedUid, isNull);
    });

    test(
      'after a write of B that failed (and landed), a sign-out of A deletes',
      () async {
        final FirebaseUserAuth one = create(store);
        await one.signInAnonymously();
        final FirebaseUserAuth two = create(store);
        store.landThenFail = true;
        await expectLater(signInB(two), throwsStateError);
        store.landThenFail = false;
        // Control: B's session did land.
        expect(store.storedUid, uidB);
        await one.signOut();
        expect(store.storedUid, isNull, reason: 'unknown counts as mine');
      },
    );
  });

  group('a failed write, then signOut', () {
    test('a sign-in write that failed after landing is deleted', () async {
      final FirebaseUserAuth auth = create(store);
      store.landThenFail = true;
      await expectLater(signInB(auth), throwsStateError);
      store.landThenFail = false;
      expect(store.storedUid, uidB, reason: 'control: it landed');
      expect(auth.uid, uidB);
      await auth.signOut();
      expect(store.storedUid, isNull);
    });

    test('a failed sign-out is owed: signOut again tries again', () async {
      final FirebaseUserAuth auth = create(store);
      await auth.signInAnonymously();
      store.failWrites = true;
      await expectLater(auth.signOut(), throwsStateError);
      expect(auth.uid, isNull);
      expect(store.storedUid, uidA);
      // Nobody is signed in, and the delete still fails: it throws again.
      await expectLater(auth.signOut(), throwsStateError);
      expect(store.storedUid, uidA);
      store.failWrites = false;
      await auth.signOut();
      expect(store.storedUid, isNull);
      // Settled: a further sign-out writes nothing.
      final int calls = store.calls.length;
      await auth.signOut();
      expect(store.calls, hasLength(calls));
    });
  });

  group('an owed delete, then a write', () {
    Future<FirebaseUserAuth> owedDeleteOfA() async {
      final FirebaseUserAuth auth = create(store);
      await auth.signInAnonymously();
      store.failWrites = true;
      await expectLater(auth.signOut(), throwsStateError);
      store.failWrites = false;
      return auth;
    }

    test('control: restore() makes the owed delete', () async {
      final FirebaseUserAuth auth = await owedDeleteOfA();
      await auth.restore();
      expect(store.storedUid, isNull);
      expect(auth.uid, isNull);
    });

    test('a stored sign-in of B cancels it: restore keeps B', () async {
      final FirebaseUserAuth auth = await owedDeleteOfA();
      await signInB(auth);
      await auth.restore();
      expect(store.storedUid, uidB);
      expect(auth.uid, uidB);
    });

    test('a stored sign-in of B cancels it: setStorage keeps B', () async {
      final FirebaseUserAuth auth = await owedDeleteOfA();
      await signInB(auth);
      final HeldStore other = HeldStore();
      await auth.setStorage(other);
      expect(other.storedUid, uidB);
      expect(store.storedUid, isNull, reason: 'moved: deleted by the move');
      await auth.setStorage(store);
      expect(store.storedUid, uidB);
      expect(other.storedUid, isNull);
    });

    test('a failed delete of the old storage is owed past the move', () async {
      final FirebaseUserAuth auth = create(store);
      await auth.signInAnonymously();
      final InMemoryAuthStorage memory = InMemoryAuthStorage();
      store.failWrites = true;
      await expectLater(auth.setStorage(memory), throwsStateError);
      expect(store.storedUid, uidA);
      store.failWrites = false;
      // The storage in use is memory now; the delete is still owed and retried.
      await auth.setStorage(memory);
      expect(store.storedUid, isNull);
    });
  });

  group('setStorage with a concurrent sign-in', () {
    test(
      'held at the write to the new storage: nothing stays on disk',
      () async {
        final FirebaseUserAuth auth = create(store);
        await auth.signInAnonymously();
        final HeldStore memory = HeldStore();
        final Completer<void> release = memory.holdNext();
        final Future<void> moving = auth.setStorage(memory);
        await memory.entered(0);
        final Future<UserCredential> signIn = signInB(auth);
        await pump();
        release.complete();
        await moving;
        await signIn;
        expect(auth.uid, uidB);
        expect(memory.storedUid, uidB);
        expect(store.storedUid, isNull, reason: 'B is not left on disk');
      },
    );

    test('held at the sign-in write to the old storage', () async {
      final FirebaseUserAuth auth = create(store);
      await auth.signInAnonymously();
      final Completer<void> release = store.holdNext();
      final Future<UserCredential> signIn = signInB(auth);
      await store.entered(store.lastHeld);
      final HeldStore memory = HeldStore();
      final Future<void> moving = auth.setStorage(memory);
      await pump();
      release.complete();
      await signIn;
      await moving;
      expect(memory.storedUid, uidB);
      expect(store.storedUid, isNull, reason: 'B is not left on disk');
      // Control: B was written to the old storage first, then deleted.
      expect(
        store.calls,
        containsAllInOrder(<String>['write $uidB', 'delete']),
      );
    });

    test('held at the delete from the old storage', () async {
      final FirebaseUserAuth auth = create(store);
      await auth.signInAnonymously();
      final HeldStore memory = HeldStore();
      final Completer<void> release = store.hold(store.calls.length);
      final Future<void> moving = auth.setStorage(memory);
      await store.entered(store.lastHeld);
      final Future<UserCredential> signIn = signInB(auth);
      await pump();
      release.complete();
      await moving;
      await signIn;
      expect(memory.storedUid, uidB);
      expect(store.storedUid, isNull);
    });
  });

  // design_auth_own_write_signout_2026-12-06.md. A sign-in replaces whatever the storage holds; when a sign-out
  // of the same instance is issued before that write has its turn, the write is dropped, and the delete of the
  // sign-out takes its place: it deletes whatever the storage holds, unless another instance read or wrote the
  // storage in between.
  group('a sign-out that overtakes a write of this instance', () {
    test(
      'P1: signOut before the write of the sign-in has its turn deletes the earlier session',
      () async {
        final (FirebaseUserAuth one, Completer<void> release) =
            await writeOfAWaits();
        final Future<void> out = one.signOut();
        await turns();
        expect(store.calls.last, 'write $uidB', reason: 'the delete waits');
        release.complete();
        await out;
        await turns();
        expect(one.uid, isNull);
        expect(store.storedUid, isNull);
        expect(store.calls.last, 'delete');
        expect(store.calls, isNot(contains('write $uidA')));
        final FirebaseUserAuth next = create(store);
        await next.restore();
        expect(next.uid, isNull, reason: 'a new start restores nobody');
      },
    );

    test(
      'P1, control: the same calls when the write of the sign-in had its turn first',
      () async {
        final (FirebaseUserAuth one, Completer<void> release) =
            await writeOfAWaits();
        release.complete();
        await until(() => store.storedUid == uidA);
        await one.signOut();
        expect(store.storedUid, isNull);
        expect(store.calls.last, 'delete');
      },
    );

    test('P1 through a new wrapper per instance', () async {
      final (FirebaseUserAuth one, Completer<void> release) =
          await writeOfAWaits(Wrapper(store));
      final Future<void> out = one.signOut();
      await turns();
      release.complete();
      await out;
      expect(store.storedUid, isNull);
      expect(store.calls.last, 'delete');
    });

    test('P1 through deleteCurrentUser', () async {
      final (FirebaseUserAuth one, Completer<void> release) =
          await writeOfAWaits();
      final Future<void> deleted = one.deleteCurrentUser();
      await turns();
      release.complete();
      await deleted;
      expect(backend.methods, contains('accounts:delete'));
      expect(one.uid, isNull);
      expect(store.storedUid, isNull);
      expect(store.calls.last, 'delete');
    });

    test(
      'P1 with the delete refused: signOut throws, the delete is owed, and the next signOut '
      'deletes',
      () async {
        final (FirebaseUserAuth one, Completer<void> release) =
            await writeOfAWaits();
        store.failDeletes = true;
        final Future<void> out = one.signOut();
        final Future<void> thrown = expectLater(out, throwsStateError);
        await turns();
        release.complete();
        await thrown;
        expect(one.uid, isNull);
        expect(store.storedUid, uidB, reason: 'control: the store kept it');
        expect(store.calls.last, 'delete');

        store.failDeletes = false;
        await one.signOut();
        expect(store.storedUid, isNull);
      },
    );

    test(
      'B1: dispose() after signOut has issued its delete: the delete still goes ahead',
      () async {
        final (FirebaseUserAuth one, Completer<void> release) =
            await writeOfAWaits();
        final Future<void> out = one.signOut();
        await turns();
        await one.dispose();
        release.complete();
        await out;
        await turns();
        expect(store.storedUid, isNull);
        expect(store.calls.last, 'delete');
      },
    );

    test(
      'B1, control: dispose() with no signOut behind the waiting write keeps the stored session',
      () async {
        final (FirebaseUserAuth one, Completer<void> release) =
            await writeOfAWaits();
        await one.dispose();
        release.complete();
        await turns();
        expect(store.calls, isNot(contains('delete')));
        expect(store.calls, isNot(contains('write $uidA')));
        final FirebaseUserAuth next = create(store);
        await next.restore();
        expect(next.uid, uidB, reason: 'as dispose documents');
      },
    );

    test(
      'B1, control: a write dropped for dispose() alone does not make the sign-out of another instance '
      'delete a session that is not its own',
      () async {
        final FirebaseUserAuth two = create(store);
        await two.signInAnonymously();
        final FirebaseUserAuth zero = create(store);
        await signInB(zero);
        // Held: the read of a restore, which tells the lane that the store holds B.
        final FirebaseUserAuth three = create(store);
        final Completer<void> release = store.holdNext();
        final Future<void> restoring = quiet(three.restore());
        await store.entered(store.lastHeld);
        final FirebaseUserAuth one = create(store);
        unawaited(quiet(signInC(one)));
        await until(() => one.uid == uidC);
        await one.dispose();
        final Future<void> out = two.signOut();
        await turns();
        release.complete();
        await out;
        await settle(<Future<Object?>>[restoring]);
        expect(store.calls, isNot(contains('write $uidC')));
        expect(store.calls, isNot(contains('delete')));
        expect(store.storedUid, uidB);
      },
    );

    for (final bool raced in <bool>[true, false]) {
      test(
        'Q1: the write of B is in the store at dispose(); the next instance signs A in and out '
        '${raced ? 'before the write of A has its turn' : 'after it (control)'}',
        () async {
          final FirebaseUserAuth one = create(store);
          final Completer<void> release = store.holdNext();
          final Future<UserCredential> first = quiet(signInB(one));
          await store.entered(store.lastHeld);
          await one.dispose();
          final FirebaseUserAuth two = create(store);
          unawaited(quiet(two.signInAnonymously()));
          await until(() => two.uid == uidA);
          if (!raced) {
            release.complete();
            await until(() => store.storedUid == uidA);
          }
          final Future<void> out = two.signOut();
          await turns();
          if (raced) {
            release.complete();
          }
          await out;
          await settle(<Future<Object?>>[first]);
          expect(store.storedUid, isNull);
          expect(store.calls.last, 'delete');
          expect(store.calls.contains('write $uidA'), !raced);
        },
      );
    }

    test(
      'Q2: a sign-in of another instance issued between the dropped write and the delete '
      'stays stored',
      () async {
        final FirebaseUserAuth zero = create(store);
        final FirebaseUserAuth one = create(store);
        final FirebaseUserAuth two = create(store);
        final Completer<void> release = store.holdNext();
        unawaited(quiet(zero.signInAnonymously()));
        await store.entered(store.lastHeld);
        unawaited(quiet(one.signInAnonymously()));
        await until(() => one.uid == uidA);
        unawaited(quiet(signInB(two)));
        await until(() => two.uid == uidB);
        final Future<void> out = one.signOut();
        await turns();
        release.complete();
        await out;
        await turns();
        expect(store.storedUid, uidB);
        expect(store.calls, isNot(contains('delete')));
        expect(two.uid, uidB);
      },
    );

    // The case the review calls T3. On a storage without change reports the other instance stays signed in and
    // its next token refresh stores its session again.
    test(
      'ACCEPTED: a session another live instance signed in before the overtaken write (lane order) is '
      'deleted',
      () async {
        final FirebaseUserAuth one = create(store);
        final FirebaseUserAuth two = create(store);
        await signInB(one);
        rotateRefreshTokens();
        final Completer<void> release = store.holdNext();
        unawaited(quiet(one.getAccessToken(forceRefresh: true)));
        await store.entered(store.lastHeld);
        unawaited(quiet(signInC(two)));
        await until(() => two.uid == uidC);
        unawaited(quiet(one.signInAnonymously()));
        await until(() => one.uid == uidA);
        final Future<void> out = one.signOut();
        await turns();
        release.complete();
        await out;
        await turns();
        expect(store.calls, <String>[
          'write $uidB',
          'write $uidB',
          'write $uidC',
          'delete',
        ]);
        expect(store.storedUid, isNull, reason: 'accepted: fail closed');
        expect(two.uid, uidC, reason: 'still signed in, in memory');
        await two.getAccessToken(forceRefresh: true);
        expect(
          store.storedUid,
          uidC,
          reason: 'its next refresh stores it again',
        );
      },
    );

    // The case the review calls T4: that instance is live and holds that session, so its write lands, and the
    // delete leaves it. No session of the instance that signed out stays.
    test(
      'a token refresh of another instance between the dropped write and the delete lands, and the '
      'delete leaves it',
      () async {
        final FirebaseUserAuth one = create(store);
        final FirebaseUserAuth two = create(store);
        await signInC(two);
        await signInB(one);
        rotateRefreshTokens();
        final Completer<void> release = store.holdNext();
        unawaited(quiet(one.getAccessToken(forceRefresh: true)));
        await store.entered(store.lastHeld);
        unawaited(quiet(one.signInAnonymously()));
        await until(() => one.uid == uidA);
        final String? before = two.refreshToken;
        unawaited(quiet(two.getAccessToken(forceRefresh: true)));
        await until(() => two.refreshToken != before);
        final Future<void> out = one.signOut();
        await turns();
        release.complete();
        await out;
        await turns();
        expect(store.storedUid, uidC);
        expect(store.calls, isNot(contains('delete')));
        expect(two.uid, uidC);
      },
    );

    test(
      'Q4: an overtaken token-refresh write does not make the sign-out delete the session of another '
      'instance',
      () async {
        rotateRefreshTokens();
        final FirebaseUserAuth one = create(store);
        await one.signInAnonymously();
        final FirebaseUserAuth two = create(store);
        final Completer<void> release = store.holdNext();
        unawaited(quiet(signInB(two)));
        await store.entered(store.lastHeld);
        final String? before = one.refreshToken;
        unawaited(quiet(one.getAccessToken(forceRefresh: true)));
        await until(() => one.refreshToken != before);
        final Future<void> out = one.signOut();
        await turns();
        release.complete();
        await out;
        await turns();
        expect(store.storedUid, uidB);
        expect(store.calls, isNot(contains('delete')));
      },
    );
  });

  // A restore() called right after signOut() (not awaited) issues its read before the delete of the sign-out.
  group('a sign-out that overtakes the read of a restore', () {
    test(
      'F2: signOut, then restore in the same turn, with a slow read: nobody is loaded and nothing is '
      'written back',
      () async {
        final FirebaseUserAuth one = create(store);
        await one.signInAnonymously();
        final List<String?> states = <String?>[];
        one.authStateChanges().listen((AuthUser? u) => states.add(u?.uid));
        await pump();
        states.clear();
        final Completer<void> release = store.holdNext();
        final Future<void> out = one.signOut();
        final Future<void> restoring = quiet(one.restore());
        await turns();
        expect(store.calls.last, 'read', reason: 'control: the read is first');
        release.complete();
        await out;
        await settle(<Future<Object?>>[restoring]);
        await turns();
        expect(one.uid, isNull);
        expect(states, isNot(contains(uidA)));
        expect(store.calls, <String>['write $uidA', 'read', 'delete']);
        expect(store.storedUid, isNull);
      },
    );

    test(
      'F2: P1, then restore right after signOut: its read does not make the delete spare the earlier '
      'session',
      () async {
        final (FirebaseUserAuth one, Completer<void> release) =
            await writeOfAWaits();
        final Future<void> out = one.signOut();
        final Future<void> restoring = quiet(one.restore());
        await turns();
        release.complete();
        await out;
        await settle(<Future<Object?>>[restoring]);
        await turns();
        expect(one.uid, isNull);
        expect(store.calls.sublist(store.calls.length - 2), <String>[
          'read',
          'delete',
        ]);
        expect(store.storedUid, isNull);
      },
    );

    // The overtaken read makes the lane forget what it knew, not only "does not teach it" (the code review's
    // X1). On main the storage kept B, and this instance loaded B.
    for (final bool awaited in <bool>[false, true]) {
      test(
        awaited
            ? 'control: with signOut awaited before restore, it stays'
            : 'ACCEPTED: signOut, then restore in the same turn, with a slow read, deletes a session '
                  'another live instance stored earlier',
        () async {
          final FirebaseUserAuth one = create(store);
          await one.signInAnonymously();
          final FirebaseUserAuth two = create(store);
          await signInB(two);
          if (awaited) {
            await one.signOut();
            await one.restore();
            expect(store.calls, <String>['write $uidA', 'write $uidB', 'read']);
            expect(store.storedUid, uidB);
            expect(one.uid, uidB, reason: 'restored, as on any start');
            return;
          }
          final Completer<void> release = store.holdNext();
          final Future<void> out = one.signOut();
          final Future<void> restoring = quiet(one.restore());
          await turns();
          release.complete();
          await out;
          await settle(<Future<Object?>>[restoring]);
          await turns();
          expect(store.calls, <String>[
            'write $uidA',
            'write $uidB',
            'read',
            'delete',
          ]);
          expect(store.storedUid, isNull, reason: 'accepted: fail closed');
          expect(one.uid, isNull);
          expect(two.uid, uidB, reason: 'still signed in, in memory');
        },
      );
    }

    test(
      'a sign-in that follows the signOut before the slow read returns: the read tells the lane what the '
      'storage holds, and the sign-in replaces it without a delete',
      () async {
        final FirebaseUserAuth one = create(store);
        await one.signInAnonymously();
        final FirebaseUserAuth two = create(store);
        await signInB(two);
        final Completer<void> release = store.holdNext();
        final Future<void> out = one.signOut();
        final Future<void> restoring = quiet(one.restore());
        await turns();
        expect(
          one.uid,
          isNull,
          reason: 'control: signed out before the sign-in',
        );
        unawaited(quiet(signInC(one)));
        await until(() => one.uid == uidC);
        expect(store.calls.last, 'read', reason: 'control: the read is held');
        release.complete();
        await out;
        await settle(<Future<Object?>>[restoring]);
        await turns();
        // The read was overtaken, but somebody is signed in again: it teaches the lane (B). The delete of the
        // sign-out of A then spares B, and the write of C replaces it.
        expect(store.calls, <String>[
          'write $uidA',
          'write $uidB',
          'read',
          'write $uidC',
        ]);
        expect(one.uid, uidC);
        expect(store.storedUid, uidC);

        await one.signOut();
        expect(store.calls.last, 'delete');
        expect(store.storedUid, isNull);
      },
    );

    test(
      'control: a restore read that no sign-out overtook still protects the session of another '
      'instance',
      () async {
        final FirebaseUserAuth one = create(store);
        await one.signInAnonymously();
        final FirebaseUserAuth two = create(store);
        await signInB(two);
        // The read of a third instance tells the lane that the store holds B.
        final FirebaseUserAuth three = create(store);
        await three.restore();
        expect(three.uid, uidB);
        await one.signOut();
        expect(store.storedUid, uidB);
      },
    );
  });

  // setPersistence(session) writes the session to the session storage; while that write is in the store another
  // tab signs out, this instance follows, and the move goes on as "a move of nobody": a delete of what it placed.
  group('a move (setStorage) during which the session goes away', () {
    late TabStore local;
    late HeldStore session;

    setUp(() {
      local = TabStore();
      session = HeldStore();
    });

    /// An instance with A signed in on [local], and its move to [session] held at the write to [session].
    Future<(FirebaseUserAuth, Future<void>, Completer<void>)> moveHeld() async {
      final FirebaseUserAuth one = backend.create(
        storage: local,
        sessionStorage: session,
      );
      instances.add(one);
      await one.signInAnonymously();
      final Completer<void> release = session.holdNext();
      final Future<void> moved = quiet(
        one.setPersistence(AuthPersistence.session),
      );
      await session.entered(session.lastHeld);
      return (one, moved, release);
    }

    test(
      'P2: another tab signs out during the move: the session storage is empty when setPersistence '
      'returns',
      () async {
        final (
          FirebaseUserAuth one,
          Future<void> moved,
          Completer<void> release,
        ) = await moveHeld();
        local.signedOutElsewhere();
        await turns();
        expect(one.uid, isNull, reason: 'control: this tab followed');
        release.complete();
        await moved;
        expect(session.calls, <String>['write $uidA', 'delete']);
        expect(session.storedUid, isNull);
        await one.signOut();
        expect(session.calls, hasLength(2), reason: 'nothing left to do');
      },
    );

    test(
      'Q5: and another instance signs B in on the session storage meanwhile: B stays',
      () async {
        final (
          FirebaseUserAuth one,
          Future<void> moved,
          Completer<void> release,
        ) = await moveHeld();
        local.signedOutElsewhere();
        await turns();
        expect(one.uid, isNull);
        final FirebaseUserAuth two = create(session);
        unawaited(quiet(signInB(two)));
        await until(() => two.uid == uidB);
        release.complete();
        await moved;
        await turns();
        await one.signOut();
        expect(session.storedUid, uidB);
        expect(session.calls, isNot(contains('delete')));
      },
    );

    // The lane knows a user, not an instance (the review's T5a).
    test(
      'ACCEPTED: another instance signs the same user in on the session storage meanwhile: the move of '
      'nobody deletes that copy',
      () async {
        final (
          FirebaseUserAuth one,
          Future<void> moved,
          Completer<void> release,
        ) = await moveHeld();
        local.signedOutElsewhere();
        await turns();
        expect(one.uid, isNull);
        final FirebaseUserAuth two = create(session);
        unawaited(quiet(two.signInAnonymously()));
        await until(() => two.uid == uidA);
        release.complete();
        await moved;
        await turns();
        expect(session.calls, <String>['write $uidA', 'write $uidA', 'delete']);
        expect(session.storedUid, isNull, reason: 'accepted: fail closed');
        expect(two.uid, uidA, reason: 'still signed in, in memory');
      },
    );

    test(
      'P2 with the delete refused: setPersistence throws, the delete is owed, and the next signOut '
      'deletes',
      () async {
        final (
          FirebaseUserAuth one,
          Future<void> moved,
          Completer<void> release,
        ) = await moveHeld();
        local.signedOutElsewhere();
        await turns();
        expect(one.uid, isNull);
        session.failDeletes = true;
        release.complete();
        await expectLater(moved, throwsStateError);
        expect(session.storedUid, uidA, reason: 'control: the store kept it');

        session.failDeletes = false;
        await one.signOut();
        expect(session.storedUid, isNull);
      },
    );

    test(
      'F1: a sign-in during the move whose write the new storage refuses: the session of the first pass '
      'is owed, and the next signOut deletes it',
      () async {
        final (
          FirebaseUserAuth one,
          Future<void> moved,
          Completer<void> release,
        ) = await moveHeld();
        // The second pass of the move: the write of B to the session storage.
        final Completer<void> second = session.hold(1);
        unawaited(quiet(signInB(one)));
        await until(() => one.uid == uidB);
        release.complete();
        await session.entered(1);
        session.failWrites = true;
        second.complete();
        await expectLater(moved, throwsStateError);
        session.failWrites = false;
        await turns();
        expect(one.uid, uidB);
        expect(local.storedUid, uidB, reason: 'the local storage is in use');
        expect(
          session.storedUid,
          uidA,
          reason: 'control: the first pass landed',
        );

        await one.signOut();
        expect(local.storedUid, isNull);
        expect(session.storedUid, isNull);
        expect(session.calls, <String>['write $uidA', 'write $uidB', 'delete']);
      },
    );
  });

  group('FileAuthStorage', () {
    late Directory directory;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('storage_order');
    });

    tearDown(() => directory.delete(recursive: true));

    test(
      'two objects over one file: a delete of one key and a write of another',
      () async {
        final String path = '${directory.path}/session.json';
        // The same file, spelled differently.
        final FileAuthStorage one = FileAuthStorage(path);
        final FileAuthStorage two = FileAuthStorage(
          '${directory.path}/./session.json',
        );
        for (int i = 0; i < 20; i++) {
          await one.write('a', 'A$i');
          // Control: the two objects see one file.
          expect(await two.read('a'), 'A$i');
          await Future.wait(<Future<void>>[
            one.write('a', null),
            two.write('b', 'B$i'),
          ]);
          expect(await one.read('a'), isNull, reason: 'run $i');
          expect(await one.read('b'), 'B$i', reason: 'run $i');
          await two.write('b', null);
        }
      },
    );
  });
}
