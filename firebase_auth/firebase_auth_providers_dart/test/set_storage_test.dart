// FirebaseUserAuth.setStorage: moving the session to another storage (setPersistence of the JS SDK).

import 'dart:async';

import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:test/test.dart';

import 'harness.dart';

void main() {
  late FakeBackend backend;
  late InMemoryAuthStorage first;
  late FirebaseUserAuth auth;
  const String key = 'firebase_auth_providers_dart:$apiKey';

  setUp(() {
    backend = FakeBackend();
    first = InMemoryAuthStorage();
    auth = backend.create(storage: first);
  });

  tearDown(() => auth.dispose());

  test('moves the session and deletes it from the old storage', () async {
    await auth.signInAnonymously();
    final String? stored = first.read(key);
    expect(stored, isNotNull);

    final InMemoryAuthStorage second = InMemoryAuthStorage();
    await auth.setStorage(second);
    expect(second.read(key), stored);
    expect(first.read(key), isNull);

    await auth.signOut();
    expect(second.read(key), isNull);
  });

  test('later session changes go to the new storage only', () async {
    final InMemoryAuthStorage second = InMemoryAuthStorage();
    await auth.setStorage(second);
    expect(second.read(key), isNull);
    await auth.signInAnonymously();
    expect(second.read(key), isNotNull);
    expect(first.read(key), isNull);
  });

  test('a new instance restores the session from the new storage', () async {
    await auth.signInAnonymously();
    final InMemoryAuthStorage second = InMemoryAuthStorage();
    await auth.setStorage(second);
    final FirebaseUserAuth again = backend.create(storage: second);
    addTearDown(again.dispose);
    await again.restore();
    expect(again.currentUser?.uid, auth.currentUser!.uid);
  });

  test('a failed write to the new storage changes nothing', () async {
    await auth.signInAnonymously();
    final String? stored = first.read(key);
    await expectLater(
      auth.setStorage(_FailingStorage()),
      throwsA(isA<StateError>()),
    );
    expect(first.read(key), stored);
    await auth.signOut();
    expect(first.read(key), isNull, reason: 'the old storage is still in use');
  });

  test(
    'waits for a restore in progress and moves the restored session',
    () async {
      await auth.signInAnonymously();
      final String uid = auth.currentUser!.uid;
      final _SlowStorage slow = _SlowStorage(first.read(key));
      final FirebaseUserAuth restored = backend.create(storage: slow);
      addTearDown(restored.dispose);
      final Future<void> restoring = restored.restore();
      final InMemoryAuthStorage second = InMemoryAuthStorage();
      final Future<void> moving = restored.setStorage(second);
      slow.release.complete();
      await Future.wait(<Future<void>>[restoring, moving]);
      expect(restored.currentUser?.uid, uid);
      expect(second.read(key), isNotNull);
      expect(slow.value, isNull);
    },
  );

  test('a sign-in during the move ends up in the new storage', () async {
    await auth.signInAnonymously();
    final _GatedStorage second = _GatedStorage();
    final Future<void> moving = auth.setStorage(second);
    await pumpEventQueue();
    // The first write to the new storage is in flight; a new session starts. Its write waits for the move's
    // write (the calls on one storage key run in order), so it ends after the gate opens.
    final Future<UserCredential> signIn = auth.createUserWithEmailAndPassword(
      email: 'b@example.com',
      password: 'secret1',
    );
    await pumpEventQueue();
    second.gate.complete();
    await moving;
    await signIn;
    expect(second.values.last, contains('uid-of-b@example.com'));
    expect(first.read(key), isNull);
  });

  test('the same storage is a no-op', () async {
    await auth.signInAnonymously();
    final String? stored = first.read(key);
    await auth.setStorage(first);
    expect(first.read(key), stored);
  });

  test('throws after dispose', () async {
    await auth.dispose();
    expect(
      () => auth.setStorage(InMemoryAuthStorage()),
      throwsA(isA<FirebaseUserAuthDisposedError>()),
    );
    expect(auth.signInAnonymously, throwsStateError);
  });

  group('setPersistence', () {
    test('local, session and none name the storages of the instance', () async {
      final InMemoryAuthStorage local = InMemoryAuthStorage();
      final InMemoryAuthStorage tab = InMemoryAuthStorage();
      final FirebaseUserAuth named = backend.create(
        storage: local,
        sessionStorage: tab,
      );
      addTearDown(named.dispose);
      await named.signInAnonymously();
      final String? stored = local.read(key);
      expect(stored, isNotNull);

      await named.setPersistence(AuthPersistence.session);
      expect(tab.read(key), stored);
      expect(local.read(key), isNull);

      await named.setPersistence(AuthPersistence.none);
      expect(tab.read(key), isNull);
      expect(local.read(key), isNull);
      expect(named.uid, 'anon-user', reason: 'kept in memory');

      await named.setPersistence(AuthPersistence.local);
      expect(local.read(key), stored);
      expect(tab.read(key), isNull);
    });

    test('none writes no session to a storage the application gave; it only '
        'deletes the local one', () async {
      final _RecordingStorage local = _RecordingStorage();
      final _RecordingStorage tab = _RecordingStorage();
      final FirebaseUserAuth named = backend.create(
        storage: local,
        sessionStorage: tab,
        persistence: AuthPersistence.none,
      );
      addTearDown(named.dispose);
      await named.restore();
      await named.signInAnonymously();
      await named.getAccessToken(forceRefresh: true);
      await named.signOut();
      expect(local.calls, <String>[
        'write null',
      ], reason: 'the fail-closed delete');
      expect(tab.calls, isEmpty);
    });

    test('starting on none deletes a session an earlier run left in the local '
        'storage', () async {
      final InMemoryAuthStorage local = InMemoryAuthStorage();
      final FirebaseUserAuth earlier = backend.create(storage: local);
      await earlier.signInAnonymously();
      await earlier.dispose();
      expect(local.read(key), isNotNull);

      final FirebaseUserAuth named = backend.create(
        storage: local,
        persistence: AuthPersistence.none,
      );
      addTearDown(named.dispose);
      await named.restore();
      expect(local.read(key), isNull);
      expect(named.uid, isNull, reason: 'nothing restored from the local one');
    });

    test(
      'switching to none from session deletes the local session too',
      () async {
        final InMemoryAuthStorage local = InMemoryAuthStorage();
        final InMemoryAuthStorage tab = InMemoryAuthStorage();
        final FirebaseUserAuth earlier = backend.create(storage: local);
        await earlier.signInAnonymously();
        await earlier.dispose();

        final FirebaseUserAuth named = backend.create(
          storage: local,
          sessionStorage: tab,
          persistence: AuthPersistence.session,
        );
        addTearDown(named.dispose);
        await named.restore();
        await named.signInAnonymously();
        expect(local.read(key), isNotNull, reason: 'the earlier run');
        await named.setPersistence(AuthPersistence.none);
        expect(local.read(key), isNull);
        expect(tab.read(key), isNull);
        expect(named.uid, isNotNull);
      },
    );

    test('a failed delete of the local session is owed and tried again by '
        'restore', () async {
      final _FlakyStorage local = _FlakyStorage()..failWrites = true;
      local.values[key] = 'left by an earlier run';
      final FirebaseUserAuth named = backend.create(
        storage: local,
        persistence: AuthPersistence.none,
      );
      addTearDown(named.dispose);
      await pumpEventQueue();
      expect(local.values[key], isNotNull);
      local.failWrites = false;
      await named.restore();
      expect(local.values[key], isNull);
    });

    test('switching to none deletes the local session also when the move '
        'fails to delete from the session storage', () async {
      final InMemoryAuthStorage local = InMemoryAuthStorage();
      final _FlakyStorage tab = _FlakyStorage();
      final FirebaseUserAuth earlier = backend.create(storage: local);
      await earlier.signInAnonymously();
      await earlier.dispose();

      final FirebaseUserAuth named = backend.create(
        storage: local,
        sessionStorage: tab,
        persistence: AuthPersistence.session,
      );
      addTearDown(named.dispose);
      await named.signInAnonymously();
      expect(local.read(key), isNotNull, reason: 'the earlier run');
      tab.failWrites = true;
      await expectLater(
        named.setPersistence(AuthPersistence.none),
        throwsStateError,
      );
      expect(local.read(key), isNull);
    });

    test('a failed delete of the local session during the switch to none is '
        'owed', () async {
      final _FlakyStorage local = _FlakyStorage();
      final InMemoryAuthStorage tab = InMemoryAuthStorage();
      final FirebaseUserAuth named = backend.create(
        storage: local,
        sessionStorage: tab,
        persistence: AuthPersistence.session,
      );
      addTearDown(named.dispose);
      await named.signInAnonymously();
      local.values[key] = 'left by an earlier run';
      local.failWrites = true;
      await expectLater(
        named.setPersistence(AuthPersistence.none),
        throwsStateError,
      );
      expect(local.values[key], isNotNull);
      expect(tab.read(key), isNull, reason: 'the move itself went through');
      local.failWrites = false;
      await named.signOut();
      expect(local.values[key], isNull, reason: 'the owed delete');
    });

    test('a dispose during the switch to none still deletes the local '
        'session', () async {
      final InMemoryAuthStorage local = InMemoryAuthStorage();
      final _SlowStorage tab = _SlowStorage(null);
      final FirebaseUserAuth earlier = backend.create(storage: local);
      await earlier.signInAnonymously();
      await earlier.dispose();

      final FirebaseUserAuth named = backend.create(
        storage: local,
        sessionStorage: tab,
        persistence: AuthPersistence.session,
      );
      tab.release.complete();
      await named.restore();
      final Future<void> switching = named
          .setPersistence(AuthPersistence.none)
          .then<void>((_) {}, onError: (Object _) {});
      await named.dispose();
      await switching;
      expect(local.read(key), isNull);
    });

    test('without a sessionStorage, session is memory', () async {
      final FirebaseUserAuth named = backend.create(storage: first);
      addTearDown(named.dispose);
      await named.signInAnonymously();
      await named.setPersistence(AuthPersistence.session);
      expect(first.read(key), isNull);
      expect(named.uid, 'anon-user');
      // session and none are the same memory: nothing moves.
      await named.setPersistence(AuthPersistence.none);
      expect(named.uid, 'anon-user');
      final FirebaseUserAuth again = backend.create(storage: first);
      addTearDown(again.dispose);
      await again.restore();
      expect(again.uid, isNull);
    });

    test('persistence picks the storage an instance starts on and restores '
        'from', () async {
      final InMemoryAuthStorage local = InMemoryAuthStorage();
      final InMemoryAuthStorage tab = InMemoryAuthStorage();
      final FirebaseUserAuth before = backend.create(
        storage: local,
        sessionStorage: tab,
        persistence: AuthPersistence.session,
      );
      await before.signInAnonymously();
      await before.dispose();
      expect(tab.read(key), isNotNull);
      expect(local.read(key), isNull);

      final FirebaseUserAuth reloaded = backend.create(
        storage: local,
        sessionStorage: tab,
        persistence: AuthPersistence.session,
      );
      addTearDown(reloaded.dispose);
      await reloaded.restore();
      expect(reloaded.uid, 'anon-user');
    });

    test('without setPersistence the storage of the constructor is used, as '
        'before', () async {
      await auth.signInAnonymously();
      expect(first.read(key), isNotNull);
    });
  });
}

