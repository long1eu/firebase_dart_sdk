// The order of the storage calls: a write, a delete or a move that is under way when the instance is disposed, when
// the user signs out or in, or when the storage changes, must not delete the next user's session or leave an earlier
// user stored in place of a later one. The calls of all instances on one storage key run one after the other.
//
// The stores below do NOT order their calls (a held call lands when released, after the calls behind it): the first
// group shows that, so a test that passes here passes because of FirebaseAuth, not because of the store.

import 'dart:async';
import 'dart:io';

import 'package:firebase_app_dart/firebase_app_dart.dart' show IdTokenResult;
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

  /// The number of next writes that land and then throw.
  int failAfterLanding = 0;

  /// Every write (also a delete) throws without storing anything.
  bool failWrites = false;

  /// Every delete throws without deleting anything; a write of a session is stored.
  bool failDeletes = false;

  /// Every write of a session throws without storing anything; a delete is done.
  bool failSessionWrites = false;

  /// Every read throws.
  bool failReads = false;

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
    if (failReads) {
      throw StateError('the store refused the read');
    }
    return values[key];
  }

  @override
  Future<void> write(String key, String? value) async {
    final int n = calls.length;
    calls.add(value == null ? 'delete' : 'write ${_uidIn(value)}');
    await _wait(n);
    if (failWrites ||
        (failDeletes && value == null) ||
        (failSessionWrites && value != null)) {
      throw StateError('the store refused the write');
    }
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
    if (landThenFail || failAfterLanding > 0) {
      if (failAfterLanding > 0) {
        failAfterLanding--;
      }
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

/// [HeldStore] whose next delete calls [onDelete] first, in the call.
class CallsBackStore extends HeldStore {
  void Function()? onDelete;

  @override
  Future<void> write(String key, String? value) {
    final void Function()? call = onDelete;
    if (call != null && value == null) {
      onDelete = null;
      call();
    }
    return super.write(key, value);
  }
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

  /// Another tab stored [value] (null: signed out). Without [notify] its event is not delivered yet.
  void storedElsewhere(String? value, {bool notify = true}) {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
    if (notify) {
      _changes.add(key);
    }
  }

  /// Reports a change.
  void notify() => _changes.add(key);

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
  final List<FirebaseAuth> instances = <FirebaseAuth>[];

  setUp(() {
    backend = FakeBackend();
    store = HeldStore();
  });

  tearDown(() async {
    for (final FirebaseAuth auth in instances) {
      await auth.dispose();
    }
    instances.clear();
  });

  FirebaseAuth create(AuthStorage storage) {
    final FirebaseAuth auth = backend.create(storage: storage);
    instances.add(auth);
    return auth;
  }

  Future<UserCredential> signInB(FirebaseAuth auth) =>
      auth.signInWithEmailAndPassword(email: 'b@example.com', password: 'p');

  Future<UserCredential> signInC(FirebaseAuth auth) =>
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
  Future<(FirebaseAuth, Completer<void>)> writeOfAWaits([
    AuthStorage? storage,
  ]) async {
    final FirebaseAuth one = create(storage ?? store);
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
        FirebaseAuth one,
        Completer<void> release,
      ) async {
        await store.entered(store.lastHeld);
        await one.dispose();
        final FirebaseAuth two = create(storageFor());
        final Future<void> restoring = quiet(two.restore());
        final Future<UserCredential> signIn = quiet(signInB(two));
        await pump();
        release.complete();
        await settle(<Future<Object?>>[restoring]);
        await signIn;
        expect(two.uid, uidB);
        expect(store.storedUid, uidB);
        // A new start restores B.
        final FirebaseAuth three = create(storageFor());
        await three.restore();
        expect(three.uid, uidB);
      }

      test('the sign-in write of A, $through', () async {
        final FirebaseAuth one = create(storageFor());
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
        final FirebaseAuth one = create(storageFor());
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
        final FirebaseAuth one = create(storageFor());
        await one.signInAnonymously();
        final Completer<void> release = store.holdNext();
        final Future<IdTokenResult> refresh = quiet(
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
      final FirebaseAuth first = create(store);
      await first.signInAnonymously();
      await first.dispose();

      final HeldStore target = HeldStore();
      final FirebaseAuth one = create(Wrapper(store));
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
      final FirebaseAuth two = create(Wrapper(store));
      final Future<void> restoring = quiet(two.restore());
      final Future<UserCredential> signIn = quiet(signInB(two));
      await pump();
      release.complete();
      await settle(<Future<Object?>>[moving, restoring]);
      await signIn;
      expect(store.storedUid, uidB, reason: 'the next user is not deleted');
      final FirebaseAuth three = create(store);
      await three.restore();
      expect(three.uid, uidB);
      if (holdTarget || restoreFirst) {
        await expectLater(moving, throwsA(isA<FirebaseAuthDisposedError>()));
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
    Future<FirebaseAuth> storedA() async {
      final FirebaseAuth first = create(store);
      await first.signInAnonymously();
      await first.dispose();
      return create(store);
    }

    test('control: without a sign-out the held restore loads A', () async {
      final FirebaseAuth two = await storedA();
      final Completer<void> release = store.holdNext();
      final Future<void> restoring = two.restore();
      await store.entered(store.lastHeld);
      expect(two.uid, isNull);
      release.complete();
      await restoring;
      expect(two.uid, uidA);
    });

    test('a sign-out during the restore signs A out and deletes it', () async {
      final FirebaseAuth two = await storedA();
      final List<String?> states = <String?>[];
      two.authStateChanges().listen((User? u) => states.add(u?.uid));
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
      final FirebaseAuth two = await storedA();
      final List<String?> states = <String?>[];
      two.authStateChanges().listen((User? u) => states.add(u?.uid));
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
      final FirebaseAuth one = create(store);
      await one.signInAnonymously();
      final FirebaseAuth two = create(store);
      await signInB(two);
      await one.signOut();
      expect(store.storedUid, uidB);
    });

    test('control: a sign-out of the stored user deletes it', () async {
      final FirebaseAuth one = create(store);
      final FirebaseAuth two = create(store);
      await signInB(two);
      await one.signInAnonymously();
      await one.signOut();
      expect(store.storedUid, isNull);
    });

    test(
      'after a write of B that failed (and landed), a sign-out of A deletes',
      () async {
        final FirebaseAuth one = create(store);
        await one.signInAnonymously();
        final FirebaseAuth two = create(store);
        // The delete that follows a failed write of a sign-in is refused too, so what landed stays.
        store
          ..landThenFail = true
          ..failDeletes = true;
        await expectLater(signInB(two), throwsNotSaved(isStateError));
        store
          ..landThenFail = false
          ..failDeletes = false;
        // Control: B's session did land.
        expect(store.storedUid, uidB);
        await one.signOut();
        expect(store.storedUid, isNull, reason: 'unknown counts as mine');
      },
    );
  });

  group('a failed write, then signOut', () {
    test(
      'a sign-in write that failed after landing is deleted in the same turn',
      () async {
        final FirebaseAuth auth = create(store);
        store.failAfterLanding = 1;
        await expectLater(signInB(auth), throwsNotSaved(isStateError));
        expect(store.calls, <String>['write $uidB', 'delete']);
        expect(store.storedUid, isNull);
        expect(auth.uid, uidB);
      },
    );

    test(
      'a sign-in write that failed after landing, its delete refused: the sign-out deletes',
      () async {
        final FirebaseAuth auth = create(store);
        store
          ..landThenFail = true
          ..failDeletes = true;
        await expectLater(signInB(auth), throwsNotSaved(isStateError));
        store
          ..landThenFail = false
          ..failDeletes = false;
        expect(store.storedUid, uidB, reason: 'control: it landed');
        expect(auth.uid, uidB);
        await auth.signOut();
        expect(store.storedUid, isNull);
      },
    );

    test('a failed sign-out is owed: signOut again tries again', () async {
      final FirebaseAuth auth = create(store);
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
    Future<FirebaseAuth> owedDeleteOfA() async {
      final FirebaseAuth auth = create(store);
      await auth.signInAnonymously();
      store.failWrites = true;
      await expectLater(auth.signOut(), throwsStateError);
      store.failWrites = false;
      return auth;
    }

    test('control: restore() makes the owed delete', () async {
      final FirebaseAuth auth = await owedDeleteOfA();
      await auth.restore();
      expect(store.storedUid, isNull);
      expect(auth.uid, isNull);
    });

    test('a stored sign-in of B cancels it: restore keeps B', () async {
      final FirebaseAuth auth = await owedDeleteOfA();
      await signInB(auth);
      await auth.restore();
      expect(store.storedUid, uidB);
      expect(auth.uid, uidB);
    });

    test('a stored sign-in of B cancels it: setStorage keeps B', () async {
      final FirebaseAuth auth = await owedDeleteOfA();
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
      final FirebaseAuth auth = create(store);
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
        final FirebaseAuth auth = create(store);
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
      final FirebaseAuth auth = create(store);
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
      final FirebaseAuth auth = create(store);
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
        final (FirebaseAuth one, Completer<void> release) =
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
        final FirebaseAuth next = create(store);
        await next.restore();
        expect(next.uid, isNull, reason: 'a new start restores nobody');
      },
    );

    test(
      'P1, control: the same calls when the write of the sign-in had its turn first',
      () async {
        final (FirebaseAuth one, Completer<void> release) =
            await writeOfAWaits();
        release.complete();
        await until(() => store.storedUid == uidA);
        await one.signOut();
        expect(store.storedUid, isNull);
        expect(store.calls.last, 'delete');
      },
    );

    test('P1 through a new wrapper per instance', () async {
      final (FirebaseAuth one, Completer<void> release) = await writeOfAWaits(
        Wrapper(store),
      );
      final Future<void> out = one.signOut();
      await turns();
      release.complete();
      await out;
      expect(store.storedUid, isNull);
      expect(store.calls.last, 'delete');
    });

    test('P1 through deleteCurrentUser', () async {
      final (FirebaseAuth one, Completer<void> release) = await writeOfAWaits();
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
        final (FirebaseAuth one, Completer<void> release) =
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
        final (FirebaseAuth one, Completer<void> release) =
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
        final (FirebaseAuth one, Completer<void> release) =
            await writeOfAWaits();
        await one.dispose();
        release.complete();
        await turns();
        expect(store.calls, isNot(contains('delete')));
        expect(store.calls, isNot(contains('write $uidA')));
        final FirebaseAuth next = create(store);
        await next.restore();
        expect(next.uid, uidB, reason: 'as dispose documents');
      },
    );

    test(
      'B1, control: a write dropped for dispose() alone does not make the sign-out of another instance '
      'delete a session that is not its own',
      () async {
        final FirebaseAuth two = create(store);
        await two.signInAnonymously();
        final FirebaseAuth zero = create(store);
        await signInB(zero);
        // Held: the read of a restore, which tells the lane that the store holds B.
        final FirebaseAuth three = create(store);
        final Completer<void> release = store.holdNext();
        final Future<void> restoring = quiet(three.restore());
        await store.entered(store.lastHeld);
        final FirebaseAuth one = create(store);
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
          final FirebaseAuth one = create(store);
          final Completer<void> release = store.holdNext();
          final Future<UserCredential> first = quiet(signInB(one));
          await store.entered(store.lastHeld);
          await one.dispose();
          final FirebaseAuth two = create(store);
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
        final FirebaseAuth zero = create(store);
        final FirebaseAuth one = create(store);
        final FirebaseAuth two = create(store);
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
        final FirebaseAuth one = create(store);
        final FirebaseAuth two = create(store);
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
        final FirebaseAuth one = create(store);
        final FirebaseAuth two = create(store);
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
        final FirebaseAuth one = create(store);
        await one.signInAnonymously();
        final FirebaseAuth two = create(store);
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
        final FirebaseAuth one = create(store);
        await one.signInAnonymously();
        final List<String?> states = <String?>[];
        one.authStateChanges().listen((User? u) => states.add(u?.uid));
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
        final (FirebaseAuth one, Completer<void> release) =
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
          final FirebaseAuth one = create(store);
          await one.signInAnonymously();
          final FirebaseAuth two = create(store);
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
        final FirebaseAuth one = create(store);
        await one.signInAnonymously();
        final FirebaseAuth two = create(store);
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
        final FirebaseAuth one = create(store);
        await one.signInAnonymously();
        final FirebaseAuth two = create(store);
        await signInB(two);
        // The read of a third instance tells the lane that the store holds B.
        final FirebaseAuth three = create(store);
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
    Future<(FirebaseAuth, Future<void>, Completer<void>)> moveHeld() async {
      final FirebaseAuth one = backend.create(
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
        final (FirebaseAuth one, Future<void> moved, Completer<void> release) =
            await moveHeld();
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
        final (FirebaseAuth one, Future<void> moved, Completer<void> release) =
            await moveHeld();
        local.signedOutElsewhere();
        await turns();
        expect(one.uid, isNull);
        final FirebaseAuth two = create(session);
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
        final (FirebaseAuth one, Future<void> moved, Completer<void> release) =
            await moveHeld();
        local.signedOutElsewhere();
        await turns();
        expect(one.uid, isNull);
        final FirebaseAuth two = create(session);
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
        final (FirebaseAuth one, Future<void> moved, Completer<void> release) =
            await moveHeld();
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
      'F1: a sign-in during the move whose write the new storage refuses: the new storage is looked at, the '
      'delete of the session of the first pass is refused too and owed, and the next signOut deletes it',
      () async {
        final (FirebaseAuth one, Future<void> moved, Completer<void> release) =
            await moveHeld();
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
          reason: 'control: the first pass landed, and its delete was refused',
        );
        expect(session.calls, <String>[
          'write $uidA',
          'write $uidB',
          'read',
          'delete',
        ]);

        await one.signOut();
        expect(local.storedUid, isNull);
        expect(session.storedUid, isNull);
        expect(session.calls, <String>[
          'write $uidA',
          'write $uidB',
          'read',
          'delete',
          'delete',
        ]);
      },
    );
  });

  // The same cases run behind the real FallbackStorage, with more orders, in
  // firebase_auth_dart_platform/test/set_persistence_cross_tab_test.dart. A test named ACCEPTED pins a result that
  // is known and was left as it is.
  group('a move (setPersistence, setStorage) and what happens meanwhile', () {
    late TabStore local;
    late HeldStore session;

    setUp(() {
      local = TabStore();
      session = HeldStore();
    });

    /// B signed in on [local], which reports the changes of other tabs; [session] is the session storage.
    Future<FirebaseAuth> onLocal() async {
      final FirebaseAuth one = backend.create(
        storage: local,
        sessionStorage: session,
      );
      instances.add(one);
      await signInB(one);
      return one;
    }

    /// The user a start of the program on [persistence] restores.
    Future<String?> restart(AuthPersistence persistence) async {
      final FirebaseAuth next = backend.create(
        storage: local,
        sessionStorage: session,
        persistence: persistence,
      );
      await next.restore();
      final String? uid = next.uid;
      await next.dispose();
      return uid;
    }

    /// The session of [uid] as another tab stores it.
    String sessionOf(String uid) =>
        '{"version":2,"uid":"$uid","refreshToken":"refresh:$uid:elsewhere"}';

    final Matcher throwsNoUser = throwsA(
      predicate((Object e) => '$e'.contains('no-signed-in-user')),
    );

    group('a sign-out in another tab that the move overtakes', () {
      test(
        'X1: the read of its event is still under way when the move ends: signed out, both storages empty',
        () async {
          final FirebaseAuth one = await onLocal();
          final Completer<void> write = session.holdNext();
          final Future<void> moved = quiet(
            one.setPersistence(AuthPersistence.session),
          );
          await session.entered(session.lastHeld);
          final Completer<void> followerRead = local.holdNext();
          final int held = local.lastHeld;
          local.signedOutElsewhere();
          await local.entered(held);
          write.complete();
          await moved;
          followerRead.complete();
          await turns();
          expect(one.uid, isNull);
          expect(local.storedUid, isNull);
          expect(session.storedUid, isNull);
          expect(session.calls, <String>['write $uidB', 'delete']);
          await one.dispose();
          expect(await restart(AuthPersistence.session), isNull);
        },
      );

      // The update of a refresh is one conditional step of the storage, made in the lane of the key: a
      // move issued meanwhile waits for it. (Before, the look was a read outside the lane, and the move
      // could end first.)
      test(
        'U1: no event yet, the conditional write of a token refresh is under way when the move is asked '
        'for: the move waits, signed out, the refresh throws and no session stays',
        () async {
          final FirebaseAuth one = await onLocal();
          rotateRefreshTokens();
          local.storedElsewhere(null, notify: false);
          final Completer<void> refreshLook = local.holdNext();
          final int held = local.lastHeld;
          final Future<IdTokenResult> refreshed = quiet(
            one.getAccessToken(forceRefresh: true),
          );
          await local.entered(held);
          bool moveDone = false;
          final Future<void> moved = one
              .setPersistence(AuthPersistence.session)
              .whenComplete(() => moveDone = true);
          await turns();
          expect(moveDone, isFalse, reason: 'the move overtook the update');
          expect(session.calls, isEmpty);
          refreshLook.complete();
          await expectLater(refreshed, throwsNoUser);
          await moved;
          await turns();
          expect(one.uid, isNull);
          expect(local.storedUid, isNull);
          // The move had taken B along before it waited: it writes B, finds the sign-out at its last look
          // and deletes again.
          expect(session.calls, <String>['write $uidB', 'delete']);
          expect(session.storedUid, isNull);
        },
      );

      test(
        'X2: its event is not delivered before the move ends, and nothing reads: signed out',
        () async {
          final FirebaseAuth one = await onLocal();
          local.storedElsewhere(null, notify: false);
          await one.setPersistence(AuthPersistence.session);
          local.notify();
          await turns();
          expect(one.uid, isNull);
          expect(session.calls, <String>['write $uidB', 'delete']);
          expect(session.storedUid, isNull);
        },
      );

      test(
        'X3: another tab switched to C: this instance is C, and the session storage holds C',
        () async {
          final FirebaseAuth one = await onLocal();
          local.storedElsewhere(sessionOf(uidC), notify: false);
          await one.setPersistence(AuthPersistence.session);
          expect(one.uid, uidC);
          expect(session.calls, <String>['write $uidB', 'write $uidC']);
          expect(local.storedUid, isNull);
        },
      );

      test(
        'X6: the same user got new tokens in another tab: stays signed in, one write of its own session',
        () async {
          final FirebaseAuth one = await onLocal();
          local.storedElsewhere(sessionOf(uidB), notify: false);
          await one.setPersistence(AuthPersistence.session);
          expect(one.uid, uidB);
          expect(session.calls, <String>['write $uidB']);
          expect(session.values[key], isNot(contains('elsewhere')));
        },
      );

      test(
        'X7: and the new storage refuses the delete: setPersistence throws, the next signOut '
        'deletes',
        () async {
          final FirebaseAuth one = await onLocal();
          local.storedElsewhere(null, notify: false);
          session.failDeletes = true;
          await expectLater(
            one.setPersistence(AuthPersistence.session),
            throwsStateError,
          );
          expect(one.uid, isNull);
          expect(session.storedUid, uidB, reason: 'control: the store kept it');
          session.failDeletes = false;
          await one.signOut();
          expect(session.storedUid, isNull);
        },
      );

      test(
        'pinned (X8): the old storage cannot be read at the last look: the move goes on, the user '
        'stays',
        () async {
          final FirebaseAuth one = await onLocal();
          local.storedElsewhere(null, notify: false);
          local.failReads = true;
          await one.setPersistence(AuthPersistence.session);
          expect(one.uid, uidB);
          expect(session.storedUid, uidB);
        },
      );

      test(
        'control (U2): a session that never reached the old storage is moved; the older stored one is '
        'not taken over',
        () async {
          final FirebaseAuth one = backend.create(
            storage: local,
            sessionStorage: session,
          );
          instances.add(one);
          await one.signInAnonymously();
          local.failWrites = true;
          await expectLater(signInB(one), throwsNotSaved(isStateError));
          local.failWrites = false;
          expect(local.storedUid, uidA, reason: 'control');
          await one.setPersistence(AuthPersistence.session);
          expect(one.uid, uidB);
          expect(session.storedUid, uidB);
          expect(local.storedUid, isNull);
        },
      );

      test(
        'ACCEPTED (N1): after a refused write of a token refresh, a sign-out elsewhere whose event is not '
        'delivered is not found: the user stays',
        () async {
          final FirebaseAuth one = await onLocal();
          rotateRefreshTokens();
          local.failWrites = true;
          await expectLater(
            one.getAccessToken(forceRefresh: true),
            throwsStateError,
          );
          local.failWrites = false;
          local.storedElsewhere(null, notify: false);
          await one.setPersistence(AuthPersistence.session);
          expect(one.uid, uidB);
          expect(session.storedUid, uidB);
        },
      );
    });

    group('the last look runs with the calls of the key', () {
      test(
        'N4a2: a signOut() during the look waits for it: both storages are empty when it returns',
        () async {
          final FirebaseAuth one = await onLocal();
          final Completer<void> look = local.holdNext();
          final int held = local.lastHeld;
          final Future<void> moved = one.setPersistence(
            AuthPersistence.session,
          );
          await local.entered(held);
          expect(session.storedUid, uidB, reason: 'control: the move wrote it');
          (String?, String?)? atReturn;
          final Future<void> out = one.signOut().then((_) {
            atReturn = (local.storedUid, session.storedUid);
          });
          await turns();
          expect(atReturn, isNull, reason: 'the sign-out waits for the look');
          look.complete();
          await out;
          expect(atReturn, (null, null));
          await moved;
          expect(one.uid, isNull);
        },
      );

      test(
        'pinned (N4e), its cost: a look that never returns holds setPersistence and the calls of the key '
        'behind it',
        () async {
          final FirebaseAuth one = await onLocal();
          final Completer<void> look = local.holdNext();
          final int held = local.lastHeld;
          bool moved = false;
          bool signedOut = false;
          unawaited(
            one
                .setPersistence(AuthPersistence.session)
                .then((_) => moved = true),
          );
          await local.entered(held);
          unawaited(one.signOut().then((_) => signedOut = true));
          await turns();
          expect((moved, signedOut), (false, false));
          expect(local.calls.last, 'read', reason: 'no delete was sent');
          look.complete();
          await until(() => moved && signedOut);
        },
      );

      for (final String held in <String>['write to', 'delete from']) {
        test(
          'review 2, F1: a signOut() during the move returns only once the move has deleted the session '
          'from the new storage (slow $held the new storage)',
          () async {
            final FirebaseAuth one = await onLocal();
            // The look for a slow delete; the move's own write for a slow write.
            final Completer<void> first = held == 'write to'
                ? session.hold(0)
                : local.holdNext();
            final Completer<void> delete = session.hold(1);
            final Future<void> moved = one.setPersistence(
              AuthPersistence.session,
            );
            await (held == 'write to'
                ? session.entered(0)
                : local.entered(local.lastHeld));
            bool signedOut = false;
            final Future<void> out = one.signOut().then(
              (_) => signedOut = true,
            );
            await turns();
            first.complete();
            await session.entered(1);
            await turns();
            expect(signedOut, isFalse);
            expect(session.storedUid, uidB, reason: 'still there');
            delete.complete();
            await out;
            await moved;
            expect(session.calls, <String>['write $uidB', 'delete']);
            expect(session.storedUid, isNull);
            expect(local.storedUid, isNull);
          },
        );
      }

      test(
        'code review F1: deleteCurrentUser() during the move, the new storage refuses the delete at once: '
        'it throws, and the next signOut() deletes',
        () async {
          final FirebaseAuth one = await onLocal();
          final Completer<void> look = local.holdNext();
          final int held = local.lastHeld;
          final Future<void> moved = one.setPersistence(
            AuthPersistence.session,
          );
          await local.entered(held);
          session.failDeletes = true;
          bool returned = false;
          Object? error;
          unawaited(
            one
                .deleteCurrentUser()
                .then<void>((_) {}, onError: (Object e) => error = e)
                .whenComplete(() => returned = true),
          );
          await until(() => one.uid == null);
          look.complete();
          await expectLater(moved, throwsStateError);
          await until(() => returned);
          expect(error, isStateError);
          expect(session.storedUid, uidB, reason: 'control: still stored');
          session.failDeletes = false;
          await one.signOut();
          expect(session.storedUid, isNull);
          expect(local.storedUid, isNull);
        },
      );

      test(
        'code review F1: deleteCurrentUser() overtaken by a signOut() in the same turn returns only once '
        'the move has deleted',
        () async {
          final FirebaseAuth one = await onLocal();
          final Completer<void> write = session.hold(0);
          final Completer<void> delete = session.hold(1);
          final Future<void> moved = one.setPersistence(
            AuthPersistence.session,
          );
          await session.entered(0);
          bool deleted = false;
          bool signedOut = false;
          unawaited(one.deleteCurrentUser().then<void>((_) => deleted = true));
          unawaited(one.signOut().then<void>((_) => signedOut = true));
          await until(() => one.uid == null);
          write.complete();
          await session.entered(1);
          await turns();
          expect(deleted, isFalse);
          expect(signedOut, isFalse);
          expect(session.storedUid, uidB, reason: 'still there');
          delete.complete();
          await moved;
          await until(() => deleted && signedOut);
          expect(session.storedUid, isNull);
          expect(local.storedUid, isNull);
        },
      );

      test(
        'code review F2: a forced sign-out of B waits for the move, C signs in meanwhile: a fresh token '
        'asked for C is the token of C, not the error of B',
        () async {
          final FirebaseAuth one = await onLocal();
          final Completer<void> write = session.hold(0);
          final Completer<void> delete = session.hold(1);
          final Future<void> moved = one.setPersistence(
            AuthPersistence.session,
          );
          await session.entered(0);
          backend.on(
            'token',
            (Map<String, Object?> body) => errorResponse('TOKEN_EXPIRED'),
          );
          bool forced = false;
          Object? forcedError;
          unawaited(
            one
                .getAccessToken(forceRefresh: true)
                .then<void>((_) {}, onError: (Object e) => forcedError = e)
                .whenComplete(() => forced = true),
          );
          await until(() => one.uid == null);
          write.complete();
          await session.entered(1);
          await turns();
          expect(forced, isFalse, reason: 'control: it waits for the move');
          rotateRefreshTokens();
          final Future<void> signedIn = signInC(one);
          await until(() => one.uid == uidC);
          bool asked = false;
          Object? askedError;
          unawaited(
            one
                .getAccessToken(forceRefresh: true)
                .then<void>((_) {}, onError: (Object e) => askedError = e)
                .whenComplete(() => asked = true),
          );
          await turns();
          delete.complete();
          await moved;
          await signedIn;
          await until(() => asked && forced);
          expect(askedError, isNull);
          expect(
            forcedError,
            isA<FirebaseAuthException>().having(
              (FirebaseAuthException e) => e.code,
              'code',
              'user-token-expired',
            ),
          );
          expect(one.uid, uidC);
          expect(session.storedUid, uidC);
          expect(local.storedUid, isNull);
        },
      );

      test(
        'code review: a storage that starts a move from inside the first call of a move: the second runs '
        'after the first',
        () async {
          final CallsBackStore plain = CallsBackStore();
          final FirebaseAuth one = backend.create(
            storage: plain,
            sessionStorage: session,
            persistence: AuthPersistence.session,
          );
          instances.add(one);
          await signInB(one);
          expect(session.storedUid, uidB, reason: 'control');
          Future<void>? inner;
          plain.onDelete = () {
            inner = one.setPersistence(AuthPersistence.session);
          };
          final Future<void> outer = one.setPersistence(AuthPersistence.none);
          expect(inner, isNotNull, reason: 'control: issued in the call');
          await outer;
          await inner;
          await turns();
          // Started at once it would find the session storage in use and do nothing, and the first would then
          // empty it.
          expect(one.uid, uidB);
          expect(session.storedUid, uidB);
          expect(plain.storedUid, isNull);
        },
      );

      test(
        'code review F4 (fuzz seed 1428): B is stored, the sign-in of C could not be stored, '
        'setPersistence(session), one microtask later a restore() whose read is slow: the move deletes B',
        () async {
          final HeldStore plain = HeldStore();
          final FirebaseAuth one = backend.create(
            storage: plain,
            sessionStorage: session,
          );
          instances.add(one);
          await signInB(one);
          plain.failSessionWrites = true;
          await expectLater(signInC(one), throwsNotSaved(isStateError));
          final Completer<void> read = plain.holdNext();
          final int held = plain.lastHeld;
          final Future<void> moved = one.setPersistence(
            AuthPersistence.session,
          );
          await Future<void>.microtask(() {});
          final Future<void> restored = one.restore();
          await plain.entered(held);
          expect(plain.calls[held], 'read', reason: 'control');
          await turns();
          read.complete();
          await moved;
          await restored;
          await turns();
          plain.failSessionWrites = false;
          expect(one.uid, uidC);
          expect(plain.storedUid, isNull);
          await one.signOut();
          expect(plain.storedUid, isNull);
          expect(session.storedUid, isNull);
          final FirebaseAuth next = backend.create(
            storage: plain,
            sessionStorage: session,
          );
          instances.add(next);
          await next.restore();
          expect(next.uid, isNull);
        },
      );

      test(
        'a restore() issued while a failed write of B is marked, and a move that ends during its read: what the '
        'read finds counts as this instance\'s own older state, as without the move, and the move deletes it '
        '(the mark at issue in _read; another program\'s session, here C, goes too: if in doubt, delete)',
        () async {
          final HeldStore plain = HeldStore();
          final FirebaseAuth one = backend.create(
            storage: plain,
            sessionStorage: session,
          );
          instances.add(one);
          await signInB(one);
          // Another program over the same item stores C; this process's lane still knows B there.
          plain.values[key] = sessionOf(uidC);
          // A token refresh of B whose write fails: the mark of a failed write, the item unknown.
          rotateRefreshTokens();
          plain.failSessionWrites = true;
          await quiet(
            one.getAccessToken(forceRefresh: true),
          ).then<void>((_) {}, onError: (Object _) {});
          await turns();
          plain.failSessionWrites = false;
          expect(plain.calls.last, 'write $uidB', reason: 'control: refused');
          expect(plain.storedUid, uidC, reason: 'control');
          // The move's write to the session storage is held; the restore's read of [plain] is issued behind it in
          // the lane, while [plain] is still in use and the mark is set. The read is held too, so the move
          // switches, and clears the mark, before the read ends.
          final Completer<void> write = session.holdNext();
          final Future<void> moved = one.setPersistence(
            AuthPersistence.session,
          );
          await session.entered(session.lastHeld);
          final Completer<void> read = plain.holdNext();
          final int held = plain.lastHeld;
          final Future<void> restored = quiet(one.restore());
          await turns();
          write.complete();
          await plain.entered(held);
          expect(plain.calls[held], 'read', reason: 'control');
          await turns();
          read.complete();
          await moved;
          await restored;
          await turns();
          expect(one.uid, uidB);
          expect(session.storedUid, uidB);
          // Breaks if only the state at the end of the read counts: the lane would learn C as another's and the
          // move would leave it.
          expect(plain.storedUid, isNull);
        },
      );

      for (final String how in <String>[
        'deleteCurrentUser()',
        'a sign-out the backend forces (a revoked refresh token)',
      ]) {
        test(
          '$how during the move returns only once the move has deleted the session from the new '
          'storage',
          () async {
            final FirebaseAuth one = await onLocal();
            final Completer<void> look = local.holdNext();
            final int held = local.lastHeld;
            final Completer<void> delete = session.hold(1);
            final Future<void> moved = one.setPersistence(
              AuthPersistence.session,
            );
            await local.entered(held);
            final bool deletes = how.startsWith('delete');
            if (!deletes) {
              backend.on(
                'token',
                (Map<String, Object?> body) => errorResponse('TOKEN_EXPIRED'),
              );
            }
            bool returned = false;
            Object? error;
            final Future<Object?> call = deletes
                ? one.deleteCurrentUser()
                : one.getAccessToken(forceRefresh: true);
            unawaited(
              call
                  .then<void>((_) {}, onError: (Object e) => error = e)
                  .whenComplete(() => returned = true),
            );
            await until(() => one.uid == null);
            look.complete();
            await session.entered(1);
            await turns();
            expect(returned, isFalse);
            expect(session.storedUid, uidB, reason: 'still there');
            delete.complete();
            await moved;
            await until(() => returned);
            if (deletes) {
              expect(error, isNull);
            } else {
              expect(
                error,
                isA<FirebaseAuthException>().having(
                  (FirebaseAuthException e) => e.code,
                  'code',
                  'user-token-expired',
                ),
              );
            }
            expect(session.calls, <String>['write $uidB', 'delete']);
            expect(session.storedUid, isNull);
            expect(local.storedUid, isNull);
          },
        );
      }

      test(
        'a second signOut() issued behind the first waits for the move as well',
        () async {
          final FirebaseAuth one = await onLocal();
          final Completer<void> look = local.holdNext();
          final int held = local.lastHeld;
          final Completer<void> delete = session.hold(1);
          final Future<void> moved = one.setPersistence(
            AuthPersistence.session,
          );
          await local.entered(held);
          bool first = false;
          bool second = false;
          unawaited(one.signOut().then((_) => first = true));
          await turns();
          expect(one.uid, isNull, reason: 'control: signed out in memory');
          unawaited(one.signOut().then((_) => second = true));
          look.complete();
          await session.entered(1);
          await turns();
          expect((first, second), (false, false));
          delete.complete();
          await moved;
          await until(() => first && second);
          expect(session.storedUid, isNull);
        },
      );

      test(
        'a signOut() during the look, and the new storage refuses the delete: the move and the sign-out '
        'throw, the next signOut deletes',
        () async {
          final FirebaseAuth one = await onLocal();
          final Completer<void> look = local.holdNext();
          final int held = local.lastHeld;
          final Future<void> moved = quiet(
            one.setPersistence(AuthPersistence.session),
          );
          await local.entered(held);
          session.failDeletes = true;
          final Future<void> out = quiet(one.signOut());
          await turns();
          look.complete();
          await expectLater(moved, throwsStateError);
          await expectLater(out, throwsStateError);
          expect(session.storedUid, uidB, reason: 'control: the store kept it');
          session.failDeletes = false;
          await one.signOut();
          expect(session.storedUid, isNull);
        },
      );
    });

    group('a read outside the lane forgets only the item it read', () {
      // One storage object for both instances, so that the lane knows it as one item.
      FirebaseAuth onSession() {
        final FirebaseAuth two = backend.create(
          storage: HeldStore(),
          sessionStorage: session,
          persistence: AuthPersistence.session,
        );
        instances.add(two);
        return two;
      }

      test(
        'the read for an event of the old storage returns after the move: a signOut here keeps the '
        'session another instance signed in on the new storage',
        () async {
          final FirebaseAuth one = await onLocal();
          final Completer<void> followerRead = local.holdNext();
          final int held = local.lastHeld;
          local.notify();
          await local.entered(held);
          await one.setPersistence(AuthPersistence.session);
          await signInC(onSession());
          expect(session.storedUid, uidC);
          followerRead.complete();
          await turns();
          expect(one.uid, uidB);
          await one.signOut();
          expect(session.storedUid, uidC);
          expect(session.calls, isNot(contains('delete')));
        },
      );

      test(
        'a token refresh under way holds the move back (its conditional write runs with the calls of the '
        'key), and the session another instance then signs in on the new storage is not written over',
        () async {
          final FirebaseAuth one = await onLocal();
          rotateRefreshTokens();
          final Completer<void> refreshLook = local.holdNext();
          final int held = local.lastHeld;
          final Future<IdTokenResult> refreshed = one.getAccessToken(
            forceRefresh: true,
          );
          await local.entered(held);
          final Future<void> moved = one.setPersistence(
            AuthPersistence.session,
          );
          await turns();
          expect(
            session.calls,
            isEmpty,
            reason: 'the move overtook the update',
          );
          refreshLook.complete();
          await refreshed;
          await moved;
          await signInC(onSession());
          await turns();
          expect(session.calls, <String>['write $uidB', 'write $uidC']);
          expect(session.storedUid, uidC);
        },
      );

      test(
        'N2: a sign-out elsewhere found by the look, a read of its event returning in that window, and '
        'another instance signing C in on the new storage: C stays',
        () async {
          final FirebaseAuth one = await onLocal();
          final FirebaseAuth two = onSession();
          local.storedElsewhere(null, notify: false);
          final Completer<void> look = local.holdNext();
          final int lookHeld = local.lastHeld;
          final Future<void> moved = one.setPersistence(
            AuthPersistence.session,
          );
          await local.entered(lookHeld);
          final Completer<void> followerRead = local.holdNext();
          final int readHeld = local.lastHeld;
          local.notify();
          await local.entered(readHeld);
          final Future<UserCredential> signedIn = signInC(two);
          await turns();
          followerRead.complete();
          await turns();
          look.complete();
          await moved;
          await signedIn;
          expect(one.uid, isNull);
          expect(two.uid, uidC);
          expect(session.calls, <String>['write $uidB', 'write $uidC']);
          expect(session.storedUid, uidC);
        },
      );
    });

    group('an owed delete on the storage the move goes to (N6)', () {
      /// B on [local] again after a move to [session] and back whose delete from [session] was refused: that
      /// delete is owed. Returns the instance and the number of calls [session] has seen.
      Future<(FirebaseAuth, int)> owed() async {
        final FirebaseAuth one = await onLocal();
        await one.setPersistence(AuthPersistence.session);
        session.failDeletes = true;
        await expectLater(
          one.setPersistence(AuthPersistence.local),
          throwsStateError,
        );
        session.failDeletes = false;
        expect(session.storedUid, uidB, reason: 'control: left behind, owed');
        return (one, session.calls.length);
      }

      test(
        'restore() during the write of the move: the retried delete is dropped, the storage keeps the '
        'session, and the move back keeps the user',
        () async {
          final (FirebaseAuth one, int before) = await owed();
          final Completer<void> write = session.holdNext();
          final Future<void> moved = one.setPersistence(
            AuthPersistence.session,
          );
          await session.entered(session.lastHeld);
          final Future<void> restored = one.restore();
          await turns();
          write.complete();
          await moved;
          await restored;
          await turns();
          expect(session.calls.sublist(before), <String>['write $uidB']);
          expect(session.storedUid, uidB);

          await one.setPersistence(AuthPersistence.local);
          expect(one.uid, uidB);
          expect(local.storedUid, uidB);
          expect(session.storedUid, isNull);
        },
      );

      test(
        'control: restore() issued before the move: the retry deletes first, then the session is written',
        () async {
          final (FirebaseAuth one, int before) = await owed();
          final Future<void> restored = one.restore();
          final Future<void> moved = one.setPersistence(
            AuthPersistence.session,
          );
          await restored;
          await moved;
          expect(session.calls.sublist(before), <String>[
            'delete',
            'write $uidB',
          ]);
          expect(session.storedUid, uidB);
        },
      );

      test(
        'control: the write of the move is refused: the entry stays, and the retry deletes; the move then '
        'looks at the storage, which is empty',
        () async {
          final (FirebaseAuth one, int before) = await owed();
          final Completer<void> write = session.holdNext();
          final Future<void> moved = quiet(
            one.setPersistence(AuthPersistence.session),
          );
          await session.entered(session.lastHeld);
          final Future<void> restored = one.restore();
          await turns();
          session.failSessionWrites = true;
          write.complete();
          await expectLater(moved, throwsStateError);
          await restored;
          session.failSessionWrites = false;
          expect(session.calls.sublist(before), <String>[
            'write $uidB',
            'delete',
            'read',
          ]);
          expect(session.storedUid, isNull);
          expect(one.uid, uidB);
          expect(local.storedUid, uidB);
        },
      );
    });

    group('the moves of one instance run one after the other', () {
      test(
        'N7, Z1: setPersistence(session) and setPersistence(none) in one turn: the session storage is '
        'emptied',
        () async {
          final FirebaseAuth one = await onLocal();
          final Future<void> first = one.setPersistence(
            AuthPersistence.session,
          );
          final Future<void> second = one.setPersistence(AuthPersistence.none);
          await first;
          await second;
          expect(one.uid, uidB);
          expect(session.calls, <String>['write $uidB', 'delete']);
          expect(session.storedUid, isNull);
          expect(local.storedUid, isNull);
          expect(await restart(AuthPersistence.session), isNull);
        },
      );

      test(
        'setPersistence(session) and setPersistence(local) in one turn: the tab ends on the local '
        'storage, which alone holds the session',
        () async {
          final FirebaseAuth one = await onLocal();
          final Future<void> first = one.setPersistence(
            AuthPersistence.session,
          );
          final Future<void> second = one.setPersistence(AuthPersistence.local);
          await first;
          await second;
          expect(local.storedUid, uidB);
          expect(session.storedUid, isNull);
          await one.signOut();
          expect(local.storedUid, isNull);
        },
      );

      test(
        'three in one turn (session, local, session): the tab ends on the session storage',
        () async {
          final FirebaseAuth one = await onLocal();
          await Future.wait(<Future<void>>[
            one.setPersistence(AuthPersistence.session),
            one.setPersistence(AuthPersistence.local),
            one.setPersistence(AuthPersistence.session),
          ]);
          expect(local.storedUid, isNull);
          expect(session.storedUid, uidB);
          await one.dispose();
          expect(await restart(AuthPersistence.session), uidB);
        },
      );

      test(
        'two setStorage() in one turn: the second starts from the storage of the first',
        () async {
          final FirebaseAuth one = await onLocal();
          final HeldStore x = HeldStore();
          final HeldStore y = HeldStore();
          final Future<void> first = one.setStorage(x);
          final Future<void> second = one.setStorage(y);
          await first;
          await second;
          expect(local.storedUid, isNull);
          expect(x.calls, <String>['write $uidB', 'delete']);
          expect(y.storedUid, uidB);
          await one.signOut();
          expect(y.storedUid, isNull);
        },
      );

      test(
        'the error of a failing first move does not reach the second',
        () async {
          final FirebaseAuth one = await onLocal();
          session.failWrites = true;
          final Future<void> first = quiet(
            one.setPersistence(AuthPersistence.session),
          );
          final Future<void> second = one.setPersistence(AuthPersistence.none);
          await expectLater(first, throwsStateError);
          await second;
          expect(one.uid, uidB);
          expect(local.storedUid, isNull);
          expect(session.storedUid, isNull);
        },
      );

      group('dispose (review 2, F2)', () {
        /// B on [session], and the number of calls [local] has seen.
        Future<(FirebaseAuth, int)> onTheSessionStorage() async {
          final FirebaseAuth one = await onLocal();
          await one.setPersistence(AuthPersistence.session);
          return (one, local.calls.length);
        }

        test(
          'a move that waited issues nothing after dispose(): the session a new instance stores meanwhile '
          'stays',
          () async {
            final (FirebaseAuth one, int before) = await onTheSessionStorage();
            final Completer<void> write = local.holdNext();
            final int held = local.lastHeld;
            final Future<void> first = quiet(
              one.setPersistence(AuthPersistence.local),
            );
            await local.entered(held);
            final Future<void> second = quiet(
              one.setPersistence(AuthPersistence.none),
            );
            await one.dispose();
            final FirebaseAuth two = create(local);
            final Future<UserCredential> signedIn = signInC(two);
            await turns();
            write.complete();
            await expectLater(first, throwsA(isA<FirebaseAuthDisposedError>()));
            await expectLater(
              second,
              throwsA(isA<FirebaseAuthDisposedError>()),
            );
            await signedIn;
            await turns();
            expect(local.calls.sublist(before), <String>[
              'write $uidB',
              'write $uidC',
            ]);
            expect(local.storedUid, uidC);
          },
        );

        test(
          'a move with none under way starts in the call: setPersistence(none) and dispose() in one turn '
          'still send the delete to the local storage',
          () async {
            final (FirebaseAuth one, int before) = await onTheSessionStorage();
            final Future<void> moved = quiet(
              one.setPersistence(AuthPersistence.none),
            );
            expect(
              local.calls.sublist(before),
              <String>['delete'],
              reason: 'issued in the call, before anything else of this turn',
            );
            await one.dispose();
            final FirebaseAuth two = create(local);
            await signInC(two);
            await expectLater(moved, throwsA(isA<FirebaseAuthDisposedError>()));
            expect(local.calls.sublist(before), <String>[
              'delete',
              'write $uidC',
            ]);
            expect(local.storedUid, uidC);
          },
        );
      });

      test(
        'review 2, F3: the error of a move nobody awaits reaches the zone',
        () async {
          final List<Object> zoneErrors = <Object>[];
          await runZonedGuarded(() async {
            final FirebaseAuth one = await onLocal();
            session.failWrites = true;
            unawaited(one.setPersistence(AuthPersistence.session));
            await turns();
          }, (Object e, StackTrace _) => zoneErrors.add(e));
          await turns();
          expect(zoneErrors, <Matcher>[isStateError]);
        },
      );
    });

    group('a sign-in that could not be stored, then restore() and signOut() (P-1)', () {
      /// A stored in [store], and B signed in whose write the store refused, and the delete of A after it.
      Future<FirebaseAuth> unsavedB({bool owed = false}) async {
        final FirebaseAuth one = create(store);
        await one.signInAnonymously();
        if (owed) {
          store.failDeletes = true;
          await expectLater(one.signOut(), throwsStateError);
          store.failDeletes = false;
        }
        store.failWrites = true;
        await expectLater(signInB(one), throwsNotSaved(isStateError));
        store.failWrites = false;
        expect(one.uid, uidB);
        expect(store.storedUid, uidA, reason: 'control: A is still stored');
        return one;
      }

      Future<String?> nextStart() async {
        final FirebaseAuth next = create(store);
        await next.restore();
        return next.uid;
      }

      for (final String mode in <String>[
        'restore',
        'no restore',
        'owed + restore',
        'owed, no restore',
        'restore twice, then a token refresh',
      ]) {
        test(
          'Y1, $mode: the sign-out deletes the earlier session, and the next start restores '
          'nobody',
          () async {
            final FirebaseAuth one = await unsavedB(
              owed: mode.startsWith('owed'),
            );
            if (mode.contains('restore') && !mode.contains('no restore')) {
              await one.restore();
            }
            if (mode.startsWith('restore twice')) {
              await one.restore();
              rotateRefreshTokens();
              await one.getAccessToken(forceRefresh: true);
              await turns();
              expect(
                store.storedUid,
                uidB,
                reason: 'the refreshed session is written',
              );
            }
            await one.signOut();
            expect(store.calls.last, 'delete');
            expect(store.storedUid, isNull);
            await one.signOut();
            expect(await nextStart(), isNull);
          },
        );
      }

      test(
        'review 2, A1: a token-refresh write is waiting when the read of the restore returns: it is '
        'written, and the sign-out deletes',
        () async {
          final FirebaseAuth one = await unsavedB();
          rotateRefreshTokens();
          final Completer<void> read = store.holdNext();
          final int held = store.lastHeld;
          final Future<void> restored = one.restore();
          await store.entered(held);
          final Future<IdTokenResult> refreshed = one.getAccessToken(
            forceRefresh: true,
          );
          await turns();
          read.complete();
          await restored;
          await refreshed;
          await turns();
          expect(store.calls, <String>[
            'write $uidA',
            'write $uidB',
            // The delete that follows the refused write of a sign-in; refused too.
            'delete',
            'read',
            'write $uidB',
          ]);
          expect(store.storedUid, uidB);
          await one.signOut();
          expect(store.calls.last, 'delete');
          expect(await nextStart(), isNull);
        },
      );

      test(
        'review 2, A2: restore() issued while the refused write is under way: the sign-out deletes',
        () async {
          final FirebaseAuth one = create(store);
          await one.signInAnonymously();
          final Completer<void> write = store.holdNext();
          final int held = store.lastHeld;
          final Future<UserCredential> signedIn = quiet(signInB(one));
          await store.entered(held);
          store.failWrites = true;
          final Future<void> restored = one.restore();
          await turns();
          write.complete();
          await expectLater(signedIn, throwsNotSaved(isStateError));
          store.failWrites = false;
          await restored;
          await turns();
          expect(one.uid, uidB);
          expect(store.storedUid, uidA, reason: 'control: A is still stored');
          await one.signOut();
          expect(store.calls, <String>[
            'write $uidA',
            'write $uidB',
            // The delete that follows the refused write of a sign-in; refused too.
            'delete',
            'read',
            'delete',
          ]);
          expect(await nextStart(), isNull);
        },
      );

      test(
        'control for the second line (H1): the delete of A is owed, another instance restores A: the '
        'dropped delete keeps the owed entry, and the sign-out deletes. ACCEPTED: the other instance '
        'stays A in memory',
        () async {
          final FirebaseAuth one = await unsavedB(owed: true);
          final FirebaseAuth two = create(store);
          await two.restore();
          expect(two.uid, uidA);
          await one.signOut();
          expect(store.calls, <String>[
            'write $uidA',
            'delete',
            'write $uidB',
            // The delete that follows the refused write of a sign-in; refused too.
            'delete',
            'read',
            'delete',
          ]);
          expect(store.storedUid, isNull);
          expect(two.uid, uidA);
          expect(await nextStart(), isNull);
        },
      );

      test(
        'ACCEPTED (review 2, A3): another instance signed C in on the same storage since: the sign-out '
        'here deletes C',
        () async {
          final FirebaseAuth one = await unsavedB();
          final FirebaseAuth two = create(store);
          await signInC(two);
          await one.restore();
          expect(store.storedUid, uidC);
          await one.signOut();
          expect(store.storedUid, isNull);
          expect(two.uid, uidC, reason: 'in memory, nothing stored');
        },
      );

      test(
        'ACCEPTED (review 2, A3): the same, and a token refresh here: the session that could not be '
        'stored is written over C',
        () async {
          final FirebaseAuth one = await unsavedB();
          final FirebaseAuth two = create(store);
          await signInC(two);
          await one.restore();
          rotateRefreshTokens();
          await one.getAccessToken(forceRefresh: true);
          await turns();
          expect(store.storedUid, uidB);
          await one.signOut();
          expect(store.storedUid, isNull);
          expect(two.uid, uidC);
        },
      );

      test(
        'code review F3: the refused write was followed by a sign-out whose delete was dropped and a '
        'restore that took over the session of another instance: nothing is unsaved any more, and a '
        'token refresh does not write over a newer sign-in of that instance',
        () async {
          final FirebaseAuth one = create(store);
          await one.signInAnonymously();
          rotateRefreshTokens();
          store.failSessionWrites = true;
          await one
              .getAccessToken(forceRefresh: true)
              .then<void>((_) {}, onError: (Object _) {});
          store.failSessionWrites = false;
          final FirebaseAuth two = create(store);
          await signInC(two);
          await one.signOut();
          await one.restore();
          expect(one.uid, uidC, reason: 'control: took C over');
          expect(store.storedUid, uidC, reason: 'control: not deleted');
          // In the order of the lane: two signs B in, the read of a restore of one, its token refresh.
          final Completer<void> write = store.holdNext();
          final int held = store.lastHeld;
          final Future<void> signedIn = signInB(two);
          await store.entered(held);
          final Future<void> restored = one.restore();
          final Future<void> refreshed = one
              .getAccessToken(forceRefresh: true)
              .then<void>((_) {}, onError: (Object _) {});
          await turns();
          write.complete();
          await signedIn;
          await restored;
          await refreshed;
          await turns();
          expect(store.storedUid, uidB);
          expect(await nextStart(), uidB);
        },
      );

      test(
        'code review: a write that succeeds ends the "write failed" state, also when the session changed '
        'meanwhile: the next read tells the lane what the storage holds, and an update is not written '
        'over the sign-in of another instance',
        () async {
          final FirebaseAuth one = create(store);
          await one.signInAnonymously();
          rotateRefreshTokens();
          store.failSessionWrites = true;
          await one
              .getAccessToken(forceRefresh: true)
              .then<void>((_) {}, onError: (Object _) {});
          store.failSessionWrites = false;
          final FirebaseAuth two = create(store);
          // In the order of the lane: the sign-in of B here (stored), its token refresh (stored; the session
          // is a newer one by then), two signs C in, the read of a restore here, a reload here.
          final Completer<void> first = store.holdNext();
          final int held = store.lastHeld;
          final Completer<void> second = store.hold(held + 1);
          final Future<void> signedIn = signInB(one);
          await store.entered(held);
          final Future<void> refreshed = one.getAccessToken(forceRefresh: true);
          await turns();
          first.complete();
          await store.entered(held + 1);
          final Future<void> other = signInC(two);
          await turns();
          final Future<void> restored = one.restore();
          final Future<void> reloaded = one.reload();
          await turns();
          second.complete();
          await signedIn;
          await other;
          await restored;
          await refreshed;
          await reloaded;
          await turns();
          expect(store.calls.sublist(held), <String>[
            'write $uidB',
            'write $uidB',
            'write $uidC',
            'read',
          ]);
          expect(store.storedUid, uidC);
        },
      );
    });
  });

  group('a refresh in flight', () {
    test(
      'a third caller joins the refresh of the current session in flight, after the refresh of the earlier '
      'session has ended: one request, not a second',
      () async {
        final FirebaseAuth one = create(store);
        await signInB(one);
        final Map<String, Completer<void>> gates = <String, Completer<void>>{};
        backend.on('token', (Map<String, Object?> body) async {
          final String uid = (body['refresh_token']! as String).split(':')[1];
          final Completer<void> gate = gates[uid] = Completer<void>();
          await gate.future;
          return jsonResponse(<String, Object?>{
            'id_token': idToken(
              uid,
              expires: backend.clock.now.add(const Duration(hours: 1)),
              tag: 'joined$uid',
            ),
            'refresh_token': 'refresh:$uid',
            'expires_in': '3600',
            'user_id': uid,
          });
        });
        int requests() =>
            backend.methods.where((String m) => m == 'token').length;
        final Future<IdTokenResult> ofB = quiet(
          one.getAccessToken(forceRefresh: true),
        );
        await until(() => requests() == 1);
        await one.signOut();
        await signInC(one);
        final Future<IdTokenResult> ofC = quiet(
          one.getAccessToken(forceRefresh: true),
        );
        await until(() => requests() == 2);
        gates[uidB]!.complete();
        await ofB;
        await turns();
        final Future<IdTokenResult> third = quiet(
          one.getAccessToken(forceRefresh: true),
        );
        await turns();
        expect(
          requests(),
          2,
          reason: 'the third caller joins the refresh of C that is in flight',
        );
        gates[uidC]!.complete();
        expect((await third).token, (await ofC).token);
        expect(requests(), 2);
      },
    );
  });

  // Each of the lines that clear the entry of a failed write ([_failedWrites]) together with `_unsaved`, other than the
  // one after a successful write, on its own. A stale entry is harmless until a read of the storage ends while a
  // write of this instance is waiting: then the lane forgets what the read found, instead of learning it. The
  // probe: a token refresh of another instance, whose user is not the stored one, is dropped by the lane only when
  // the lane learned the stored user.
  // The clear after a successful write of `_setSession` has no test of its own: `_write` has removed the entry of the
  // same item a step before, and a move cannot switch the storage in between (its writes wait in the same lane).
  group('the entry of a failed write is cleared with _unsaved, line by line', () {
    setUp(rotateRefreshTokens);

    /// [one] on [held], signed in as A, whose refreshed session could not be stored: [held] still holds the
    /// older one ([landThenFail]: the new one).
    Future<FirebaseAuth> unsavedA(
      HeldStore held, {
      bool landThenFail = false,
    }) async {
      final FirebaseAuth one = create(held);
      await one.signInAnonymously();
      held.failSessionWrites = !landThenFail;
      held.landThenFail = landThenFail;
      await one
          .getAccessToken(forceRefresh: true)
          .then<void>((_) {}, onError: (Object _) {});
      held.failSessionWrites = false;
      held.landThenFail = false;
      return one;
    }

    /// B, signed in on [held] without being stored: a later token refresh of it is an update that the lane drops
    /// when it knows the item holds another user.
    Future<FirebaseAuth> unsavedBOn(HeldStore held) async {
      final FirebaseAuth other = create(held);
      held.failWrites = true;
      await expectLater(signInB(other), throwsNotSaved(isStateError));
      held.failWrites = false;
      return other;
    }

    /// A read of [one] ends while a write of [one] waits, and an update of [other] (B) waits behind the read: with
    /// nothing unsaved the lane learned what the read found, and drops the update of B.
    Future<void> expectBNotWritten(
      HeldStore held,
      FirebaseAuth one,
      FirebaseAuth other,
    ) async {
      final int before = held.calls.length;
      final Completer<void> read = held.holdNext();
      final int n = held.lastHeld;
      final Future<void> restored = quiet(one.restore());
      await held.entered(n);
      final Future<IdTokenResult> refreshed = quiet(
        other.getAccessToken(forceRefresh: true),
      );
      await turns();
      final Future<UserCredential> signedIn = quiet(one.signInAnonymously());
      await turns();
      read.complete();
      await settle(<Future<Object?>>[restored, refreshed, signedIn]);
      await turns();
      expect(held.calls.sublist(before).first, 'read');
      expect(
        held.calls.sublist(before),
        isNot(contains('write $uidB')),
        reason:
            'the lane learned the stored user, so the update of B is dropped',
      );
    }

    test(
      'setStorage whose delete the lane drops: the entry of the new storage goes with the switch',
      () async {
        final HeldStore other = HeldStore();
        final FirebaseAuth one = create(store);
        await one.signInAnonymously();
        other.failSessionWrites = true;
        await expectLater(one.setStorage(other), throwsStateError);
        other.failSessionWrites = false;
        await one.signOut();
        await signInC(create(other));
        await one.setStorage(other);
        expect(
          other.storedUid,
          uidC,
          reason: 'control: the delete was dropped',
        );
        final FirebaseAuth b = await unsavedBOn(other);
        await expectBNotWritten(other, one, b);
      },
    );

    for (final bool restoreFailed in <bool>[false, true]) {
      test(
        restoreFailed
            ? 'signOut() after a failed restore, its delete dropped by the lane'
            : 'signOut() that retries an owed delete the lane drops',
        () async {
          final FirebaseAuth one = await unsavedA(store);
          if (restoreFailed) {
            store.failReads = true;
            await expectLater(one.restore(), throwsStateError);
            store.failReads = false;
          }
          store.failDeletes = true;
          await expectLater(one.signOut(), throwsStateError);
          store.failDeletes = false;
          await signInC(create(store));
          await one.signOut();
          expect(
            store.storedUid,
            uidC,
            reason: 'control: the delete was dropped',
          );
          final FirebaseAuth b = await unsavedBOn(store);
          await expectBNotWritten(store, one, b);
        },
      );
    }

    test(
      'a stored session that is the own session of this instance (a write that landed and then failed)',
      () async {
        final TabStore tab = TabStore();
        final FirebaseAuth one = await unsavedA(tab, landThenFail: true);
        tab.notify();
        await turns();
        final FirebaseAuth b = await unsavedBOn(tab);
        await expectBNotWritten(tab, one, b);
      },
    );

    test(
      'a session of another user that another tab stored and this instance takes over',
      () async {
        final TabStore tab = TabStore();
        final FirebaseAuth one = await unsavedA(tab);
        await signInC(create(tab));
        tab.notify();
        await until(() => one.uid == uidC);
        await turns();
        final FirebaseAuth b = await unsavedBOn(tab);
        await expectBNotWritten(tab, one, b);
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
