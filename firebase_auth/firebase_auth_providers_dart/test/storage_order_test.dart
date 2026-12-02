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
    if (failWrites) {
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
      : value.contains(uidA)
      ? uidA
      : '?';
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