class _FailingStorage implements AuthStorage {
  @override
  String? read(String key) => null;

  @override
  void write(String key, String? value) => throw StateError('read-only');
}

/// Holds one value; its read waits for [release].
class _SlowStorage implements AuthStorage {
  _SlowStorage(this.value);

  String? value;
  final Completer<void> release = Completer<void>();

  @override
  Future<String?> read(String key) async {
    await release.future;
    return value;
  }

  @override
  void write(String key, String? value) => this.value = value;
}

/// Records its writes; the first one waits for [gate].
class _GatedStorage implements AuthStorage {
  final List<String?> values = <String?>[];
  final Completer<void> gate = Completer<void>();

  @override
  String? read(String key) => values.isEmpty ? null : values.last;

  @override
  Future<void> write(String key, String? value) async {
    if (values.isEmpty) {
      values.add(value);
      await gate.future;
      return;
    }
    values.add(value);
  }
}

/// Records every read and write.
class _RecordingStorage extends InMemoryAuthStorage {
  final List<String> calls = <String>[];

  @override
  String? read(String key) {
    calls.add('read');
    return super.read(key);
  }

  @override
  void write(String key, String? value) {
    calls.add(value == null ? 'write null' : 'write');
    super.write(key, value);
  }
}

/// A storage whose writes fail while [failWrites] is set.
class _FlakyStorage implements AuthStorage {
  final Map<String, String> values = <String, String>{};
  bool failWrites = false;

  @override
  String? read(String key) => values[key];

  @override
  void write(String key, String? value) {
    if (failWrites) {
      throw StateError('refused');
    }
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}
