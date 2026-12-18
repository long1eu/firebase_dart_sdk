// FirebaseAuth following the changes other tabs make to the stored session (an
// ObservableAuthStorage): sign-out, another user, new tokens and data of the same user, no write
// back, the conditional write of an update (writeIf), and the life of the subscription. The tabs
// share a fake storage that tells each tab about the writes of the others.

import 'dart:async';
import 'dart:convert';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import 'fakes.dart';
import 'harness.dart';

const String _key = 'firebase_auth_providers_dart:$apiKey';

/// One browser storage shared by tabs; [tab] makes the storage object of one tab.
class _SharedStorage {
  final Map<String, String> values = <String, String>{};
  final List<_Tab> _tabs = <_Tab>[];

  /// While false, the tabs are not told about changes; [deliver] tells them later.
  bool delivering = true;
  final List<(_Tab, String)> _held = <(_Tab, String)>[];

  _Tab tab() {
    final _Tab tab = _Tab(this);
    _tabs.add(tab);
    return tab;
  }

  /// A write made by something that is not one of the tabs (another tab's raw code).
  void writeElsewhere(String key, String? value) {
    _store(key, value);
    _notify(null, key);
  }

  void deliver() {
    delivering = true;
    final List<(_Tab, String)> held = List<(_Tab, String)>.of(_held);
    _held.clear();
    for (final (_Tab tab, String key) in held) {
      tab._emit(key);
    }
  }

  void _store(String key, String? value) {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }

  void _notify(_Tab? writer, String key) {
    for (final _Tab tab in _tabs) {
      if (identical(tab, writer)) {
        continue;
      }
      if (delivering) {
        tab._emit(key);
      } else {
        _held.add((tab, key));
      }
    }
  }
}

/// A storage that does not report changes, counting its reads.
class _CountingStorage extends InMemoryAuthStorage {
  int reads = 0;
  int writes = 0;

  @override
  String? read(String key) {
    reads++;
    return super.read(key);
  }

  @override
  void write(String key, String? value) {
    writes++;
    super.write(key, value);
  }
}

class _Tab implements ObservableAuthStorage {
  _Tab(this._shared);

  final _SharedStorage _shared;
  final Map<String, Set<MultiStreamController<void>>> _listeners =
      <String, Set<MultiStreamController<void>>>{};
  int reads = 0;
  int writes = 0;
  int writeIfs = 0;
  StateError? readError;

  /// While set, a write of a session throws it. With [landsAnyway] the value is stored first (a
  /// write that timed out and was committed all the same).
  StateError? sessionWriteError;
  bool landsAnyway = false;

  /// While set, a delete throws it and deletes nothing.
  StateError? deleteError;

  int get listeners => _listeners.values.fold(
    0,
    (int sum, Set<MultiStreamController<void>> set) => sum + set.length,
  );

  /// Tells this tab's listeners that [key] changed, as a storage that reports a rewrite may.
  void emitSpuriously(String key) => _emit(key);

  /// While set, a read takes the value at once but answers only when it completes, like a slow
  /// read whose transaction started before the writes that follow it.
  Completer<void>? readGate;

  @override
  FutureOr<String?> read(String key) {
    reads++;
    final Completer<void>? gate = readGate;
    final String? value = _readNow(key);
    if (gate != null) {
      return gate.future.then((_) => value);
    }
    return value;
  }

  String? _readNow(String key) {
    final StateError? error = readError;
    if (error != null) {
      throw error;
    }
    return _shared.values[key];
  }

  /// While set, a write is applied only when it completes; reads made meanwhile see the old
  /// value (no read waits behind a write), so a test does not rely on a storage's queueing.
  Completer<void>? writeGate;

  @override
  FutureOr<void> write(String key, String? value) {
    writes++;
    final StateError? error = value == null ? deleteError : sessionWriteError;
    if (error != null) {
      if (value != null && landsAnyway) {
        _apply(key, value);
      }
      throw error;
    }
    final Completer<void>? gate = writeGate;
    if (gate != null) {
      return gate.future.then((_) => _apply(key, value));
    }
    _apply(key, value);
  }

  /// Runs once, right after the next write of this tab was applied: what another tab does before
  /// anything else has its turn.
  void Function()? afterWrite;

  void _apply(String key, String? value) {
    _shared._store(key, value);
    _shared._notify(this, key);
    final void Function()? after = afterWrite;
    afterWrite = null;
    after?.call();
  }

  @override
  Future<({bool written, String? existing})> writeIf(
    String key,
    String value,
    bool Function(String? existing) replaces,
  ) {
    writeIfs++;
    return writeIfByReadThenWrite(this, key, value, replaces);
  }

  @override
  Stream<void> changes(String key) =>
      Stream<void>.multi((MultiStreamController<void> controller) {
        _listeners
            .putIfAbsent(key, () => <MultiStreamController<void>>{})
            .add(controller);
        controller.onCancel = () => _listeners[key]?.remove(controller);
      });

