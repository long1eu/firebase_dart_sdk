// The conditional write (`writeIf`) of the web storages and what FirebaseAuth does with it: an
// update (a refreshed or rotated token) is stored only over a session of the same user, in one
// step of the storage, so it cannot undo a sign-out or a sign-in of another user made in another
// tab; the first write of a sign-in stays unconditional.
//
// "Two tabs" are two storage objects with their own connections and channels. No poll helps: the
// interval is one hour.
//
//     dart test -p chrome test/browser/write_if_test.dart               # dart2js
//     dart test -p chrome -c dart2wasm test/browser/write_if_test.dart  # dart2wasm

@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';

import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import '../fakes.dart';
import '../harness.dart';
import 'idb_helpers.dart';

const String _key = 'firebase_auth_providers_dart:$apiKey';
const String _p = 'write_if_test:';
const String _markerSuffix = '.written-without-indexeddb';

/// The limit of a storage the test blocks for longer. The same storage also does writes that have
/// to succeed, so it leaves a slow machine time for those: with 200 ms the nightly run failed.
const Duration _short = Duration(seconds: 1);

String? _copy(String key) => web.window.localStorage.getItem('$_p$key');

String? _marker(String key) =>
    web.window.localStorage.getItem('$_p$key$_markerSuffix');

int _databases = 0;
final List<String> _used = <String>[];

String _newDatabase() {
  final String name =
      'write_if_${DateTime.now().microsecondsSinceEpoch}_${_databases++}';
  _used.add(name);
  return name;
}

typedef _WriteIf = ({bool written, String? existing});

