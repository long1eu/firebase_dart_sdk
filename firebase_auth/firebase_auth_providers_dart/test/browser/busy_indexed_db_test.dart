// An IndexedDB that is there but does not answer (a held store, an open that waits, a request
// that fails) at the start of a tab, and what BestWebAuthStorage and FirebaseAuth do then: the
// store stays IndexedDB, a session there is not hidden, and a sign-in or a sign-out made
// meanwhile is recorded in localStorage under the marker, so the next load gets it.
//
// The probe is the real one unless a test says so. No poll helps: the interval is one hour.
//
//     dart test -p chrome test/browser/busy_indexed_db_test.dart               # dart2js
//     dart test -p chrome -c dart2wasm test/browser/busy_indexed_db_test.dart  # dart2wasm

@TestOn('browser')
library;

import 'dart:async';

import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import '../harness.dart';
import 'idb_helpers.dart';

const String _key = 'firebase_auth_providers_dart:$apiKey';
const String _p = 'busy_indexed_db_test:';
const String _markerSuffix = '.written-without-indexeddb';
const Duration _short = Duration(milliseconds: 200);

String? _copy(String key) => web.window.localStorage.getItem('$_p$key');

String? _marker(String key) =>
    web.window.localStorage.getItem('$_p$key$_markerSuffix');

int _databases = 0;
final List<String> _used = <String>[];

String _newDatabase() {
  final String name =
      'busy_idb_${DateTime.now().microsecondsSinceEpoch}_${_databases++}';
  _used.add(name);
  return name;
}