  void _emit(String key) {
    for (final MultiStreamController<void> c
        in List<MultiStreamController<void>>.of(
          _listeners[key] ?? <MultiStreamController<void>>{},
        )) {
      c.add(null);
    }
  }
}

/// Lets the change events and the reads they start run.
Future<void> settle() async {
  for (int i = 0; i < 5; i++) {
    await pump();
  }
}

/// Waits until [tab] has started [count] writes.
Future<void> _untilWrites(_Tab tab, int count) async {
  for (int i = 0; i < 100 && tab.writes < count; i++) {
    await pump();
  }
  expect(tab.writes, count, reason: 'the write never started');
}

/// Waits until [tab] has started [count] reads.
Future<void> _untilReads(_Tab tab, int count) async {
  for (int i = 0; i < 100 && tab.reads < count; i++) {
    await pump();
  }
  expect(tab.reads, count, reason: 'the read before the write never started');
}

void main() {
  late FakeBackend backend;
  late _SharedStorage shared;
  late _Tab storageA;
  late _Tab storageB;
  late FirebaseAuth tabA;
  late FirebaseAuth tabB;

  setUp(() {
    backend = FakeBackend();
    shared = _SharedStorage();
    storageA = shared.tab();
    storageB = shared.tab();
    tabA = backend.create(storage: storageA);
    tabB = backend.create(storage: storageB);
  });

  tearDown(() async {
    await tabA.dispose();
    await tabB.dispose();
  });

  /// Changes the display name of [uid] on the backend, so that a reload has an update to store.
  Future<void> changeNameOf(String uid, String name) async {
    backend.accounts[uid] = <String, Object?>{
      ...?backend.accounts[uid],
      'displayName': name,
    };
  }

  /// Signs in [email] in tab A and lets tab B take it over.
  Future<void> signInBoth(String email) async {
    await tabA.signInWithEmailAndPassword(email: email, password: 'pw');
    await settle();
    expect(tabB.uid, 'uid-of-$email');
  }

  group('another tab', () {
    test('signs out: signed out here, nothing written back', () async {
      await signInBoth('a@x.com');
      final List<User?> states = <User?>[];
      final List<User?> users = <User?>[];
      final List<String> tokens = <String>[];
      final List<User?> idTokens = <User?>[];
      tabB.authStateChanges().skip(1).listen(states.add);
      tabB.userChanges().listen(users.add);
      tabB.onTokenChanged.listen((AuthTokenChange c) => tokens.add(c.token));
      tabB.idTokenChanges().skip(1).listen(idTokens.add);
      await settle();
      final int writes = storageB.writes;

      await tabA.signOut();
      await settle();

      expect(tabB.currentUser, isNull);
      expect(tabB.refreshToken, isNull);
      expect(states, <User?>[null]);
      expect(users, <User?>[null]);
      expect(tokens, <String>['']);
      expect(idTokens, <User?>[null]);
      expect(storageB.writes, writes);
      expect(shared.values[_key], isNull);
    });

    test('signs in another user: that user here, without a write', () async {
      await signInBoth('a@x.com');
      final List<String?> states = <String?>[];
      final List<String> tokens = <String>[];
      tabB.authStateChanges().skip(1).listen((User? u) => states.add(u?.uid));
      tabB.onTokenChanged.listen((AuthTokenChange c) => tokens.add(c.token));
      await settle();
      final int writes = storageB.writes;

      await tabA.signInWithEmailAndPassword(email: 'b@x.com', password: 'pw');
      await settle();

      expect(tabB.uid, 'uid-of-b@x.com');
      expect(tabB.refreshToken, 'refresh:uid-of-b@x.com');
      expect(states, <String?>['uid-of-b@x.com']);
      // The ID token comes with the first refresh, as after a restore: the event carries the placeholder, never
      // the empty token of a sign-out.
      expect(tokens, <String>[FirebaseAuth.tokenChangedPlaceholder]);
      expect(storageB.writes, writes);
      // The first token of the new user is fetched with the stored refresh token.
      final String token = (await tabB.getAccessToken(
        forceRefresh: false,
      )).token;
      expect(IdTokenResult(token).claims['sub'], 'uid-of-b@x.com');
      expect(storageB.writes, writes);
    });

    test('a sign-in while signed out here is taken over', () async {
      final List<String?> states = <String?>[];
      tabB.authStateChanges().listen((User? u) => states.add(u?.uid));
      await settle();

      await tabA.signInAnonymously();
      await settle();

      expect(tabB.uid, 'anon-user');
      expect(states, <String?>[null, 'anon-user']);
      expect(storageB.writes, 0);
    });

    test('rotates the refresh token: taken over, the ID token stays', () async {
      await signInBoth('a@x.com');
      final String tokenB = (await tabB.getAccessToken(
        forceRefresh: false,
      )).token;
      final List<User?> states = <User?>[];
      final List<User?> users = <User?>[];
      tabB.authStateChanges().skip(1).listen(states.add);
      tabB.userChanges().listen(users.add);
      await settle();
      final int writes = storageB.writes;
      backend.on(
        'token',
        (Map<String, Object?> body) => jsonResponse(<String, Object?>{
          'id_token': idToken(
            'uid-of-a@x.com',
            expires: backend.clock.now.add(const Duration(hours: 1)),
            tag: 'rotation',
          ),
          'refresh_token': 'refresh:uid-of-a@x.com:rotated',
          'expires_in': '3600',
        }),
      );

      await tabA.getAccessToken(forceRefresh: true);
      await settle();

      expect(tabB.refreshToken, 'refresh:uid-of-a@x.com:rotated');
      expect((await tabB.getAccessToken(forceRefresh: false)).token, tokenB);
      expect(states, isEmpty);
      expect(users, isEmpty);
      expect(storageB.writes, writes);
    });

    test('changes the data of the same user: userChanges emits', () async {
      await signInBoth('a@x.com');
      final List<User?> states = <User?>[];
      final List<String?> names = <String?>[];
      tabB.authStateChanges().skip(1).listen(states.add);
      tabB.userChanges().listen((User? u) => names.add(u?.displayName));
      await settle();
      final int writes = storageB.writes;
      backend.on(
        'accounts:update',
        (Map<String, Object?> body) => jsonResponse(<String, Object?>{
          'localId': 'uid-of-a@x.com',
          'displayName': body['displayName'],
        }),
      );

      await tabA.updateProfile(displayName: 'Ada');
      await settle();

      expect(tabB.currentUser!.displayName, 'Ada');
      expect(names, <String?>['Ada']);
      expect(states, isEmpty);
      expect(storageB.writes, writes);
    });

    test('no write goes back and forth between the tabs', () async {
      await signInBoth('a@x.com');
      await tabA.signInWithEmailAndPassword(email: 'b@x.com', password: 'pw');
      await settle();
      await tabA.signOut();
      await settle();
      await tabA.signInAnonymously();
      await settle();
      final int writesA = storageA.writes;
      final int writesB = storageB.writes;
      final int readsA = storageA.reads;

      await settle();
      await settle();

      expect(writesA, 4);
      expect(writesB, 0);
      expect(storageA.writes, writesA);
      expect(storageB.writes, writesB);
      // Tab A heard nothing: tab B never wrote.
      expect(storageA.reads, readsA);
      expect(tabA.uid, 'anon-user');
      expect(tabB.uid, 'anon-user');
    });

    test('a value this class did not write is ignored', () async {
      await signInBoth('a@x.com');
      shared.writeElsewhere(_key, 'not a session');
      await settle();
      expect(tabB.uid, 'uid-of-a@x.com');
      expect(storageB.writes, 0);
    });

    test('the beforeAuthStateChanged callbacks do not run', () async {
      await signInBoth('a@x.com');
      int calls = 0;
      tabB.beforeAuthStateChanged((User? _) {
        calls++;
        throw StateError('blocked');
      });
      await tabA.signOut();
      await settle();
      expect(calls, 0);
      expect(tabB.currentUser, isNull);
    });

    test('a change that cannot be read leaves the state as it was', () async {
      await signInBoth('a@x.com');
      storageB.readError = StateError('storage refused');
      await tabA.signOut();
      await settle();
      expect(tabB.uid, 'uid-of-a@x.com');
      // The next change is read again.
      storageB.readError = null;
      await tabA.signInAnonymously();
      await settle();
      expect(tabB.uid, 'anon-user');
    });
  });

  group('this tab', () {
    test('a report of its own stored session changes nothing', () async {
      await tabB.signInAnonymously();
      final List<User?> users = <User?>[];
      final List<String> tokens = <String>[];
      tabB.userChanges().listen(users.add);
      tabB.onTokenChanged.listen((AuthTokenChange c) => tokens.add(c.token));
      final int writes = storageB.writes;

      storageB.emitSpuriously(_key);
      await settle();

      expect(tabB.uid, 'anon-user');
      expect(users, isEmpty);
      expect(tokens, isEmpty);
      expect(storageB.writes, writes);
    });

    test(
      'an update does not write over a sign-out it has not heard of yet',
      () async {
        await signInBoth('a@x.com');
        shared.delivering = false;
        await tabA.signOut();
        backend.on(
          'token',
          (Map<String, Object?> body) => jsonResponse(<String, Object?>{
            'id_token': idToken(
              'uid-of-a@x.com',
              expires: backend.clock.now.add(const Duration(hours: 1)),
            ),
            'refresh_token': 'refresh:uid-of-a@x.com:rotated',
            'expires_in': '3600',
          }),
        );
        final int writes = storageB.writes;

        // A rotated refresh token would be stored: the storage holds a sign-out, which wins.
        await expectLater(
          tabB.getAccessToken(forceRefresh: true),
          throwsA(isA<FirebaseNoSignedInUserException>()),
        );

        expect(storageB.writes, writes);
        expect(shared.values[_key], isNull);
        expect(tabB.currentUser, isNull);
        shared.deliver();
        await settle();
        expect(tabB.currentUser, isNull);
        expect(storageB.writes, writes);
      },
    );

    test(
      'an update does not write over another user it has not heard of',
      () async {
        await signInBoth('a@x.com');
        shared.delivering = false;
        await tabA.signInWithEmailAndPassword(email: 'b@x.com', password: 'pw');
        final List<String?> states = <String?>[];
        tabB.authStateChanges().skip(1).listen((User? u) => states.add(u?.uid));
        await settle();
        backend.accounts['uid-of-a@x.com'] = <String, Object?>{
          ...?backend.accounts['uid-of-a@x.com'],
          'displayName': 'Ada',
        };
        final int writes = storageB.writes;

        await tabB.reload();
        await settle();

        expect(storageB.writes, writes);
        expect(tabB.uid, 'uid-of-b@x.com');
        expect(states, <String?>['uid-of-b@x.com']);
        expect(shared.values[_key], contains('uid-of-b@x.com'));
        shared.deliver();
      },
    );

    test('an update of the same user is still stored', () async {
      await signInBoth('a@x.com');
      backend.accounts['uid-of-a@x.com'] = <String, Object?>{
        ...?backend.accounts['uid-of-a@x.com'],
        'displayName': 'Ada',
      };
      final int writes = storageB.writes;
      await tabB.reload();
      expect(storageB.writes, writes + 1);
      expect(shared.values[_key], contains('Ada'));
      await settle();
      expect(tabA.currentUser!.displayName, 'Ada');
    });

    test(
      'an operation of the previous user does not land after a switch',
      () async {
        await signInBoth('a@x.com');
        await tabB.getAccessToken(forceRefresh: false);
        final Completer<http.Response> lookup = Completer<http.Response>();
        backend.on(
          'accounts:lookup',
          (Map<String, Object?> body) => lookup.future,
        );
        final Future<void> reloading = tabB.reload();
        await settle();

        await tabA.signOut();
        await settle();
        expect(tabB.currentUser, isNull);
        lookup.complete(
          jsonResponse(<String, Object?>{
            'users': <Object?>[
              <String, Object?>{
                'localId': 'uid-of-a@x.com',
                'displayName': 'Late',
              },
            ],
          }),
        );
        await reloading.then<void>((_) {}, onError: (Object _) {});

        expect(tabB.currentUser, isNull);
        expect(shared.values[_key], isNull);
      },
    );
  });

  // An update of the session in an observable storage is one conditional write (writeIf), whose
  // look at the storage and write are one step. Whatever this instance does while that step is
  // under way comes behind it in the lane of the storage key.
  group('while the conditional write of an update is under way', () {
    late Completer<void> gate;
    late int readsBefore;
    late Future<void> refreshing;

    /// Signs in in tab A, then starts a refresh that rotates the refresh token and holds the look
    /// of its conditional write.
    Future<void> holdRotation() async {
      await tabA.signInWithEmailAndPassword(email: 'a@x.com', password: 'pw');
      await settle();
      backend.on(
        'token',
        (Map<String, Object?> body) => jsonResponse(<String, Object?>{
          'id_token': idToken(
            'uid-of-a@x.com',
            expires: backend.clock.now.add(const Duration(hours: 1)),
            tag: 'rotation',
          ),
          'refresh_token': 'refresh:uid-of-a@x.com:rotated',
          'expires_in': '3600',
        }),
      );
      gate = Completer<void>();
      storageA.readGate = gate;
      readsBefore = storageA.reads;
      refreshing = tabA
          .getAccessToken(forceRefresh: true)
          .then<void>((_) {}, onError: (Object _) {});
      await _untilReads(storageA, readsBefore + 1);
    }

    void release() {
      storageA.readGate = null;
      gate.complete();
    }

    test('a sign-out deletes behind it: the storage ends empty', () async {
      await holdRotation();
      final Future<void> signingOut = tabA.signOut();
      await settle();
      // Signed out at once; the delete waits for its turn.
      expect(tabA.currentUser, isNull);

      release();
      await refreshing;
      await signingOut;
      await settle();

      expect(shared.values[_key], isNull);
      expect(tabA.currentUser, isNull);
    });

    test('a sign-in of another user is stored behind it', () async {
      await holdRotation();
      final Future<void> signingIn = tabA.signInWithEmailAndPassword(
        email: 'b@x.com',
        password: 'pw',
      );
      await settle();

      release();
      await refreshing;
      await signingIn;
      await settle();

      expect(shared.values[_key], contains('uid-of-b@x.com'));
      expect(tabA.uid, 'uid-of-b@x.com');
    });

    test('dispose lets it finish, over the session of the same user '
        'only', () async {
      await holdRotation();
      final int writeIfs = storageA.writeIfs;
      await tabA.dispose();

      release();
      await refreshing;
      await settle();

      // The step had started: it stores the newer token of the user whose session is there, and
      // nothing follows it.
      expect(storageA.writeIfs, writeIfs);
      expect(shared.values[_key], contains('uid-of-a@x.com'));
      expect(shared.values[_key], contains('rotated'));
    });

    test('a sign-out of another tab made before the look is not '
        'undone', () async {
      await tabA.signInWithEmailAndPassword(email: 'a@x.com', password: 'pw');
      await settle();
      // Tab A does not hear of it: only the condition stops the write.
      shared.delivering = false;
      await tabB.signOut();
      expect(shared.values[_key], isNull);

      await changeNameOf('uid-of-a@x.com', 'Ada');
      await tabA.reload();

      expect(shared.values[_key], isNull);
      expect(tabA.currentUser, isNull);
    });
  });

  // T11.
  group('an update of the stored session', () {
    late String sessionOfA;

    setUp(() async {
      await tabA.signInWithEmailAndPassword(email: 'a@x.com', password: 'pw');
      await settle();
      sessionOfA = shared.values[_key]!;
      // From here on tab A hears nothing: what it does follows from its own write alone.
      shared.delivering = false;
    });

    /// What another tab leaves in the storage, by name.
    Future<String?> leave(String what) async {
      switch (what) {
        case 'nothing':
          shared.values.remove(_key);
        case 'another user':
          await tabB.signInWithEmailAndPassword(
            email: 'b@x.com',
            password: 'pw',
          );
        case 'a value of another backend':
          shared.values[_key] = jsonEncode(<String, Object?>{
            ...jsonDecode(sessionOfA) as Map<String, Object?>,
            'backend': 'emulator:other-host:9099',
          });
        case 'a value this class did not write':
          shared.values[_key] = 'not a session';
      }
      return shared.values[_key];
    }

    void expectOutcome(String what, String? left, int writes) {
      // Never written over.
      expect(shared.values[_key], left);
      expect(storageA.writes, writes);
      switch (what) {
        case 'nothing':
          expect(tabA.currentUser, isNull);
        case 'another user':
          expect(tabA.uid, 'uid-of-b@x.com');
        default:
          // Neither written over nor taken over.
          expect(tabA.uid, 'uid-of-a@x.com');
      }
    }

    test('is stored through writeIf: one look and one write', () async {
      final int reads = storageA.reads;
      final int writes = storageA.writes;
      final int writeIfs = storageA.writeIfs;
      await changeNameOf('uid-of-a@x.com', 'Ada');

      await tabA.reload();

      expect(storageA.writeIfs, writeIfs + 1);
      expect(storageA.reads, reads + 1);
      expect(storageA.writes, writes + 1);
      expect(shared.values[_key], contains('Ada'));
    });

    for (final String what in <String>[
      'nothing',
      'another user',
      'a value of another backend',
      'a value this class did not write',
    ]) {
      test('over $what is not stored', () async {
        final String? left = await leave(what);
        final int writes = storageA.writes;
        await changeNameOf('uid-of-a@x.com', 'Ada');

        await tabA.reload();

        expectOutcome(what, left, writes);
      });

      test('over $what is not stored either after an update that '
          'failed', () async {
        storageA.sessionWriteError = StateError('storage refused');
        await changeNameOf('uid-of-a@x.com', 'Ada');
        await expectLater(tabA.reload(), throwsA(anything));
        storageA.sessionWriteError = null;
        expect(shared.values[_key], sessionOfA);

        final String? left = await leave(what);
        final int writes = storageA.writes;
        await changeNameOf('uid-of-a@x.com', 'Ada Lovelace');
        await tabA.reload();

        expectOutcome(what, left, writes);
      });
    }

    test('after an update that failed, the next one is stored over the '
        'session of the same user', () async {
      storageA.sessionWriteError = StateError('storage refused');
      await changeNameOf('uid-of-a@x.com', 'Ada');
      await expectLater(tabA.reload(), throwsA(anything));
      storageA.sessionWriteError = null;

      await changeNameOf('uid-of-a@x.com', 'Ada Lovelace');
      await tabA.reload();

      expect(shared.values[_key], contains('Ada Lovelace'));
      expect(tabA.uid, 'uid-of-a@x.com');
    });

    test('a found session whose delete is owed is not taken over', () async {
      // A sign-out whose delete fails: the delete of whatever is stored is owed.
      storageA.deleteError = StateError('storage refused');
      await expectLater(tabA.signOut(), throwsA(anything));
      expect(shared.values[_key], sessionOfA);
      // A sign-in whose write lands but reports a failure, and whose delete of the older session
      // fails too: still owed.
      storageA
        ..sessionWriteError = StateError('storage refused')
        ..landsAnyway = true;
      await expectLater(
        tabA.signInWithEmailAndPassword(email: 'b@x.com', password: 'pw'),
        throwsNotSaved(),
      );
      storageA
        ..sessionWriteError = null
        ..landsAnyway = false
        ..deleteError = null;
      expect(shared.values[_key], contains('uid-of-b@x.com'));
      // A read finds exactly this session: it counts as stored from here on.
      storageA.emitSpuriously(_key);
      await settle();
      expect(tabA.uid, 'uid-of-b@x.com');

      // The session of the failed sign-out is back in the storage.
      shared.values[_key] = sessionOfA;
      final int writes = storageA.writes;
      await changeNameOf('uid-of-b@x.com', 'Bea');
      await tabA.reload();

      expect(tabA.uid, 'uid-of-b@x.com');
      expect(shared.values[_key], sessionOfA);
      expect(storageA.writes, writes);
    });
  });

  // T9b on the VM: a sign-in that could not be stored is stored by the next token change without
  // a condition, as before; it never signs out and never takes over what the storage holds.
  group('a sign-in that could not be stored', () {
    for (final bool owed in <bool>[false, true]) {
      test(
        'is stored by the next refresh, over the session of another user '
        '(${owed ? 'the delete of the older session is owed' : 'the older session was deleted'})',
        () async {
          await tabB.signInWithEmailAndPassword(
            email: 'u@x.com',
            password: 'pw',
          );
          await settle();
          expect(tabA.uid, 'uid-of-u@x.com');
          shared.delivering = false;
          final List<String?> states = <String?>[];
          storageA.sessionWriteError = StateError('storage refused');
          if (owed) {
            storageA.deleteError = StateError('storage refused');
          }

          await expectLater(
            tabA.signInWithEmailAndPassword(email: 'v@x.com', password: 'pw'),
            throwsNotSaved(),
          );
          tabA.authStateChanges().listen((User? u) => states.add(u?.uid));
          expect(tabA.uid, 'uid-of-v@x.com');
          expect(
            shared.values[_key],
            owed ? contains('uid-of-u@x.com') : isNull,
          );
          storageA
            ..sessionWriteError = null
            ..deleteError = null;

          backend.on(
            'token',
            (Map<String, Object?> body) => jsonResponse(<String, Object?>{
              'id_token': idToken(
                'uid-of-v@x.com',
                expires: backend.clock.now.add(const Duration(hours: 1)),
                tag: 'rotation',
              ),
              'refresh_token': 'refresh:uid-of-v@x.com:rotated',
              'expires_in': '3600',
            }),
          );
          final int writeIfs = storageA.writeIfs;
          await tabA.getAccessToken(forceRefresh: true);
          await settle();

          expect(storageA.writeIfs, writeIfs, reason: 'a conditional write');
          expect(states.toSet(), <String?>{'uid-of-v@x.com'});
          expect(tabA.uid, 'uid-of-v@x.com');
          expect(shared.values[_key], contains('uid-of-v@x.com'));
          expect(shared.values[_key], contains('rotated'));
          final FirebaseAuth reloaded = backend.create(storage: shared.tab());
          addTearDown(reloaded.dispose);
          await reloaded.restore();
          expect(reloaded.uid, 'uid-of-v@x.com');
          // No delete is owed: a sign-out deletes once and completes.
          await tabA.signOut();
          expect(shared.values[_key], isNull);
        },
      );
    }
  });

  // Review F1. "Never stored" ends when the install write lands, whatever session object is
  // current by then, and it is decided when a write has its turn in the lane.
  group('a sign-in whose write is still under way', () {
    test('lands after an update replaced the session, and the update fails: '
        'a later update is conditional and does not undo a sign-out of '
        'another tab', () async {
      final Completer<void> gate = Completer<void>();
      storageA.writeGate = gate;
      final Future<void> signingIn = tabA
          .signInWithEmailAndPassword(email: 'a@x.com', password: 'pw')
          .then<void>((_) {}, onError: (Object _) {});
      await _untilWrites(storageA, 1);
      expect(tabA.uid, 'uid-of-a@x.com');
      storageA.writeGate = null;
      storageA.sessionWriteError = StateError('storage busy');
      await changeNameOf('uid-of-a@x.com', 'Ada');
      final Future<void> reloading = tabA.reload().then<void>(
        (_) {},
        onError: (Object _) {},
      );
      for (int i = 0; i < 50; i++) {
        await pump();
      }
      gate.complete();
      await signingIn;
      await reloading;
      await settle();
      storageA.sessionWriteError = null;
      // The install landed; the update behind it failed.
      expect(shared.values[_key], contains('uid-of-a@x.com'));
      expect(shared.values[_key], isNot(contains('Ada')));

      shared.delivering = false; // tab A does not hear the sign-out
      shared.values.remove(_key);
      final int writeIfs = storageA.writeIfs;
      await changeNameOf('uid-of-a@x.com', 'Ada Lovelace');
      await tabA.reload().then<void>((_) {}, onError: (Object _) {});
      await settle();
      expect(storageA.writeIfs, writeIfs + 1);
      expect(shared.values[_key], isNull);
      expect(tabA.currentUser, isNull);
    });

    test('lands: an update queued behind it is conditional at its turn, and '
        'takes over the sign-out another tab made meanwhile', () async {
      final Completer<void> gate = Completer<void>();
      storageA.writeGate = gate;
      final Future<void> signingIn = tabA
          .signInWithEmailAndPassword(email: 'a@x.com', password: 'pw')
          .then<void>((_) {}, onError: (Object _) {});
      await _untilWrites(storageA, 1);
      storageA.writeGate = null;
      shared.delivering = false;
      await changeNameOf('uid-of-a@x.com', 'Ada');
      // The storage is entered by the update only after the install; the sign-out of the other
      // tab lands in between.
      final Future<void> reloading = tabA.reload().then<void>(
        (_) {},
        onError: (Object _) {},
      );
      for (int i = 0; i < 50; i++) {
        await pump();
      }
      expect(storageA.writeIfs, 0, reason: 'the update waits in the lane');
      // Another tab signs out right after the install has landed, before the update has its turn.
      storageA.afterWrite = () => shared.values.remove(_key);
      gate.complete();
      await signingIn;
      await reloading;
      await settle();
      expect(storageA.writeIfs, 1);
      expect(shared.values[_key], isNull);
      expect(tabA.currentUser, isNull);
    });

    test('fails: an update queued behind it is written without a condition, '
        'and the user stays signed in', () async {
      await tabB.signInWithEmailAndPassword(email: 'u@x.com', password: 'pw');
      await settle();
      expect(tabA.uid, 'uid-of-u@x.com');
      shared.delivering = false;
      final Completer<void> gate = Completer<void>();
      storageA.writeGate = gate;
      final Future<void> signingIn = tabA
          .signInWithEmailAndPassword(email: 'v@x.com', password: 'pw')
          .then<void>((_) {}, onError: (Object _) {});
      await _untilWrites(storageA, 1);
      expect(tabA.uid, 'uid-of-v@x.com');
      storageA.writeGate = null;
      await changeNameOf('uid-of-v@x.com', 'Vera');
      final Future<void> reloading = tabA.reload().then<void>(
        (_) {},
        onError: (Object _) {},
      );
      for (int i = 0; i < 50; i++) {
        await pump();
      }
      gate.completeError(StateError('storage busy'));
      await signingIn;
      await reloading;
      await settle();
      expect(storageA.writeIfs, 0, reason: 'a conditional write');
      expect(tabA.uid, 'uid-of-v@x.com');
      expect(shared.values[_key], contains('uid-of-v@x.com'));
      expect(shared.values[_key], contains('Vera'));
    });

    // Recheck R1. The write of sign-in X is still in the storage when sign-in Y starts. When it
    // lands it says nothing about Y: Y's own write fails, so Y stays "never stored" and its next
    // update is written without a look. With a look, the update would find nothing and sign the
    // tab out.
    test('lands after another sign-in started, whose own write fails: the '
        'new user stays never stored, and its update is written without a '
        'condition', () async {
      shared.delivering = false;
      final Completer<void> gate = Completer<void>();
      storageA.writeGate = gate;
      final Future<void> signingInX = tabA
          .signInWithEmailAndPassword(email: 'x@x.com', password: 'pw')
          .then<void>((_) {}, onError: (Object _) {});
      await _untilWrites(storageA, 1);
      storageA.writeGate = null;
      storageA.sessionWriteError = StateError('storage busy');
      final Future<void> signingInY = tabA
          .signInWithEmailAndPassword(email: 'y@x.com', password: 'pw')
          .then<void>((_) {}, onError: (Object _) {});
      for (int i = 0; i < 50; i++) {
        await pump();
      }
      expect(tabA.uid, 'uid-of-y@x.com');
      gate.complete(); // X's write lands, then Y's has its turn and fails
      await signingInX;
      await signingInY;
      await settle();
      storageA.sessionWriteError = null;
      expect(tabA.uid, 'uid-of-y@x.com');
      expect(shared.values[_key], isNull, reason: 'X must not come back');

      final int writeIfs = storageA.writeIfs;
      await changeNameOf('uid-of-y@x.com', 'Yara');
      await tabA.reload();
      await settle();
      expect(storageA.writeIfs, writeIfs, reason: 'a conditional write');
      expect(tabA.uid, 'uid-of-y@x.com');
      expect(shared.values[_key], contains('uid-of-y@x.com'));
      expect(shared.values[_key], contains('Yara'));
    });
  });

  // _adoptStoredSession reads what another tab stored. A local change made while that read is
  // pending is newer than what the read returns.
  group('during the read that follows another tab', () {
    test(
      'a local sign-out is not undone by the value read before it',
      () async {
        await signInBoth('a@x.com');
        final Completer<void> gate = Completer<void>();
        storageB.readGate = gate;
        final int reads = storageB.reads;
        await tabA.signInWithEmailAndPassword(email: 'b@x.com', password: 'pw');
        await _untilReads(storageB, reads + 1);

        await tabB.signOut();
        expect(shared.values[_key], isNull);
        storageB.readGate = null;
        gate.complete();
        await settle();

        expect(tabB.currentUser, isNull);
        expect(shared.values[_key], isNull);
      },
    );

    test(
      'a local sign-in is not cancelled by the sign-out read before it',
      () async {
        await signInBoth('a@x.com');
        final Completer<void> gate = Completer<void>();
        storageB.readGate = gate;
        final int reads = storageB.reads;
        await tabA.signOut();
        await _untilReads(storageB, reads + 1);

        await tabB.signInWithEmailAndPassword(email: 'c@x.com', password: 'pw');
        expect(shared.values[_key], contains('uid-of-c@x.com'));
        storageB.readGate = null;
        gate.complete();
        await settle();

        expect(tabB.uid, 'uid-of-c@x.com');
        expect(shared.values[_key], contains('uid-of-c@x.com'));
      },
    );
  });

  test(
    'a storage that does not report changes is not read before an update',
    () async {
      final _CountingStorage plain = _CountingStorage();
      final FirebaseAuth auth = backend.create(storage: plain);
      addTearDown(auth.dispose);
      await auth.signInWithEmailAndPassword(email: 'a@x.com', password: 'pw');
      backend.accounts['uid-of-a@x.com'] = <String, Object?>{
        ...?backend.accounts['uid-of-a@x.com'],
        'displayName': 'Ada',
      };
      final int writes = plain.writes;

      await auth.reload();

      expect(plain.writes, writes + 1);
      expect(plain.reads, 0);
    },
  );

  // A change event that arrives while a write of this instance is pending: the storage still holds
  // the value before that write, and the fake does not order the read behind the write.
  group('while a local write is pending', () {
    test('a sign-out is not undone by the session still stored', () async {
      await signInBoth('a@x.com');
      final Completer<void> gate = Completer<void>();
      storageB.writeGate = gate;
      final int writes = storageB.writes;
      final Future<void> signingOut = tabB.signOut();
      await _untilWrites(storageB, writes + 1);
      expect(shared.values[_key], contains('uid-of-a@x.com'));

      storageB.emitSpuriously(_key);
      await settle();
      expect(tabB.currentUser, isNull);

      storageB.writeGate = null;
      gate.complete();
      await signingOut;
      await settle();

      expect(tabB.currentUser, isNull);
      expect(shared.values[_key], isNull);
    });

    test('a sign-in is not replaced by the session still stored', () async {
      await signInBoth('a@x.com');
      final Completer<void> gate = Completer<void>();
      storageB.writeGate = gate;
      final int writes = storageB.writes;
      final Future<void> signingIn = tabB.signInWithEmailAndPassword(
        email: 'c@x.com',
        password: 'pw',
      );
      await _untilWrites(storageB, writes + 1);
      expect(shared.values[_key], contains('uid-of-a@x.com'));

      storageB.emitSpuriously(_key);
      await settle();
      expect(tabB.uid, 'uid-of-c@x.com');

      storageB.writeGate = null;
      gate.complete();
      await signingIn;
      await settle();

      expect(tabB.uid, 'uid-of-c@x.com');
      expect(shared.values[_key], contains('uid-of-c@x.com'));
    });
  });

  group('the subscription', () {
    test('one listener per instance while it uses the storage', () async {
      expect(storageA.listeners, 1);
      expect(storageB.listeners, 1);
    });

    test('ends at dispose', () async {
      await tabB.dispose();
      expect(storageB.listeners, 0);
    });

    test(
      'moves with setStorage, and the old storage is no longer followed',
      () async {
        await signInBoth('a@x.com');
        final _SharedStorage other = _SharedStorage();
        final _Tab moved = other.tab();
        await tabB.setStorage(moved);
        expect(storageB.listeners, 0);
        expect(moved.listeners, 1);
        expect(tabB.uid, 'uid-of-a@x.com');
        // The move deleted the session from the shared storage, which tab A follows (as in JS,
        // where setPersistence removes the user from the persistence it leaves).
        await settle();
        expect(tabA.currentUser, isNull);

        // A sign-in in the old storage is not followed any more.
        shared.writeElsewhere(
          _key,
          '{"version":2,"uid":"u2","refreshToken":"r2"}',
        );
        await settle();
        expect(tabB.uid, 'uid-of-a@x.com');
        expect(tabA.uid, 'u2');

        // A change in the new storage is followed.
        other.writeElsewhere(_key, null);
        await settle();
        expect(tabB.currentUser, isNull);
      },
    );
  });
}