void main() {
  late FakeBackend backend;
  final List<FirebaseAuth> clients = <FirebaseAuth>[];
  final List<Future<void> Function()> closers = <Future<void> Function()>[];

  FirebaseAuth client(AuthStorage storage) {
    final FirebaseAuth auth = backend.create(storage: storage);
    clients.add(auth);
    return auth;
  }

  IndexedDbAuthStorage plain(String name, {Duration? limit}) {
    final IndexedDbAuthStorage storage = IndexedDbAuthStorage(
      databaseName: name,
      requestTimeout: limit ?? IndexedDbAuthStorage.defaultRequestTimeout,
      pollInterval: const Duration(hours: 1),
    );
    closers.add(storage.close);
    return storage;
  }

  BestWebAuthStorage onIndexedDb(String name, {Duration? limit}) {
    final BestWebAuthStorage best = BestWebAuthStorage.forTesting(
      localStoragePrefix: _p,
      indexedDb: IndexedDbAuthStorage(
        databaseName: name,
        requestTimeout: limit ?? IndexedDbAuthStorage.defaultRequestTimeout,
        pollInterval: const Duration(hours: 1),
      ),
      indexedDbAvailable: () async => true,
    );
    closers.add(best.close);
    return best;
  }

  BestWebAuthStorage onLocal(String name) {
    final BestWebAuthStorage best = BestWebAuthStorage.forTesting(
      localStoragePrefix: _p,
      databaseName: name,
      indexedDbAvailable: () async => false,
    );
    closers.add(best.close);
    return best;
  }

  BestWebAuthStorage inMemory(String name) => BestWebAuthStorage.forTesting(
    localStoragePrefix: _p,
    databaseName: name,
    indexedDbAvailable: () async => false,
    localStorageAvailable: () => false,
  );

  void rotateTokens() {
    int rotations = 0;
    backend.on('token', (Map<String, Object?> body) {
      final String uid = (body['refresh_token']! as String).split(':')[1];
      rotations++;
      return jsonResponse(<String, Object?>{
        'id_token': idToken(
          uid,
          expires: backend.clock.now.add(const Duration(hours: 1)),
          tag: 'rotation$rotations',
        ),
        'refresh_token': 'refresh:$uid:rotated-$rotations',
        'expires_in': '3600',
      });
    });
  }

  Future<void> refresh(FirebaseAuth auth) =>
      auth.getAccessToken(forceRefresh: true).then<void>((_) {});

  setUp(() => backend = FakeBackend());

  tearDown(() async {
    undoPatches();
    for (final FirebaseAuth auth in clients) {
      await auth.dispose();
    }
    clients.clear();
    for (final Future<void> Function() close in closers) {
      await close();
    }
    closers.clear();
    for (final String name in _used) {
      await deleteDatabase(name);
    }
    _used.clear();
    for (final String key in ownKeys(_p)) {
      web.window.localStorage.removeItem(key);
    }
  });

  group('T7 one transaction', () {
    test('(i) writeIf looks and writes in one readwrite transaction', () async {
      final String name = _newDatabase();
      final IndexedDbAuthStorage storage = plain(name);
      await storage.write('k', 'v0');
      final List<String> modes = recordTransactions(name);
      expect(
        await storage.writeIf(
          'k',
          'v1',
          (String? existing) => existing == 'v0',
        ),
        (written: true, existing: 'v0'),
      );
      expect(modes, <String>['readwrite']);
    });

    test('(i) a refresh with a rotated token is one readwrite '
        'transaction', () async {
      final String name = _newDatabase();
      final FirebaseAuth tab = client(plain(name));
      await tab.restore();
      await tab.signInWithEmailAndPassword(email: 'a@x.com', password: 'pw');
      rotateTokens();
      final List<String> modes = recordTransactions(name);
      await refresh(tab);
      expect(modes, <String>['readwrite']);
      expect(await getRaw(name, _key), contains('rotated-1'));
    });

    // (ii) Scenario (a), ordered by the lock queue of the browser: A's step is created first, B's
    // delete second, and both run when the store is released.
    test('(ii) a sign-out queued behind a refresh of another tab is not '
        'undone', () async {
      final String name = _newDatabase();
      final FirebaseAuth tabA = client(plain(name));
      await tabA.restore();
      await tabA.signInWithEmailAndPassword(email: 'a@x.com', password: 'pw');
      // Tab B is its storage only: two clients in one page share the lane of the storage key, which
      // would hold tab B's delete back before it reaches IndexedDB. Two real tabs share nothing.
      final AuthStorage tabB = plain(name);
      expect(await tabB.read(_key), isNotNull);
      rotateTokens();

      final void Function() release = await holdStore(name);
      final List<String> modes = recordTransactions(name);
      final Future<void> refreshing = refresh(tabA);
      await until(() => modes.isNotEmpty, 'the transaction of tab A');
      final Future<void> signingOut = Future<void>.value(
        tabB.write(_key, null),
      );
      await until(() => modes.length >= 2, 'the transaction of tab B');
      release();
      await refreshing;
      await signingOut;

      await pause(300);
      expect(await getRaw(name, _key), isNull, reason: 'the session is back');
      await until(() => tabA.currentUser == null, 'tab A to sign out');
      final FirebaseAuth reloaded = client(plain(name));
      await reloaded.restore();
      expect(reloaded.currentUser, isNull);
    });
  });

  // T8b, the `writeIf` half (the `write` half is P1 of marker_windows_test.dart).
  for (final int wait in <int>[100, 10, 600]) {
    test('T8b a conditional write in flight when another tab marks the key as '
        'signed out answers "not written" (after $wait ms)', () async {
      final String name = _newDatabase();
      final BestWebAuthStorage tabA = onIndexedDb(name);
      final BestWebAuthStorage tabB = onLocal(name);
      await tabA.write('k', 'session-1');

      final void Function() release = await holdStore(name);
      final Future<_WriteIf> inFlight = tabA.writeIf(
        'k',
        'session-2',
        (String? existing) => existing == 'session-1',
      );
      await pause(wait);
      await tabB.write('k', null);
      release();
      expect(await inFlight, (written: false, existing: null));
      expect(_copy('k'), isNull, reason: 'the copy was written again');
      await tabB.close();
      await until(
        () async => await getRaw(name, 'k') == null && _marker('k') == null,
        'the key to end empty and unmarked',
      );
      expect(_copy('k'), isNull);
    });
  }

  // T9a. Scenario (c): the update that failed is not written later without a look. Tab A cannot
  // hear tab B (no BroadcastChannel while its storage is made), so only the condition stops it.
  for (final (String what, AuthStorage Function(String, {Duration? limit}) make)
      in <(String, AuthStorage Function(String, {Duration? limit}))>[
        ('IndexedDbAuthStorage', plain),
        ('BestWebAuthStorage', onIndexedDb),
      ]) {
    test('T9a an update that failed does not undo a later sign-out of '
        'another tab ($what)', () async {
      final String name = _newDatabase();
      final void Function() hear = hideBroadcastChannel();
      final FirebaseAuth tabA = client(make(name, limit: _short));
      await tabA.restore();
      await tabA.signInWithEmailAndPassword(email: 'a@x.com', password: 'pw');
      hear();
      rotateTokens();

      final void Function() release = await holdStore(name);
      await expectLater(refresh(tabA), throwsA(anything));
      expect(tabA.uid, 'uid-of-a@x.com');
      release();
      await pause(100);

      final FirebaseAuth tabB = client(make(name));
      await tabB.restore();
      expect(tabB.uid, 'uid-of-a@x.com');
      await tabB.signOut();
      expect(await getRaw(name, _key), isNull);

      await refresh(tabA).then<void>((_) {}, onError: (Object _) {});
      expect(await getRaw(name, _key), isNull, reason: 'the session is back');
      expect(tabA.currentUser, isNull);
    });
  }

  // T9b. B1: a sign-in whose first write failed is stored without a condition by the next
  // refresh, whatever the storage holds. It pins what main does.
  for (final bool owed in <bool>[false, true]) {
    test(
      'T9b a sign-in that was not saved is stored by the next refresh '
      '(the delete of the older session ${owed ? 'is owed' : 'succeeds'})',
      () async {
        final String name = _newDatabase();
        final void Function() hear = hideBroadcastChannel();
        final FirebaseAuth tabA = client(plain(name, limit: _short));
        await tabA.restore();
        hear();
        final FirebaseAuth tabB = client(plain(name));
        await tabB.restore();
        await tabB.signInWithEmailAndPassword(email: 'u@x.com', password: 'pw');
        await tabB.dispose();

        final List<String?> states = <String?>[];
        void Function() release;
        if (owed) {
          // Held past the write and past the delete of the older session.
          release = await holdStore(name);
        } else {
          // Only the write fails.
          release = requestsThrow(name, <String>['put'], 'UnknownError');
        }
        await expectLater(
          tabA.signInWithEmailAndPassword(email: 'v@x.com', password: 'pw'),
          throwsNotSaved(),
        );
        tabA.authStateChanges().listen((User? user) => states.add(user?.uid));
        expect(
          await getRaw(name, _key).timeout(_short, onTimeout: () => 'held'),
          owed ? 'held' : isNull,
        );
        release();
        rotateTokens();

        await refresh(tabA);
        await pause(300);
        expect(states.toSet(), <String?>{'uid-of-v@x.com'});
        final String? stored = await getRaw(name, _key);
        expect(stored, contains('uid-of-v@x.com'));
        expect(stored, contains('rotated-1'));
        final FirebaseAuth reloaded = client(plain(name));
        await reloaded.restore();
        expect(reloaded.uid, 'uid-of-v@x.com');
        expect(tabA.uid, 'uid-of-v@x.com');
      },
    );
  }

  group('T10 writeIf', () {
    for (final (String what, ObservableAuthStorage Function(String) make)
        in <(String, ObservableAuthStorage Function(String))>[
          ('IndexedDbAuthStorage', plain),
          ('WebAuthStorage', (String _) => WebAuthStorage.local(prefix: _p)),
          ('BestWebAuthStorage on IndexedDB', onIndexedDb),
          ('BestWebAuthStorage on localStorage', onLocal),
          ('BestWebAuthStorage in memory', inMemory),
        ]) {
      test('$what: writes when the condition holds, else leaves the value '
          'and answers what it found', () async {
        final ObservableAuthStorage storage = make(_newDatabase());
        expect(
          await storage.writeIf(
            'k',
            'v1',
            (String? existing) => existing == null,
          ),
          (written: true, existing: null),
        );
        expect(await storage.read('k'), 'v1');
        expect(
          await storage.writeIf(
            'k',
            'v2',
            (String? existing) => existing == 'v1',
          ),
          (written: true, existing: 'v1'),
        );
        expect(await storage.read('k'), 'v2');
        expect(
          await storage.writeIf(
            'k',
            'v3',
            (String? existing) => existing == 'v1',
          ),
          (written: false, existing: 'v2'),
        );
        expect(await storage.read('k'), 'v2');
        expect(
          await storage.writeIf('other', 'v3', (String? existing) => false),
          (written: false, existing: null),
        );
        expect(await storage.read('other'), isNull);
      });

      test('$what: a condition that throws writes nothing', () async {
        final ObservableAuthStorage storage = make(_newDatabase());
        await storage.write('k', 'v1');
        await expectLater(
          storage.writeIf('k', 'v2', (String? _) => throw StateError('no')),
          throwsA(anything),
        );
        expect(await storage.read('k'), 'v1');
        // The storage works on.
        await storage.write('k', 'v3');
        expect(await storage.read('k'), 'v3');
      });
    }

    test('a stored value that is not a string is given as null', () async {
      final String name = _newDatabase();
      final IndexedDbAuthStorage storage = plain(name);
      await putRaw(name, 'k', 7.toJS);
      final List<String?> seen = <String?>[];
      expect(
        await storage.writeIf('k', 'v', (String? existing) {
          seen.add(existing);
          return true;
        }),
        (written: true, existing: null),
      );
      expect(seen, <String?>[null]);
      expect(await storage.read('k'), 'v');
    });

    test('the condition is asked again when the browser aborts the '
        'transaction once', () async {
      final String name = _newDatabase();
      final IndexedDbAuthStorage storage = plain(name);
      await storage.write('k', 'v0');
      requestsAbort(1);
      int asked = 0;
      final _WriteIf result = await storage.writeIf('k', 'v1', (
        String? existing,
      ) {
        asked++;
        return existing == 'v0';
      });
      expect(result, (written: true, existing: 'v0'));
      // The first run was aborted at its get, before the condition, or after it.
      expect(asked, inInclusiveRange(1, 2));
      expect(await storage.read('k'), 'v1');
    });

    test(
      'a store held past the limit throws, and nothing is written',
      () async {
        final String name = _newDatabase();
        final IndexedDbAuthStorage storage = plain(name, limit: _short);
        await storage.write('k', 'v0');
        final void Function() release = await holdStore(name);
        await expectLater(
          storage.writeIf('k', 'v1', (String? _) => true),
          throwsA(isA<IndexedDbTimeoutException>()),
        );
        release();
        await pause(100);
        expect(await getRaw(name, 'k'), 'v0');
      },
    );

    test('a conditional write and a delete of two connections end as their '
        'order says', () async {
      for (final bool writeFirst in <bool>[true, false]) {
        final String name = _newDatabase();
        final IndexedDbAuthStorage a = plain(name);
        final IndexedDbAuthStorage b = plain(name);
        await a.write('k', 'v0');
        await b.read('k');
        final void Function() release = await holdStore(name);
        final List<String> modes = recordTransactions(name);
        late Future<_WriteIf> writing;
        late Future<void> deleting;
        void write() => writing = a.writeIf(
          'k',
          'v1',
          (String? existing) => existing == 'v0',
        );
        void delete() => deleting = b.write('k', null);
        writeFirst ? write() : delete();
        await until(() => modes.isNotEmpty, 'the first transaction');
        writeFirst ? delete() : write();
        await until(() => modes.length >= 2, 'the second transaction');
        release();
        await deleting;
        expect(
          await writing,
          writeFirst
              ? (written: true, existing: 'v0')
              : (written: false, existing: null),
        );
        expect(
          await getRaw(name, 'k'),
          isNull,
          reason: 'write first: $writeFirst',
        );
      }
    });
  });

  // T23. A timeout is "unknown": the limit ends while the write is committing, and it lands.
  test('T23 an update reported as timed out that landed is found at the next '
      'refresh, and the tab stays signed in', () async {
    final String name = _newDatabase();
    final FirebaseAuth tab = client(plain(name, limit: _short));
    await tab.restore();
    await tab.signInWithEmailAndPassword(email: 'a@x.com', password: 'pw');
    rotateTokens();
    final List<String?> states = <String?>[];
    tab.authStateChanges().listen((User? user) => states.add(user?.uid));

    putOutlastsTheLimit(name, _key, 1500);
    await expectLater(refresh(tab), throwsA(anything));
    await until(
      () async => (await getRaw(name, _key))?.contains('rotated-1') ?? false,
      'the write that was reported as timed out to land',
    );
    expect(tab.uid, 'uid-of-a@x.com');

    await refresh(tab);
    expect(await getRaw(name, _key), contains('rotated-2'));
    expect(tab.uid, 'uid-of-a@x.com');
    expect(states.toSet(), <String?>{'uid-of-a@x.com'});
    // Saved: a reload has the newest token.
    final FirebaseAuth reloaded = client(plain(name));
    await reloaded.restore();
    expect(reloaded.refreshToken, 'refresh:uid-of-a@x.com:rotated-2');
  });
}
