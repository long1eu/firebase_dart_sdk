// The marker of BestWebAuthStorage (a key whose state is in localStorage) against writes that are
// under way, a page that ends in the middle of a sign-out, a settle that is overtaken, and a
// localStorage that refuses the marker. Each test states the safe outcome: a sign-out is not
// undone by the library's own writes, and a sign-in is not lost by them.
//
// "Two tabs" are two storage objects with their own connections and channels. A tab "without
// IndexedDB" is one whose probe failed on its load (`indexedDbAvailable: false`). No poll helps:
// the interval is one hour.
//
//     dart test -p chrome test/browser/marker_windows_test.dart               # dart2js
//     dart test -p chrome -c dart2wasm test/browser/marker_windows_test.dart  # dart2wasm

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
const String _p = 'marker_windows_test:';
const String _markerSuffix = '.written-without-indexeddb';
const Duration _short = Duration(milliseconds: 200);

String? _copy(String key) => web.window.localStorage.getItem('$_p$key');

String? _marker(String key) =>
    web.window.localStorage.getItem('$_p$key$_markerSuffix');

int _databases = 0;
final List<String> _used = <String>[];

String _newDatabase() {
  final String name =
      'marker_windows_${DateTime.now().microsecondsSinceEpoch}_${_databases++}';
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

  IndexedDbAuthStorage plain(String name, {Duration? limit}) =>
      IndexedDbAuthStorage(
        databaseName: name,
        requestTimeout: limit ?? IndexedDbAuthStorage.defaultRequestTimeout,
        pollInterval: const Duration(hours: 1),
      );

  /// A tab whose probe passed: IndexedDB.
  BestWebAuthStorage onIndexedDb(
    String name, {
    Duration? limit,
    IndexedDbAuthStorage? indexedDb,
  }) {
    final BestWebAuthStorage best = BestWebAuthStorage.forTesting(
      localStoragePrefix: _p,
      indexedDb: indexedDb ?? plain(name, limit: limit),
      indexedDbAvailable: () async => true,
    );
    closers.add(best.close);
    return best;
  }

  /// A tab whose probe failed on this load: localStorage, with the marker.
  BestWebAuthStorage onLocal(String name) {
    final BestWebAuthStorage best = BestWebAuthStorage.forTesting(
      localStoragePrefix: _p,
      databaseName: name,
      indexedDbAvailable: () async => false,
    );
    closers.add(best.close);
    return best;
  }

  /// The next load: the real probe decides.
  BestWebAuthStorage nextLoad(String name, {Duration? limit}) {
    final BestWebAuthStorage best = BestWebAuthStorage.forTesting(
      localStoragePrefix: _p,
      indexedDb: plain(name, limit: limit),
    );
    closers.add(best.close);
    return best;
  }

  /// Every refresh rotates the refresh token: `refresh:<uid>:rotated-<n>`.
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

  // P1 (and the `write` half of T8b). Storage level. A write of the IndexedDB tab is in flight
  // (queued behind another transaction) when a tab without IndexedDB signs out. The sign-out is
  // the later decision. No request fails.
  for (final int wait in <int>[100, 10, 600]) {
    test('P1 a fallback sign-out made while an IndexedDB write is in flight '
        'stays a sign-out (after $wait ms)', () async {
      final String name = _newDatabase();
      final BestWebAuthStorage tabA = onIndexedDb(name);
      final BestWebAuthStorage tabB = onLocal(name);
      await tabA.write('k', 'session-1');

      final void Function() release = await holdStore(name);
      final Future<void> inFlight = tabA.write('k', 'session-2');
      await pause(wait);
      await tabB.write('k', null); // the user signs out in the other tab
      release();
      await inFlight;
      await tabB.close(); // waits for the IndexedDB delete it started
      await pause(300);

      final List<String> keys = ownKeys(_p);
      final String? copy = _copy('k');
      final BestWebAuthStorage next = nextLoad(name);
      final String? restored = await next.read('k');
      printOnFailure('localStorage keys after: $keys, copy: $copy');
      expect(restored, isNull, reason: 'the next load restores a session');
      expect(copy, isNull, reason: 'the copy was written again');
      await until(
        () async => await getRaw(name, 'k') == null && _marker('k') == null,
        'the key to end empty and unmarked',
      );
    });
  }

  // P2. FirebaseAuth level. Tab A on IndexedDB and tab B on localStorage are signed in as the
  // same user. A refreshes with a rotated token while B signs out. Every IndexedDB request
  // succeeds.
  for (final int wait in <int>[200, 40, 900]) {
    test('P2 a rotated token in the IndexedDB tab does not undo the sign-out '
        'of a tab without IndexedDB (after $wait ms)', () async {
      final String name = _newDatabase();
      final BestWebAuthStorage storageA = onIndexedDb(name);
      final BestWebAuthStorage storageB = onLocal(name);
      final FirebaseAuth tabB = client(storageB);
      await tabB.restore();
      await tabB.signInWithEmailAndPassword(email: 'a@x.com', password: 'pw');
      await pause(300);
      final FirebaseAuth tabA = client(storageA);
      await tabA.restore(); // takes the marked state
      expect(tabA.uid, 'uid-of-a@x.com');
      await until(
        () async => _marker(_key) == null && await getRaw(name, _key) != null,
        'the marked sign-in to reach IndexedDB',
      );
      rotateTokens();

      final void Function() release = await holdStore(name);
      final Future<void> refresh = tabA
          .getAccessToken(forceRefresh: true)
          .then<void>((_) {}, onError: (Object _) {});
      await pause(wait); // A's storage step is queued behind the held store
      await tabB.signOut();
      release();
      await refresh;
      await pause(500);

      printOnFailure('localStorage keys after: ${ownKeys(_p)}');
      printOnFailure('copy holds rotated: ${_copy(_key)?.contains('rotated')}');

      // The next load, with IndexedDB and without it.
      final FirebaseAuth reloadedIdb = client(nextLoad(name));
      await reloadedIdb.restore();
      final FirebaseAuth reloadedLocal = client(onLocal(name));
      await reloadedLocal.restore();
      expect(
        <String?>[reloadedIdb.uid, reloadedLocal.uid],
        <String?>[null, null],
        reason: 'the user signed out in tab B; a reload signs them in again',
      );
      expect(tabA.uid, isNull, reason: 'tab A did not follow the sign-out');
    });
  }

  // P3, with its cut where the order of a sign-out now has one: the copy goes and the marker is
  // set before IndexedDB is asked, so a page that ends while the delete waits leaves "signed out".
  // Precondition: a copy exists (a tab without IndexedDB wrote once).
  for (final bool released in <bool>[true, false]) {
    test(
      'P3 a sign-out whose page ends while the IndexedDB delete waits is '
      'not undone (the store is ${released ? 'released' : 'never released'})',
      () async {
        final String name = _newDatabase();
        final BestWebAuthStorage fallback = onLocal(name);
        await fallback.write('k', 'session-1');
        await fallback.close();
        final BestWebAuthStorage tab = onIndexedDb(name, limit: _short);
        expect(await tab.read('k'), 'session-1');
        await until(
          () async =>
              _marker('k') == null && await getRaw(name, 'k') == 'session-1',
          'the marked session to reach IndexedDB',
        );
        expect(ownKeys(_p), <String>['${_p}k']); // the copy stays

        final void Function() release = await holdStore(name);
        Object? writeError;
        try {
          await tab.write('k', null);
        } on Object catch (e) {
          writeError = e;
        }
        await tab.close(); // the tab is closed
        if (released) {
          release();
        }

        final BestWebAuthStorage next = nextLoad(name, limit: _short);
        expect(await next.read('k'), isNull, reason: 'the session is back');
        expect(writeError, isNull, reason: 'the sign-out reported a failure');
      },
    );
  }

  // P3, the cut itself (review F2): the sign-out is not awaited. While its delete still waits in
  // IndexedDB, `localStorage` already says "signed out", and a page loaded then reads that.
  test('P3 while the IndexedDB delete of a sign-out waits, the marker is set, '
      'the copy is gone and the next load reads nobody', () async {
    final String name = _newDatabase();
    final BestWebAuthStorage fallback = onLocal(name);
    await fallback.write('k', 'session-1');
    await fallback.close();
    final BestWebAuthStorage tab = onIndexedDb(name);
    expect(await tab.read('k'), 'session-1');
    await until(
      () async =>
          _marker('k') == null && await getRaw(name, 'k') == 'session-1',
      'the marked session to reach IndexedDB',
    );
    expect(_copy('k'), 'session-1');

    final void Function() release = await holdStore(name);
    bool ended = false;
    final Future<void> signingOut = tab
        .write('k', null)
        .then<void>((_) {}, onError: (Object _) {})
        .whenComplete(() => ended = true);
    await pause(100);
    expect(ended, isFalse, reason: 'the delete did not wait');
    expect(_marker('k'), isNotNull, reason: 'no marker before the delete');
    expect(_copy('k'), isNull, reason: 'the copy outlives the sign-out');
    // The page ends here. IndexedDB still holds the session.
    expect(await nextLoad(name, limit: _short).read('k'), isNull);
    expect(ended, isFalse, reason: 'the delete did not wait');

    release();
    await signingOut;
    expect(await getRaw(name, 'k'), isNull);
  });

  // Review F3. A session an earlier version kept in `localStorage` is moved by every tab that
  // reads it. Between this tab's look (IndexedDB empty, the copy there) and its put, another tab
  // has moved the same copy and the user has decided there. The put looks again, inside its
  // transaction.
  group('F3 the move of a session from localStorage', () {
    test('does not bring back a session that another tab moved and then '
        'signed out', () async {
      final String name = _newDatabase();
      web.window.localStorage.setItem('${_p}k', 'legacy');
      final BestWebAuthStorage tabA = onIndexedDb(name);
      await tabA.kind;
      final web.IDBDatabase raw = await openRaw(name);
      addTearDown(() => raw.close());
      beforeNextReadwrite(name, () {
        // The other tab: copy removed, marker set, delete made, marker cleared.
        web.window.localStorage.removeItem('${_p}k');
        raw
            .transaction(IndexedDbAuthStorage.objectStoreName.toJS, 'readwrite')
            .objectStore(IndexedDbAuthStorage.objectStoreName)
            .delete('k'.toJS);
      });

      expect(await tabA.read('k'), isNull, reason: 'the session is back');
      expect(await getRaw(name, 'k'), isNull, reason: 'the session is back');
      expect(await nextLoad(name).read('k'), isNull);
    });

    test('does not replace the sign-in a tab without IndexedDB made '
        'meanwhile', () async {
      final String name = _newDatabase();
      web.window.localStorage.setItem('${_p}k', 'legacy');
      final BestWebAuthStorage tabA = onIndexedDb(name);
      await tabA.kind;
      beforeNextReadwrite(name, () {
        web.window.localStorage.setItem('${_p}k', 'other-user');
        web.window.localStorage.setItem(
          '${_p}k$_markerSuffix',
          'token-of-another-tab',
        );
      });

      expect(await tabA.read('k'), 'other-user');
      expect(_copy('k'), 'other-user', reason: 'the marked copy was removed');
      await until(
        () async =>
            await getRaw(name, 'k') == 'other-user' && _marker('k') == null,
        'the marked sign-in to reach IndexedDB',
      );
      expect(await nextLoad(name).read('k'), 'other-user');
    });

    // The marker alone: a tab without IndexedDB wrote the same session again. The copy is now
    // the marked state and must stay; a marker without a copy reads "signed out".
    test('does not remove a copy that another tab marked meanwhile', () async {
      final String name = _newDatabase();
      web.window.localStorage.setItem('${_p}k', 'legacy');
      final BestWebAuthStorage tabA = onIndexedDb(name);
      await tabA.kind;
      beforeNextReadwrite(name, () {
        web.window.localStorage.setItem(
          '${_p}k$_markerSuffix',
          'token-of-another-tab',
        );
      });

      expect(await tabA.read('k'), 'legacy');
      expect(_copy('k'), 'legacy', reason: 'the marked copy was removed');
      await until(
        () async => await getRaw(name, 'k') == 'legacy' && _marker('k') == null,
        'the marked state to reach IndexedDB',
      );
      expect(_copy('k'), 'legacy');
      expect(await nextLoad(name).read('k'), 'legacy');
    });

    // IndexedDB alone: a tab on a plain IndexedDbAuthStorage, which knows no copy, stored a
    // session meanwhile.
    test('does not write over a session stored in IndexedDB '
        'meanwhile', () async {
      final String name = _newDatabase();
      web.window.localStorage.setItem('${_p}k', 'legacy');
      final BestWebAuthStorage tabA = onIndexedDb(name);
      await tabA.kind;
      final web.IDBDatabase raw = await openRaw(name);
      addTearDown(() => raw.close());
      beforeNextReadwrite(name, () {
        raw
            .transaction(IndexedDbAuthStorage.objectStoreName.toJS, 'readwrite')
            .objectStore(IndexedDbAuthStorage.objectStoreName)
            .put('newer'.toJS, 'k'.toJS);
      });

      expect(await tabA.read('k'), 'newer');
      expect(await getRaw(name, 'k'), 'newer');
      expect(await nextLoad(name).read('k'), 'newer');
    });

    // Recheck R2. The other tab acts after this tab's look, while the put is under way: the
    // looks after the put answer.
    test('does not remove a copy that another tab marked while the put was '
        'under way', () async {
      final String name = _newDatabase();
      web.window.localStorage.setItem('${_p}k', 'legacy');
      final BestWebAuthStorage tabA = onIndexedDb(name);
      await tabA.kind;
      atNextPut(name, 'k', () {
        web.window.localStorage.setItem(
          '${_p}k$_markerSuffix',
          'token-of-another-tab',
        );
      });

      expect(await tabA.read('k'), 'legacy');
      expect(_copy('k'), 'legacy', reason: 'the marked copy was removed');
      await until(
        () async => await getRaw(name, 'k') == 'legacy' && _marker('k') == null,
        'the marked state to reach IndexedDB',
      );
      expect(_copy('k'), 'legacy');
      expect(await nextLoad(name).read('k'), 'legacy');
    });

    test('answers nobody when another tab moved the copy and signed out '
        'while the put was under way', () async {
      final String name = _newDatabase();
      web.window.localStorage.setItem('${_p}k', 'legacy');
      final BestWebAuthStorage tabA = onIndexedDb(name);
      await tabA.kind;
      final web.IDBDatabase raw = await openRaw(name);
      addTearDown(() => raw.close());
      atNextPut(name, 'k', () {
        // The other tab's sign-out: the copy goes now, its delete lands after this put.
        web.window.localStorage.removeItem('${_p}k');
        raw
            .transaction(IndexedDbAuthStorage.objectStoreName.toJS, 'readwrite')
            .objectStore(IndexedDbAuthStorage.objectStoreName)
            .delete('k'.toJS);
      });

      expect(await tabA.read('k'), isNull, reason: 'the session is back');
      expect(await getRaw(name, 'k'), isNull, reason: 'the session is back');
      expect(await nextLoad(name).read('k'), isNull);
    });

    // Recheck R3. Another tab changes the copy before each of this tab's transactions: the read
    // gives up at the third time, and nothing is deleted. The copy holds still afterwards, so a
    // read without the limit would move it and answer.
    test('gives up with a migrate error when the key keeps changing, and '
        'deletes nothing', () async {
      final String name = _newDatabase();
      web.window.localStorage.setItem('${_p}k', 'legacy');
      final BestWebAuthStorage tabA = onIndexedDb(name);
      await tabA.kind;
      int changes = 0;
      void change() {
        changes++;
        web.window.localStorage.setItem('${_p}k', 'changed-$changes');
        if (changes < 3) {
          beforeNextReadwrite(name, change);
        }
      }

      beforeNextReadwrite(name, change);

      await expectLater(
        tabA.read('k'),
        throwsA(
          isA<IndexedDbAuthStorageException>().having(
            (IndexedDbAuthStorageException e) => e.operation,
            'operation',
            IndexedDbOperation.migrate,
          ),
        ),
      );
      expect(changes, 3);
      expect(_copy('k'), 'changed-3', reason: 'the copy was deleted');
      expect(_marker('k'), isNull);
      expect(await getRaw(name, 'k'), isNull);
      // The next read starts again and moves what is there.
      expect(await tabA.read('k'), 'changed-3');
    });

    // Recheck R4. `localStorage` stops answering between the read's look and the look inside
    // the transaction: nothing is moved, the read answers nobody for this start, and the copy
    // stays for the next load.
    test('moves nothing when localStorage cannot be read inside the '
        'transaction, and keeps the copy', () async {
      final String name = _newDatabase();
      web.window.localStorage.setItem('${_p}k', 'legacy');
      final BestWebAuthStorage tabA = onIndexedDb(name);
      await tabA.kind;
      late final void Function() readable;
      beforeNextReadwrite(name, () {
        readable = patch('''
(function () {
  const proto = Storage.prototype;
  const original = proto.getItem;
  proto.getItem = function (key) {
    if (this === globalThis.localStorage) {
      throw new DOMException('injected by the test', 'SecurityError');
    }
    return original.call(this, key);
  };
  return function () { proto.getItem = original; };
})''');
      });

      expect(await tabA.read('k'), isNull);
      readable();
      expect(_copy('k'), 'legacy', reason: 'the copy was deleted');
      expect(_marker('k'), isNull);
      expect(await getRaw(name, 'k'), isNull, reason: 'the copy was moved');
      expect(await nextLoad(name).read('k'), 'legacy');
    });
  });

  // The read looks at the marker again after IndexedDB has answered: a reader without a
  // listener would not hear of a marking made during its read.
  for (final int wait in <int>[20, 150]) {
    test('a read that was in flight when another tab marked the key answers '
        'the marked state (after $wait ms)', () async {
      final String name = _newDatabase();
      await putRawString(name, 'k', 'session-1');
      final BestWebAuthStorage tabA = onIndexedDb(name);
      await tabA.kind;

      final void Function() release = await holdStore(name);
      final Future<String?> reading = tabA.read('k');
      await pause(wait);
      await onLocal(name).write('k', null); // only marks: its delete waits
      expect(_marker('k'), isNotNull);
      release();
      expect(await reading, isNull, reason: 'the replaced session was read');
    });
  }

  // The "marked after" look of `write`, where it changes the outcome: a tab without IndexedDB
  // signs another user in while the write of the IndexedDB tab is under way, and a copy exists.
  // The other tab decided later; its copy and its marker are left alone.
  for (final bool fails in <bool>[false, true]) {
    test('P1 a fallback sign-in made while an IndexedDB write is in flight is '
        'not written over (the put ${fails ? 'fails' : 'succeeds'})', () async {
      final String name = _newDatabase();
      final BestWebAuthStorage tabB = onLocal(name);
      await tabB.write('k', 'session-1');
      final BestWebAuthStorage tabA = onIndexedDb(
        name,
        limit: fails ? _short : null,
      );
      expect(await tabA.read('k'), 'session-1');
      await until(
        () async =>
            _marker('k') == null && await getRaw(name, 'k') == 'session-1',
        'the marked session to reach IndexedDB',
      );
      expect(_copy('k'), 'session-1');

      final void Function() release = await holdStore(name);
      final Future<void> inFlight = tabA.write('k', 'session-2');
      await pause(50);
      await tabB.write('k', 'other-user');
      final String? marker = _marker('k');
      expect(marker, isNotNull);
      if (fails) {
        await inFlight; // timed out behind the held store
        expect(_copy('k'), 'other-user', reason: 'the copy was written over');
        expect(_marker('k'), marker, reason: 'the marker was replaced');
        release();
      } else {
        release();
        await inFlight;
        expect(_copy('k'), 'other-user', reason: 'the copy was written over');
      }
      await until(
        () async =>
            await getRaw(name, 'k') == 'other-user' && _marker('k') == null,
        'the sign-in of the other tab to reach IndexedDB',
        seconds: 5,
      );
      expect(_copy('k'), 'other-user');
      expect(await nextLoad(name).read('k'), 'other-user');
    });
  }

  // "Marked before" is looked at when the request has its turn in the queue of the storage, not
  // when the call arrives. Tab A's call waits behind another call of A (which times out behind
  // the held store); the other tab marks meanwhile. At its turn the call must not ask IndexedDB.
  group('a call that waited in the queue while another tab marked the key', () {
    const Duration limit = Duration(milliseconds: 600);

    Future<
      ({
        BestWebAuthStorage tabA,
        Future<void> queued,
        void Function() release,
        String name,
      })
    >
    start() async {
      final String name = _newDatabase();
      await putRawString(name, 'k', 'V1');
      final IndexedDbAuthStorage idbA = plain(name, limit: limit);
      final BestWebAuthStorage tabA = onIndexedDb(name, indexedDb: idbA);
      await tabA.kind;
      final void Function() release = await holdStore(name);
      final Future<void> queued = idbA
          .write('other', 'x')
          .then<void>((_) {}, onError: (Object _) {});
      await pause(50);
      return (tabA: tabA, queued: queued, release: release, name: name);
    }

    test('a write is recorded under the marker', () async {
      final (
        :BestWebAuthStorage tabA,
        :Future<void> queued,
        :void Function() release,
        :String name,
      ) = await start();
      final Future<void> writing = tabA.write('k', 'V2');
      await pause(50);
      await onLocal(name).write('k', null); // marks; its delete waits
      await queued;
      final Stopwatch watch = Stopwatch()..start();
      await writing;
      expect(
        watch.elapsed,
        lessThan(limit ~/ 2),
        reason: 'IndexedDB was asked although the key was marked',
      );
      expect(_copy('k'), 'V2');
      expect(_marker('k'), isNotNull);
      release();
      await until(
        () async => await getRaw(name, 'k') == 'V2' && _marker('k') == null,
        'the recorded write to reach IndexedDB',
        seconds: 5,
      );
    });

    test('a conditional write answers from the marked state', () async {
      final (
        :BestWebAuthStorage tabA,
        :Future<void> queued,
        :void Function() release,
        :String name,
      ) = await start();
      final Future<({bool written, String? existing})> writing = tabA.writeIf(
        'k',
        'V2',
        (String? existing) => existing == 'V1',
      );
      // Not unhandled while the test waits for the queue.
      unawaited(writing.then<void>((_) {}, onError: (Object _) {}));
      await pause(50);
      await onLocal(name).write('k', null); // marks; its delete waits
      await queued;
      final Stopwatch watch = Stopwatch()..start();
      expect(await writing, (written: false, existing: null));
      expect(
        watch.elapsed,
        lessThan(limit ~/ 2),
        reason: 'IndexedDB was asked although the key was marked',
      );
      release();
      await until(
        () async => await getRaw(name, 'k') == null && _marker('k') == null,
        'the sign-out to reach IndexedDB',
        seconds: 5,
      );
    });
  });

  // A settle that fails is made again by itself: no later read, write or message starts it.
  for (final int wait in <int>[300, 800]) {
    test('a settle that failed is made again without a new reason '
        '(held for $wait ms)', () async {
      final String name = _newDatabase();
      final BestWebAuthStorage fallback = onLocal(name);
      await fallback.write('k', 'first');
      await fallback.close();

      final void Function() release = await holdStore(name);
      final BestWebAuthStorage tabA = onIndexedDb(name, limit: _short);
      expect(await tabA.read('k'), 'first');
      await pause(wait); // the first settle has timed out
      expect(_marker('k'), isNotNull);
      release();
      await until(
        () async => await getRaw(name, 'k') == 'first' && _marker('k') == null,
        'the marked state to reach IndexedDB',
        seconds: 5,
      );
    });
  }

  // T8a. Scenario (b), the "before" clause: the key is marked when the update starts. Tab A cannot
  // hear the other tab (no BroadcastChannel while it is made, and the poll is an hour away), so
  // only the look of the conditional write can stop it.
  test('T8a an update of a key another tab marked as signed out is not '
      'written, and does not wait for IndexedDB', () async {
    final String name = _newDatabase();
    final void Function() hear = hideBroadcastChannel();
    final BestWebAuthStorage storageA = onIndexedDb(name, limit: _short);
    final FirebaseAuth tabA = client(storageA);
    await tabA.restore();
    await tabA.signInWithEmailAndPassword(email: 'a@x.com', password: 'pw');
    hear();
    rotateTokens();

    final void Function() release = await holdStore(name);
    // Copy gone, marker set; its IndexedDB delete waits behind the held store.
    await onLocal(name).write(_key, null);
    expect(_marker(_key), isNotNull);

    final Stopwatch watch = Stopwatch()..start();
    await tabA
        .getAccessToken(forceRefresh: true)
        .then<void>((_) {}, onError: (Object _) {});
    expect(tabA.uid, isNull, reason: 'tab A stored over a sign-out');
    expect(watch.elapsed, lessThan(_short), reason: 'it waited for IndexedDB');

    release();
    await until(
      () async =>
          await getRaw(name, _key) == null &&
          _copy(_key) == null &&
          _marker(_key) == null,
      'no session in IndexedDB, no copy and no marker',
      seconds: 5,
    );
  });

  // The remark of the recheck on M3.2: where there is no BroadcastChannel, a tab learns of another
  // tab's marking by the poll. The value in IndexedDB does not change here (the delete of the
  // other tab waits behind the held store), so a poll that only read IndexedDB would see nothing.
  test('without BroadcastChannel a tick of the poll looks at the marker: a '
      'sign-out another tab could only mark is followed', () async {
    final String name = _newDatabase();
    final void Function() hear = hideBroadcastChannel();
    addTearDown(hear);
    final BestWebAuthStorage storageA = BestWebAuthStorage.forTesting(
      localStoragePrefix: _p,
      indexedDb: IndexedDbAuthStorage(
        databaseName: name,
        pollInterval: const Duration(milliseconds: 50),
      ),
      indexedDbAvailable: () async => true,
    );
    closers.add(storageA.close);
    final FirebaseAuth tabA = client(storageA);
    await tabA.restore();
    await tabA.signInWithEmailAndPassword(email: 'a@x.com', password: 'pw');
    expect(await getRaw(name, _key), isNotNull);

    // Held until tab A has followed: IndexedDB keeps the session all the while.
    final void Function() release = await holdStore(name);
    await onLocal(name).write(_key, null);
    expect(_marker(_key), isNotNull);
    await until(
      () async => tabA.uid == null,
      'tab A to follow the marked sign-out',
    );

    release();
    await until(
      () async =>
          await getRaw(name, _key) == null &&
          _copy(_key) == null &&
          _marker(_key) == null,
      'no session in IndexedDB, no copy and no marker',
      seconds: 5,
    );
  });

  // T8c. The settle clears only the marker it started from. Another tab's process marks the key
  // again at the moment the settle has made its put (the one point between the settle's look and
  // its end that a test can reach).
  test('T8c a settle does not clear a marker set after its look', () async {
    final String name = _newDatabase();
    final BestWebAuthStorage fallback = onLocal(name);
    await fallback.write('k', 'first');
    await fallback.close();
    final BestWebAuthStorage tabA = onIndexedDb(name);
    atNextPut(name, 'k', () {
      web.window.localStorage.setItem('${_p}k', 'second');
      web.window.localStorage.setItem(
        '${_p}k$_markerSuffix',
        'token-of-another-tab',
      );
    });

    expect(await tabA.read('k'), 'first');
    await until(
      () async => await getRaw(name, 'k') == 'first',
      'the settle to put the first state',
    );
    await pause(50);
    expect(
      _marker('k'),
      'token-of-another-tab',
      reason: 'the settle cleared a marker that was not its own',
    );
    expect(await tabA.read('k'), 'second');
    await until(
      () async => await getRaw(name, 'k') == 'second' && _marker('k') == null,
      'the second state to be settled',
    );
  });

  // T8c, each half alone. The token: another tab marks again over the same copy (a second
  // sign-out, or the same session). The copy: a tab on `localStorage` writes the copy before its
  // marker, so another process can see the new copy under the old marker.
  test('T8c a settle does not clear a marker set again over the same '
      'copy', () async {
    final String name = _newDatabase();
    final BestWebAuthStorage fallback = onLocal(name);
    await fallback.write('k', 'first');
    await fallback.close();
    final BestWebAuthStorage tabA = onIndexedDb(name);
    atNextPut(name, 'k', () {
      web.window.localStorage.setItem(
        '${_p}k$_markerSuffix',
        'token-of-another-tab',
      );
    });

    expect(await tabA.read('k'), 'first');
    await until(
      () async => await getRaw(name, 'k') == 'first',
      'the settle to put the first state',
    );
    await pause(50);
    expect(
      _marker('k'),
      'token-of-another-tab',
      reason: 'the settle cleared a marker that was not its own',
    );
    // The newer marking is settled in its turn.
    await until(() => _marker('k') == null, 'the second settle', seconds: 5);
    expect(_copy('k'), 'first');
  });

  test('T8c a settle does not clear its marker over a copy that changed '
      'after its look', () async {
    final String name = _newDatabase();
    final BestWebAuthStorage fallback = onLocal(name);
    await fallback.write('k', 'first');
    await fallback.close();
    final String? marker = _marker('k');
    expect(marker, isNotNull);
    final BestWebAuthStorage tabA = onIndexedDb(name);
    atNextPut(name, 'k', () {
      web.window.localStorage.setItem('${_p}k', 'second');
    });

    expect(await tabA.read('k'), 'first');
    await until(
      () async => await getRaw(name, 'k') == 'first',
      'the settle to put the first state',
    );
    await pause(50);
    expect(
      _marker('k'),
      marker,
      reason: 'the marker was cleared over a copy the settle did not write',
    );
    await until(
      () async => await getRaw(name, 'k') == 'second' && _marker('k') == null,
      'the second state to be settled',
      seconds: 5,
    );
    expect(await tabA.read('k'), 'second');
  });

  // T8d. The settle reads the marker and the copy inside its transaction. Tab A's sign-in went to
  // the marker while the store was held; its settle waits in A's queue behind another call of A.
  // Tab C signs out before that call ends, so before the settle's transaction exists.
  test('T8d a settle that waited does not write a state from before the '
      'sign-out of another tab', () async {
    const Duration limit = Duration(milliseconds: 600);
    final String name = _newDatabase();
    final IndexedDbAuthStorage idbA = plain(name, limit: limit);
    final BestWebAuthStorage tabA = onIndexedDb(name, indexedDb: idbA);
    final BestWebAuthStorage tabC = onIndexedDb(name);
    await tabA.kind;
    await tabC.kind;

    final void Function() release = await holdStore(name);
    final Future<void> writeV = tabA.write('k', 'V');
    // Behind the put in A's queue (the put is queued a few steps after the call): it starts when
    // the put has timed out, and waits as long.
    await pause(100);
    final Stopwatch queued = Stopwatch()..start();
    final Future<void> queuedWrite = idbA
        .write('other', 'x')
        .then<void>((_) {}, onError: (Object _) {});
    await writeV; // the put failed; V is under the marker
    expect(
      queued.elapsed,
      lessThan(limit),
      reason: 'the put was not the first in the queue',
    );
    expect(_marker('k'), isNotNull);
    expect(_copy('k'), 'V');
    // Starts A's settle now; it waits behind the queued write.
    expect(await tabA.read('k'), 'V');
    await pause(100);
    final Future<void> signOut = tabC.write('k', null);
    await queuedWrite; // A's settle makes its transaction now, behind C's delete
    expect(
      queued.elapsed,
      greaterThan(limit * 1.5),
      reason: 'the queued write did not hold the settle back',
    );
    await pause(60);
    release();
    await signOut;

    await until(
      () async =>
          await getRaw(name, 'k') == null &&
          _copy('k') == null &&
          _marker('k') == null,
      'IndexedDB, the copy and the marker to end empty',
      seconds: 5,
    );
    await pause(300);
    expect(
      await getRaw(name, 'k'),
      isNull,
      reason: 'V landed after the sign-out',
    );
    expect(await nextLoad(name).read('k'), isNull);
  });

  // T20. A tab on IndexedDB hears a sign-out that a tab on localStorage could only mark: its
  // delete in IndexedDB fails, so the value there never changes.
  test('T20 a tab on IndexedDB follows a sign-out that another tab could '
      'only mark', () async {
    final String name = _newDatabase();
    final FirebaseAuth tabB = client(onLocal(name));
    await tabB.restore();
    await tabB.signInWithEmailAndPassword(email: 'a@x.com', password: 'pw');
    final FirebaseAuth tabA = client(onIndexedDb(name));
    await tabA.restore();
    expect(tabA.uid, 'uid-of-a@x.com');
    await until(
      () async => _marker(_key) == null && await getRaw(name, _key) != null,
      'the marked sign-in to reach IndexedDB',
    );

    final void Function() undo = requestsThrow(name, <String>[
      'delete',
    ], 'UnknownError');
    await tabB.signOut();
    await until(() => tabA.currentUser == null, 'tab A to sign out');
    expect(await getRaw(name, _key), isNotNull); // only the marker says so
    undo();
  });

  group('T24 a localStorage that refuses the marker', () {
    const String older = '{"version":2,"uid":"u-old","refreshToken":"r-old"}';

    // (a) Nothing durable records the sign-out, so it fails as before and the client owes it.
    test('(a) a sign-out that neither store took throws, and the delete is '
        'made later', () async {
      final String name = _newDatabase();
      final FirebaseAuth tab = client(onIndexedDb(name, limit: _short));
      await tab.restore();
      await tab.signInWithEmailAndPassword(email: 'a@x.com', password: 'pw');
      setItemThrows((String key) => key.endsWith(_markerSuffix));

      final void Function() release = await holdStore(name);
      await expectLater(tab.signOut(), throwsA(anything));
      expect(tab.currentUser, isNull);
      expect(_marker(_key), isNull);
      release();

      await tab.signOut(); // the owed delete
      expect(await getRaw(name, _key), isNull);
    });

    test('(b) a sign-in that neither store took throws', () async {
      final String name = _newDatabase();
      await putRawString(name, _key, older);
      final BestWebAuthStorage storage = onIndexedDb(name, limit: _short);
      final FirebaseAuth tab = client(storage);
      setItemThrows((String key) => key.endsWith(_markerSuffix));

      await holdStore(name);
      await expectLater(
        tab.signInWithEmailAndPassword(email: 'v@x.com', password: 'pw'),
        throwsNotSaved(),
      );
      expect(tab.uid, 'uid-of-v@x.com');
      expect(_marker(_key), isNull);
      expect(_copy(_key), isNull);
    });

    // The marker goes first: when the copy cannot follow, what is left reads "signed out", never
    // the older session.
    test(
      '(b) a copy that cannot be written leaves the marker and no copy',
      () async {
        final String name = _newDatabase();
        await putRawString(name, 'k', 'older');
        final BestWebAuthStorage storage = onIndexedDb(name, limit: _short);
        await storage.kind;
        setItemThrows((String key) => key == '${_p}k');

        await holdStore(name);
        await expectLater(
          storage.write('k', 'V'),
          throwsA(isA<IndexedDbTimeoutException>()),
        );
        expect(_marker('k'), isNotNull, reason: 'no marker');
        expect(_copy('k'), isNull);
        await storage.close();
        expect(await nextLoad(name, limit: _short).read('k'), isNull);
      },
    );

    // The same with an older copy in `localStorage` (a tab without IndexedDB wrote once): it must
    // not stay under the new marker, where it would read as the session.
    test('(b) a copy that cannot be written does not leave the older copy '
        'under the new marker', () async {
      final String name = _newDatabase();
      final BestWebAuthStorage fallback = onLocal(name);
      await fallback.write('k', 'older');
      await fallback.close();
      final BestWebAuthStorage storage = onIndexedDb(name, limit: _short);
      expect(await storage.read('k'), 'older');
      await until(
        () async => _marker('k') == null && await getRaw(name, 'k') == 'older',
        'the marked session to reach IndexedDB',
      );
      expect(_copy('k'), 'older');
      setItemThrows((String key) => key == '${_p}k');

      await holdStore(name);
      await expectLater(
        storage.write('k', 'V'),
        throwsA(isA<IndexedDbTimeoutException>()),
      );
      expect(_marker('k'), isNotNull, reason: 'no marker');
      expect(_copy('k'), isNull, reason: 'the older copy is under the marker');
      await storage.close();
      expect(await nextLoad(name, limit: _short).read('k'), isNull);
    });
  });
}