void main() {
  late FakeBackend backend;
  final List<FirebaseAuth> clients = <FirebaseAuth>[];
  final List<Future<void> Function()> closers = <Future<void> Function()>[];

  FirebaseAuth client(AuthStorage storage) {
    final FirebaseAuth auth = backend.create(storage: storage);
    clients.add(auth);
    return auth;
  }

  /// A load of the page: the real probe decides.
  BestWebAuthStorage load(
    String name, {
    Duration limit = _short,
    bool Function()? localStorageAvailable,
  }) {
    final BestWebAuthStorage best = BestWebAuthStorage.forTesting(
      localStoragePrefix: _p,
      indexedDb: IndexedDbAuthStorage(
        databaseName: name,
        requestTimeout: limit,
        pollInterval: const Duration(hours: 1),
      ),
      localStorageAvailable: localStorageAvailable,
    );
    closers.add(best.close);
    return best;
  }

  /// IndexedDB holds the session of [email], and nothing else is left of the tab that stored it.
  Future<void> seed(String name, String email) async {
    final IndexedDbAuthStorage storage = IndexedDbAuthStorage(
      databaseName: name,
    );
    final FirebaseAuth auth = backend.create(storage: storage);
    await auth.restore();
    await auth.signInWithEmailAndPassword(email: email, password: 'pw');
    await auth.dispose();
    await storage.close();
  }

  /// The tab is closed.
  Future<void> closeTab(FirebaseAuth auth, BestWebAuthStorage storage) async {
    clients.remove(auth);
    await auth.dispose();
    await storage.close();
  }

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

  test('T12 a probe that times out keeps IndexedDB, and a read fails instead '
      'of answering "no session"', () async {
    final String name = _newDatabase();
    await seed(name, 'u@x.com');
    final void Function() release = await holdStore(name);
    final BestWebAuthStorage storage = load(name);
    expect(await storage.kind, WebAuthStorageKind.indexedDb);
    await expectLater(
      storage.read(_key),
      throwsA(isA<IndexedDbTimeoutException>()),
    );
    expect(ownKeys(_p), isEmpty);
    release();
    expect(await storage.read(_key), contains('uid-of-u@x.com'));
  });

  for (final bool released in <bool>[true, false]) {
    test('T13 a busy start fails the restore, and a sign-out made then holds '
        'at the next load (the store is '
        '${released ? 'released' : 'never released'})', () async {
      final String name = _newDatabase();
      await seed(name, 'u@x.com');
      final void Function() release = await holdStore(name);
      final BestWebAuthStorage storage = load(name);
      final FirebaseAuth tab = client(storage);
      await expectLater(tab.restore(), throwsA(anything));
      expect(tab.currentUser, isNull);
      await tab.signOut();
      await closeTab(tab, storage);
      if (released) {
        release();
      }

      final BestWebAuthStorage next = load(name);
      final FirebaseAuth reloaded = client(next);
      await reloaded.restore();
      expect(reloaded.currentUser, isNull, reason: 'the session is back');
      if (released) {
        await until(
          () async => _marker(_key) == null && await getRaw(name, _key) == null,
          'the sign-out to be settled in IndexedDB',
          seconds: 5,
        );
      }
    });
  }

  test('T14 a store that is busy only during the probe does not cost the '
      'session', () async {
    final String name = _newDatabase();
    await seed(name, 'u@x.com');
    final void Function() release = await holdStore(name);
    final BestWebAuthStorage storage = load(name);
    expect(await storage.kind, WebAuthStorageKind.indexedDb);
    release();
    final FirebaseAuth tab = client(storage);
    await tab.restore();
    expect(tab.uid, 'uid-of-u@x.com');
    expect(ownKeys(_p), isEmpty);
  });

  test('T15 an open that waits behind a deletion and times out keeps '
      'IndexedDB', () async {
    final String name = _newDatabase();
    await seed(name, 'u@x.com');
    final void Function() release = await blockOpens(name);
    final BestWebAuthStorage storage = load(name);
    expect(await storage.kind, WebAuthStorageKind.indexedDb);
    release();
  });

  for (final bool released in <bool>[true, false]) {
    test('T16 a sign-in at a busy start is kept, and the older session does '
        'not come back (the store is '
        '${released ? 'released' : 'never released'})', () async {
      final String name = _newDatabase();
      await seed(name, 'u@x.com');
      final void Function() release = await holdStore(name);
      final BestWebAuthStorage storage = load(name);
      final FirebaseAuth tab = client(storage);
      await tab.restore().then<void>((_) {}, onError: (Object _) {});
      await tab.signInWithEmailAndPassword(email: 'v@x.com', password: 'pw');
      expect(tab.uid, 'uid-of-v@x.com');
      expect(await storage.kind, WebAuthStorageKind.indexedDb);
      await closeTab(tab, storage);
      if (released) {
        release();
      }

      final BestWebAuthStorage next = load(name);
      final FirebaseAuth reloaded = client(next);
      await reloaded.restore();
      expect(reloaded.uid, 'uid-of-v@x.com');
      if (released) {
        await until(
          () async =>
              _marker(_key) == null &&
              ((await getRaw(name, _key))?.contains('uid-of-v@x.com') ?? false),
          'the sign-in to be settled in IndexedDB',
          seconds: 5,
        );
      }
    });
  }

  for (final bool released in <bool>[true, false]) {
    test('T18 a sign-out while IndexedDB is busy completes and holds at the '
        'next load (the store is '
        '${released ? 'released' : 'never released'})', () async {
      final String name = _newDatabase();
      final BestWebAuthStorage storage = load(name);
      final FirebaseAuth tab = client(storage);
      await tab.restore();
      await tab.signInWithEmailAndPassword(email: 'u@x.com', password: 'pw');
      expect(await getRaw(name, _key), isNotNull);

      final void Function() release = await holdStore(name);
      final Stopwatch watch = Stopwatch()..start();
      await tab.signOut();
      expect(watch.elapsed, lessThan(_short * 3));
      await closeTab(tab, storage);
      if (released) {
        release();
      }

      final FirebaseAuth reloaded = client(load(name));
      await reloaded.restore();
      expect(reloaded.currentUser, isNull, reason: 'the session is back');
    });
  }

  group('T25 the marker of a sign-out whose delete failed is lost (the app '
      'clears localStorage)', () {
    /// What `localStorage.clear()` does to this storage.
    void clearLocalStorage() {
      for (final String key in ownKeys(_p)) {
        web.window.localStorage.removeItem(key);
      }
    }

    /// Time for a settle that is tried again: until a `readwrite` transaction is made after
    /// [from] in [modes], or a few seconds have passed.
    Future<void> nextSettle(List<String> modes, int from) async {
      final DateTime end = DateTime.now().add(const Duration(seconds: 4));
      while (!modes.skip(from).contains('readwrite') &&
          DateTime.now().isBefore(end)) {
        await pause(10);
      }
      await pause(200);
    }

    test('the session is still deleted once IndexedDB answers, and the next '
        'load is signed out', () async {
      final String name = _newDatabase();
      final BestWebAuthStorage storage = load(name);
      final FirebaseAuth tab = client(storage);
      await tab.restore();
      await tab.signInWithEmailAndPassword(email: 'u@x.com', password: 'pw');
      expect(await getRaw(name, _key), isNotNull);

      final void Function() release = await holdStore(name);
      await tab.signOut();
      expect(_marker(_key), isNotNull);
      clearLocalStorage();
      release();

      await until(
        () async => await getRaw(name, _key) == null,
        'the session to be deleted from IndexedDB',
        seconds: 10,
      );
      expect(ownKeys(_p), isEmpty);
      await closeTab(tab, storage);
      final FirebaseAuth reloaded = client(load(name));
      await reloaded.restore();
      expect(reloaded.currentUser, isNull, reason: 'the session is back');
    });

    test('a read before the delete is done answers "signed out"', () async {
      final String name = _newDatabase();
      final BestWebAuthStorage storage = load(name);
      final FirebaseAuth tab = client(storage);
      await tab.restore();
      await tab.signInWithEmailAndPassword(email: 'u@x.com', password: 'pw');

      final void Function() lift = requestsThrow(name, <String>[
        'delete',
      ], 'UnknownError');
      await tab.signOut();
      expect(_marker(_key), isNotNull);
      clearLocalStorage();
      expect(await getRaw(name, _key), isNotNull);
      expect(await storage.read(_key), isNull);
      final ({bool written, String? existing}) update = await storage.writeIf(
        _key,
        'an update',
        (String? existing) => existing != null,
      );
      expect(update, (written: false, existing: null));

      lift();
      await until(
        () async => await getRaw(name, _key) == null,
        'the session to be deleted from IndexedDB',
        seconds: 10,
      );
      expect(await storage.read(_key), isNull);
      expect(ownKeys(_p), isEmpty);
    });

    test('a sign-in of this tab made after it is not deleted', () async {
      final String name = _newDatabase();
      final BestWebAuthStorage storage = load(name);
      final FirebaseAuth tab = client(storage);
      await tab.restore();
      await tab.signInWithEmailAndPassword(email: 'u@x.com', password: 'pw');

      final void Function() lift = requestsThrow(name, <String>[
        'delete',
      ], 'UnknownError');
      await tab.signOut();
      expect(_marker(_key), isNotNull);
      clearLocalStorage();
      final List<String> modes = recordTransactions(name);
      await tab.signInWithEmailAndPassword(email: 'v@x.com', password: 'pw');
      final int from = modes.length;
      expect(await getRaw(name, _key), contains('uid-of-v@x.com'));
      lift();
      await nextSettle(modes, from);

      expect(await getRaw(name, _key), contains('uid-of-v@x.com'));
      expect(await storage.read(_key), contains('uid-of-v@x.com'));
      await closeTab(tab, storage);
      final FirebaseAuth reloaded = client(load(name));
      await reloaded.restore();
      expect(reloaded.uid, 'uid-of-v@x.com');
    });

    test('the same session written again by this tab is not deleted', () async {
      final String name = _newDatabase();
      final BestWebAuthStorage storage = load(name);
      await storage.write(_key, 'session 1');

      final void Function() lift = requestsThrow(name, <String>[
        'delete',
      ], 'UnknownError');
      await storage.write(_key, null);
      expect(_marker(_key), isNotNull);
      clearLocalStorage();
      final List<String> modes = recordTransactions(name);
      await storage.write(_key, 'session 1');
      final int from = modes.length;
      lift();
      await nextSettle(modes, from);

      expect(await getRaw(name, _key), 'session 1');
      expect(await storage.read(_key), 'session 1');
    });

    test('a sign-in of another tab made after it is not deleted', () async {
      final String name = _newDatabase();
      final String elsewhere = _newDatabase();
      await seed(elsewhere, 'v@x.com');
      final String newer = (await getRaw(elsewhere, _key))!;
      final BestWebAuthStorage storage = load(name);
      final FirebaseAuth tab = client(storage);
      await tab.restore();
      await tab.signInWithEmailAndPassword(email: 'u@x.com', password: 'pw');

      final void Function() lift = requestsThrow(name, <String>[
        'delete',
      ], 'UnknownError');
      await tab.signOut();
      expect(_marker(_key), isNotNull);
      clearLocalStorage();
      // The other tab finds no marker, and writes to IndexedDB.
      final List<String> modes = recordTransactions(name);
      await putRawString(name, _key, newer);
      final int from = modes.length;
      lift();
      await nextSettle(modes, from);

      expect(await getRaw(name, _key), newer);
      expect(await storage.read(_key), newer);
      await closeTab(tab, storage);
      final FirebaseAuth reloaded = client(load(name));
      await reloaded.restore();
      expect(reloaded.uid, 'uid-of-v@x.com');
    });
  });

  group('T21 a probe that fails with', () {
    for (final (String what, void Function() Function(String name) inject)
        in <(String, void Function() Function(String))>[
          (
            'QuotaExceededError at its put',
            (String name) =>
                requestsThrow(name, <String>['put'], 'QuotaExceededError'),
          ),
          (
            'UnknownError at its put',
            (String name) =>
                requestsThrow(name, <String>['put'], 'UnknownError'),
          ),
          (
            'VersionError at the open',
            (String name) => opensFail(name, 'VersionError', sync: false),
          ),
          (
            'InvalidStateError at its transaction',
            (String name) => transactionsThrow(name, 'InvalidStateError'),
          ),
        ]) {
      test('$what keeps IndexedDB and the session there', () async {
        final String name = _newDatabase();
        await seed(name, 'u@x.com');
        final void Function() lift = inject(name);
        final BestWebAuthStorage storage = load(name);
        expect(await storage.kind, WebAuthStorageKind.indexedDb);
        expect(ownKeys(_p), isEmpty);
        lift();
        final FirebaseAuth tab = client(storage);
        await tab.restore();
        expect(tab.uid, 'uid-of-u@x.com');
        expect(_marker(_key), isNull);
      });
    }
  });

  group('G2 without IndexedDB', () {
    for (final (String what, void Function(String name) remove)
        in <(String, void Function(String))>[
          ('no indexedDB on the global', (String _) => hideIndexedDb()),
          (
            'an open that throws SecurityError',
            (String name) => opensFail(name, 'SecurityError'),
          ),
          (
            'an open that fails with SecurityError',
            (String name) => opensFail(name, 'SecurityError', sync: false),
          ),
          (
            'an open that throws InvalidStateError',
            (String name) => opensFail(name, 'InvalidStateError'),
          ),
          (
            'an open that fails with InvalidStateError',
            (String name) => opensFail(name, 'InvalidStateError', sync: false),
          ),
        ]) {
      test('$what: localStorage, and writes and a sign-out do not '
          'throw', () async {
        final String name = _newDatabase();
        remove(name);
        final BestWebAuthStorage storage = load(name);
        expect(await storage.kind, WebAuthStorageKind.localStorage);
        final FirebaseAuth tab = client(storage);
        await tab.restore();
        await tab.signInWithEmailAndPassword(email: 'u@x.com', password: 'pw');
        expect(_copy(_key), contains('uid-of-u@x.com'));
        expect(_marker(_key), isNotNull);
        await tab.signOut();
        expect(_copy(_key), isNull);
        expect(_marker(_key), isNotNull);
      });

      test('$what and no localStorage: memory', () async {
        final String name = _newDatabase();
        remove(name);
        final BestWebAuthStorage storage = load(
          name,
          localStorageAvailable: () => false,
        );
        expect(await storage.kind, WebAuthStorageKind.memory);
        final FirebaseAuth tab = client(storage);
        await tab.restore();
        await tab.signInWithEmailAndPassword(email: 'u@x.com', password: 'pw');
        await tab.signOut();
        expect(ownKeys(_p), isEmpty);
      });
    }
  });

  test('G3 without localStorage a sign-in at a busy start is reported as not '
      'saved', () async {
    final String name = _newDatabase();
    await seed(name, 'u@x.com');
    await holdStore(name);
    final BestWebAuthStorage storage = load(
      name,
      localStorageAvailable: () => false,
    );
    final FirebaseAuth tab = client(storage);
    await tab.restore().then<void>((_) {}, onError: (Object _) {});
    await expectLater(
      tab.signInWithEmailAndPassword(email: 'v@x.com', password: 'pw'),
      throwsNotSaved(),
    );
    expect(tab.uid, 'uid-of-v@x.com');
    expect(ownKeys(_p), isEmpty);
  });
}
