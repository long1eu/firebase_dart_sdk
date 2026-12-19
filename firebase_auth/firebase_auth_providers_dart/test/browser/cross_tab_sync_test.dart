// Cross-tab sync in a browser: two FirebaseAuth instances on one IndexedDB database (two
// storage objects, as two tabs would have) or on localStorage (with the `storage` event another
// tab would send), against a fake backend. Sign-out, another user, a rotated refresh token, no
// write back, the sync by event (BroadcastChannel, catch-up at visibility, focus and pageshow,
// the retry of a failed read, the poll only without a channel), and the fallback marker of
// BestWebAuthStorage. No emulator. No poll helps unless a test says so: the interval is one hour.
//
//     dart test -p chrome test/browser/cross_tab_sync_test.dart               # dart2js
//     dart test -p chrome -c dart2wasm test/browser/cross_tab_sync_test.dart  # dart2wasm

@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:firebase_auth_providers_dart/src/storage/indexed_db_auth_storage_stub.dart'
    if (dart.library.js_interop) 'package:firebase_auth_providers_dart/src/storage/indexed_db_auth_storage_web.dart'
    show indexedDbSyncReadCount;
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import '../fakes.dart';
import '../harness.dart';
import 'idb_helpers.dart';

const String _key = 'firebase_auth_providers_dart:$apiKey';

/// What goes before the `localStorage` keys of this file. The browser test files run side by side
/// on one origin and share `localStorage`, so each file uses and cleans its own keys only, and a
/// `storage` event of another file's write is filtered out by the prefix.
const String _p = 'cross_tab_sync_test:';

const Duration _poll = Duration(milliseconds: 40);
const Duration _never = Duration(hours: 1);

int _databases = 0;
final List<String> _used = <String>[];

String _newDatabase() {
  final String name =
      'cross_tab_test_${DateTime.now().microsecondsSinceEpoch}_${_databases++}';
  _used.add(name);
  return name;
}

/// An IndexedDB storage that counts its writes.
class _CountingIndexedDb extends IndexedDbAuthStorage {
  _CountingIndexedDb(
    String databaseName, {
    super.pollInterval = _never,
    super.requestTimeout,
  }) : super(databaseName: databaseName);

  int writes = 0;

  @override
  Future<void> write(String key, String? value) {
    writes++;
    return super.write(key, value);
  }
}

/// A localStorage storage that counts its writes.
class _CountingLocal extends WebAuthStorage {
  _CountingLocal() : super.local(prefix: _p);

  int writes = 0;

  @override
  void write(String key, String? value) {
    writes++;
    super.write(key, value);
  }
}

Future<void> _until(bool Function() condition, String what) =>
    until(condition, what);

/// Longer than anything that could still be under way.
Future<void> _aWhile() => pause(200);

String _channelName(String databaseName) =>
    'firebase_auth_providers_dart:$databaseName';

/// Posts [message] as another tab would, on the channel of [databaseName].
void _post(String databaseName, JSAny? message) {
  final web.BroadcastChannel channel = web.BroadcastChannel(
    _channelName(databaseName),
  );
  channel.postMessage(message);
  channel.close();
}

JSObject _keyMessage(String key) => JSObject()..['key'] = key.toJS;

/// A same-origin frame as the second tab; `eval` of its window runs plain JS there.
Future<JSObject> _secondTab() async {
  final web.HTMLIFrameElement frame =
      web.document.createElement('iframe') as web.HTMLIFrameElement;
  final Completer<void> loaded = Completer<void>();
  frame.onload = ((web.Event _) {
    if (!loaded.isCompleted) {
      loaded.complete();
    }
  }).toJS;
  frame.setAttribute('srcdoc', '<!doctype html><title>second tab</title>');
  web.document.body!.appendChild(frame);
  addTearDown(() => frame.remove());
  await loaded.future;
  return frame.contentWindow! as JSObject;
}

/// Sends the `storage` event another tab's change of [fullKey] in localStorage would send here.
void _storageEventFromAnotherTab(String? fullKey, {web.Storage? area}) {
  web.window.dispatchEvent(
    web.StorageEvent(
      'storage',
      web.StorageEventInit(
        key: fullKey,
        storageArea: area ?? web.window.localStorage,
      ),
    ),
  );
}

void main() {
  late FakeBackend backend;
  final List<FirebaseAuth> clients = <FirebaseAuth>[];
  final List<IndexedDbAuthStorage> storages = <IndexedDbAuthStorage>[];

  FirebaseAuth client(AuthStorage storage) {
    final FirebaseAuth auth = backend.create(storage: storage);
    clients.add(auth);
    return auth;
  }

  _CountingIndexedDb indexedDb(
    String name, {
    Duration pollInterval = _never,
    Duration requestTimeout = IndexedDbAuthStorage.defaultRequestTimeout,
  }) {
    final _CountingIndexedDb storage = _CountingIndexedDb(
      name,
      pollInterval: pollInterval,
      requestTimeout: requestTimeout,
    );
    storages.add(storage);
    return storage;
  }

  setUp(() => backend = FakeBackend());

  tearDown(() async {
    undoPatches();
    for (final FirebaseAuth auth in clients) {
      await auth.dispose();
    }
    clients.clear();
    for (final IndexedDbAuthStorage storage in storages) {
      await storage.close();
    }
    storages.clear();
    for (final String name in _used) {
      await deleteDatabase(name);
    }
    _used.clear();
    for (final String key in ownKeys(_p)) {
      web.window.localStorage.removeItem(key);
    }
  });

  group('IndexedDB', () {
    late _CountingIndexedDb storageA;
    late _CountingIndexedDb storageB;
    late FirebaseAuth tabA;
    late FirebaseAuth tabB;

    setUp(() async {
      final String name = _newDatabase();
      storageA = indexedDb(name);
      storageB = indexedDb(name);
      tabA = client(storageA);
      tabB = client(storageB);
      await tabA.restore();
      await tabB.restore();
    });

    Future<void> signInBoth(String email) async {
      await tabA.signInWithEmailAndPassword(email: email, password: 'pw');
      await _until(() => tabB.uid == 'uid-of-$email', 'tab B to take over');
    }

    // T2: every test of this group is followed without a poll.
    tearDown(() {
      expect(storageA.isPolling, isFalse);
      expect(storageB.isPolling, isFalse);
      expect(storageA.pollCount + storageB.pollCount, 0);
    });

    test(
      'a sign-out in one tab signs the other out, without a write',
      () async {
        await signInBoth('a@x.com');
        final List<User?> states = <User?>[];
        tabB.authStateChanges().skip(1).listen(states.add);
        final int writes = storageB.writes;

        await tabA.signOut();
        await _until(() => tabB.currentUser == null, 'tab B to sign out');

        expect(states, <User?>[null]);
        expect(storageB.writes, writes);
        await _aWhile();
        expect(await storageA.read(_key), isNull);
        expect(tabA.currentUser, isNull);
      },
    );

    test('a sign-in of another user switches the other tab', () async {
      await signInBoth('a@x.com');
      final List<String?> states = <String?>[];
      tabB.authStateChanges().skip(1).listen((User? u) => states.add(u?.uid));

      await tabA.signInWithEmailAndPassword(email: 'b@x.com', password: 'pw');
      await _until(() => tabB.uid == 'uid-of-b@x.com', 'tab B to switch');

      expect(states, <String?>['uid-of-b@x.com']);
      expect(tabB.refreshToken, 'refresh:uid-of-b@x.com');
      expect(storageB.writes, 0);
    });

    test('a rotated refresh token reaches the other tab', () async {
      await signInBoth('a@x.com');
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
      await _until(
        () => tabB.refreshToken == 'refresh:uid-of-a@x.com:rotated',
        'tab B to take the new refresh token',
      );

      expect(tabB.uid, 'uid-of-a@x.com');
      expect(storageB.writes, 0);
    });

    test('nothing is written back and forth', () async {
      await signInBoth('a@x.com');
      await tabA.signOut();
      await _until(() => tabB.currentUser == null, 'tab B to sign out');
      await tabA.signInAnonymously();
      await _until(() => tabB.uid == 'anon-user', 'tab B to sign in');
      final int writesA = storageA.writes;

      await _aWhile();

      expect(storageB.writes, 0);
      expect(storageA.writes, writesA);
      expect(writesA, 3);
      expect(tabA.uid, 'anon-user');
    });

    test('nothing is read after dispose and after close', () async {
      await signInBoth('a@x.com');
      await tabA.dispose();
      final int reads = indexedDbSyncReadCount(storageA);
      await tabB.signOut();
      await _aWhile();
      expect(indexedDbSyncReadCount(storageA), reads);

      await storageB.close();
      final int readsB = indexedDbSyncReadCount(storageB);
      _post(storageB.databaseName, _keyMessage(_key));
      web.window.dispatchEvent(web.Event('focus'));
      await _aWhile();
      expect(indexedDbSyncReadCount(storageB), readsB);
    });

    // T22 (b). Tab A hears the sign-out (the storage's own read succeeds), then its read of the
    // stored session fails once: the second `get` on the database from here on throws.
    test('T22b a follow read that fails is made again without a new '
        'trigger', () async {
      await signInBoth('a@x.com');
      await _aWhile();
      getThrowsAt(storageA.databaseName, 2, 'UnknownError');
      await tabB.signOut();
      await _until(() => tabA.currentUser == null, 'tab A to sign out');
    });
  });

  group('IndexedDbAuthStorage.changes', () {
    // T1.
    test('T1 a write of another object is heard through the channel, '
        'without a poll', () async {
      final String name = _newDatabase();
      final _CountingIndexedDb a = indexedDb(name);
      final _CountingIndexedDb b = indexedDb(name);
      int events = 0;
      b.changes('k').listen((_) => events++);
      await b.read('k');
      await a.write('k', 'v1');
      await _until(() => events == 1, 'the change to arrive');
      expect(b.isPolling, isFalse);
      expect(b.pollCount, 0);
      expect(await b.read('k'), 'v1');
    });

    // T3a, T3b, T3c: a change nobody announced is found at each catch-up event.
    for (final (String what, void Function() trigger)
        in <(String, void Function())>[
          (
            'visibilitychange',
            () {
              visibilityIs('visible');
              web.document.dispatchEvent(web.Event('visibilitychange'));
            },
          ),
          ('focus', () => web.window.dispatchEvent(web.Event('focus'))),
          (
            'pageshow',
            () => web.window.dispatchEvent(web.PageTransitionEvent('pageshow')),
          ),
        ]) {
      test('T3 a change that was not announced is found at $what', () async {
        final String name = _newDatabase();
        final _CountingIndexedDb b = indexedDb(name);
        int events = 0;
        b.changes('k').listen((_) => events++);
        await b.write('k', 'v0');
        await putRaw(name, 'k', 'v1'.toJS);
        await _aWhile();
        expect(events, 0);
        trigger();
        await _until(() => events == 1, 'the change to be found');
      });
    }

    test('T3 a visibilitychange to hidden reads nothing', () async {
      final String name = _newDatabase();
      final _CountingIndexedDb b = indexedDb(name);
      b.changes('k').listen((_) {});
      await b.write('k', 'v0');
      await _aWhile();
      final int reads = indexedDbSyncReadCount(b);
      visibilityIs('hidden');
      web.document.dispatchEvent(web.Event('visibilitychange'));
      await _aWhile();
      expect(indexedDbSyncReadCount(b), reads);
    });

    // T4.
    test('T4 many messages in one turn are one read, or two; a message for '
        'a key nobody watches is none', () async {
      final String name = _newDatabase();
      final _CountingIndexedDb b = indexedDb(name);
      b.changes('k').listen((_) {});
      await b.write('k', 'v0');
      await _aWhile();
      final int reads = indexedDbSyncReadCount(b);
      final web.BroadcastChannel channel = web.BroadcastChannel(
        _channelName(name),
      );
      addTearDown(() => channel.close());
      for (int i = 0; i < 10; i++) {
        channel.postMessage(_keyMessage('k'));
      }
      await _aWhile();
      expect(indexedDbSyncReadCount(b), inInclusiveRange(reads + 1, reads + 2));

      final int after = indexedDbSyncReadCount(b);
      channel.postMessage(_keyMessage('other'));
      // What is not a message of this library is ignored as well.
      channel.postMessage('k'.toJS);
      channel.postMessage(null);
      channel.postMessage(JSObject()..['key'] = 7.toJS);
      await _aWhile();
      expect(indexedDbSyncReadCount(b), after);
    });

    // T5: a real second browsing context, in plain JS.
    group('T5 with a frame as the second tab', () {
      test('(a) a value the frame stores and announces is heard', () async {
        final String name = _newDatabase();
        final _CountingIndexedDb storage = indexedDb(name);
        int events = 0;
        storage.changes('k').listen((_) => events++);
        await storage.write('k', 'v0');
        final JSObject frame = await _secondTab();
        await frame
            .callMethod<JSPromise<JSAny?>>(
              'eval'.toJS,
              '''
new Promise((resolve, reject) => {
  const open = indexedDB.open('$name', ${IndexedDbAuthStorage.databaseVersion});
  open.onerror = () => reject(open.error);
  open.onsuccess = () => {
    const db = open.result;
    const tx = db.transaction('${IndexedDbAuthStorage.objectStoreName}', 'readwrite');
    tx.objectStore('${IndexedDbAuthStorage.objectStoreName}').put('from-frame', 'k');
    tx.onabort = () => reject(tx.error);
    tx.oncomplete = () => {
      db.close();
      const channel = new BroadcastChannel('${_channelName(name)}');
      channel.postMessage({key: 'k'});
      channel.close();
      resolve();
    };
  };
})'''
                  .toJS,
            )
            .toDart;
        await _until(() => events == 1, 'the change of the frame');
        expect(await storage.read('k'), 'from-frame');
        expect(storage.pollCount, 0);
      });

      test('(b), (c) a write is announced once, after its commit, with the '
          'key only and on the channel of its database', () async {
        final String name = _newDatabase();
        final _CountingIndexedDb storage = indexedDb(name);
        await storage.read('k'); // the database exists
        final JSObject frame = await _secondTab();
        frame.callMethod<JSAny?>(
          'eval'.toJS,
          '''
window.got = [];
window.others = 0;
window.mine = new BroadcastChannel('${_channelName(name)}');
window.mine.onmessage = (event) => {
  const names = Object.getOwnPropertyNames(event.data);
  const open = indexedDB.open('$name', ${IndexedDbAuthStorage.databaseVersion});
  open.onsuccess = () => {
    const db = open.result;
    const request = db.transaction('${IndexedDbAuthStorage.objectStoreName}', 'readonly')
        .objectStore('${IndexedDbAuthStorage.objectStoreName}').get(event.data.key);
    request.onsuccess = () => {
      window.got.push(JSON.stringify({names: names, key: event.data.key, value: request.result}));
      db.close();
    };
  };
};
window.other = new BroadcastChannel('${_channelName('${name}_other')}');
window.other.onmessage = () => window.others++;
'''
              .toJS,
        );
        addTearDown(
          () => frame.callMethod<JSAny?>(
            'eval'.toJS,
            'window.mine.close(); window.other.close();'.toJS,
          ),
        );
        // As one string: an array of the frame is not an array of this page for dart2wasm.
        List<String> got() =>
            (jsonDecode(
                      (frame.callMethod<JSAny?>(
                                'eval'.toJS,
                                'JSON.stringify(window.got)'.toJS,
                              )!
                              as JSString)
                          .toDart,
                    )
                    as List<Object?>)
                .cast<String>();

        await storage.write('k', 'secret-value');
        await _until(() => got().isNotEmpty, 'the message to reach the frame');
        await _aWhile();
        expect(got(), <String>[
          '{"names":["key"],"key":"k","value":"secret-value"}',
        ]);
        expect((frame['others']! as JSNumber).toDartInt, 0);
      });
    });

    // T6.
    test('T6 after pagehide nothing is open or read, also for an object that '
        'only wrote; pageshow reads once and finds what changed', () async {
      final String name = _newDatabase();
      final ({Map<String, int> opened, Map<String, int> closed}) channels =
          countChannels();
      int open() =>
          (channels.opened[_channelName(name)] ?? 0) -
          (channels.closed[_channelName(name)] ?? 0);
      final _CountingIndexedDb watcher = indexedDb(name);
      final _CountingIndexedDb writer = indexedDb(name);
      int events = 0;
      watcher.changes('k').listen((_) => events++);
      await watcher.read('k');
      await writer.write('k', 'v0');
      await _until(() => events == 1, 'the first change');
      expect(open(), 2);

      web.window.dispatchEvent(web.PageTransitionEvent('pagehide'));
      expect(open(), 0, reason: 'a channel was left open at pagehide');
      final int reads = indexedDbSyncReadCount(watcher);
      await putRaw(name, 'k', 'v1'.toJS);
      _post(name, _keyMessage('k'));
      web.window.dispatchEvent(web.Event('focus'));
      await _aWhile();
      expect(indexedDbSyncReadCount(watcher), reads);
      expect(events, 1);
      expect(watcher.isPolling, isFalse);

      web.window.dispatchEvent(web.PageTransitionEvent('pageshow'));
      await _until(() => events == 2, 'the change made while hidden');
      expect(indexedDbSyncReadCount(watcher), reads + 1);
      expect(open(), 1, reason: 'only the watcher opens its channel again');
    });

    // T5 (c) from the sender's side: at the moment a message is posted, the transaction that
    // wrote has completed. A receiver cannot tell (it gets the message a task later).
    test('T5 every announcement is posted after the commit of its write, '
        'conditional write and delete', () async {
      final String name = _newDatabase();
      final _CountingIndexedDb storage = indexedDb(name);
      await storage.read('k');
      final List<int> posts = recordPosts(name, _channelName(name));
      await storage.write('k', 'v1');
      expect(posts, <int>[0], reason: 'a write posted before its commit');
      await storage.writeIf('k', 'v2', (String? existing) => existing == 'v1');
      expect(posts, <int>[0, 0], reason: 'a writeIf posted before its commit');
      await storage.write('k', null);
      expect(posts, <int>[
        0,
        0,
        0,
      ], reason: 'a delete posted before its commit');
    });

    // Review F4. A sign-out followed at once by a navigation commits after pagehide.
    test('a write that commits after pagehide is still announced, and no '
        'channel stays open', () async {
      final String name = _newDatabase();
      final ({Map<String, int> opened, Map<String, int> closed}) channels =
          countChannels();
      int open() =>
          (channels.opened[_channelName(name)] ?? 0) -
          (channels.closed[_channelName(name)] ?? 0);
      final _CountingIndexedDb writer = indexedDb(name);
      await writer.write('k', 'v0');
      await _aWhile();
      final List<String> heard = <String>[];
      final web.BroadcastChannel otherTab = web.BroadcastChannel(
        _channelName(name),
      );
      addTearDown(() => otherTab.close());
      otherTab.onmessage = ((web.MessageEvent event) {
        heard.add(((event.data! as JSObject)['key']! as JSString).toDart);
      }).toJS;

      final void Function() release = await holdStore(name);
      final Future<void> signingOut = writer.write('k', null);
      await pause(50);
      web.window.dispatchEvent(web.PageTransitionEvent('pagehide'));
      addTearDown(
        () => web.window.dispatchEvent(web.PageTransitionEvent('pageshow')),
      );
      release();
      await signingOut;
      expect(await getRaw(name, 'k'), isNull);
      await _until(() => heard.isNotEmpty, 'the announcement of the delete');
      await _aWhile();
      expect(heard, <String>['k']);
      expect(open(), 1, reason: 'only the listener of this test is open');
    });

    // T22 (a). The change is in the queue of the browser behind a held store when the reader is
    // triggered; its read fails, and nothing triggers it again.
    for (final int wait in <int>[300, 700]) {
      test('T22a a sync read that fails is made again until one succeeds '
          '(held for $wait ms)', () async {
        final String name = _newDatabase();
        final _CountingIndexedDb b = indexedDb(
          name,
          requestTimeout: const Duration(milliseconds: 200),
        );
        int events = 0;
        b.changes('k').listen((_) => events++);
        await b.write('k', 'v0');
        await _aWhile();
        final int reads = indexedDbSyncReadCount(b);

        final void Function() release = await holdStore(name);
        final Future<void> queued = putRaw(name, 'k', 'v1'.toJS);
        web.window.dispatchEvent(web.Event('focus'));
        await pause(wait);
        expect(events, 0);
        release();
        await queued;
        await _until(() => events == 1, 'the change to be found by a retry');
        expect(indexedDbSyncReadCount(b), greaterThanOrEqualTo(reads + 2));
        // The retry ends with the first read that succeeds.
        await pause(700);
        final int settled = indexedDbSyncReadCount(b);
        await pause(700);
        expect(indexedDbSyncReadCount(b), settled);
      });
    }

    // G1: the poll is still there where there is no BroadcastChannel.
    test('G1 without BroadcastChannel a change arrives by the poll', () async {
      hideBroadcastChannel();
      final String name = _newDatabase();
      final _CountingIndexedDb a = indexedDb(name, pollInterval: _poll);
      final _CountingIndexedDb b = indexedDb(name, pollInterval: _poll);
      int events = 0;
      final StreamSubscription<void> subscription = b
          .changes('k')
          .listen((_) => events++);
      await b.read('k');
      expect(b.isPolling, isTrue);
      await a.write('k', 'v1');
      await _until(() => events == 1, 'the change to arrive');
      expect(b.pollCount, greaterThan(0));
      await subscription.cancel();
      expect(b.isPolling, isFalse);
      final int polls = b.pollCount;
      await _aWhile();
      expect(b.pollCount, polls);
    });

    test('no poll without a listener', () async {
      hideBroadcastChannel();
      final _CountingIndexedDb storage = indexedDb(
        _newDatabase(),
        pollInterval: _poll,
      );
      await storage.write('k', 'v');
      await _aWhile();
      expect(storage.pollCount, 0);
      expect(storage.isPolling, isFalse);
    });

    test(
      'reads while listened to, and stops when the last listener goes',
      () async {
        final String name = _newDatabase();
        final _CountingIndexedDb storage = indexedDb(name);
        final _CountingIndexedDb other = indexedDb(name);
        int events = 0;
        final StreamSubscription<void> first = storage
            .changes('k')
            .listen((_) => events++);
        final StreamSubscription<void> second = storage
            .changes('k')
            .listen((_) {});
        await storage.read('k');

        await other.write('k', 'v1');
        await _until(() => events == 1, 'the change of the other object');
        // The writes of the object itself never emit.
        await storage.write('k', 'v2');
        await _aWhile();
        expect(events, 1);

        await first.cancel();
        await other.write('k', 'v3');
        await _until(
          () => indexedDbSyncReadCount(storage) > 0,
          'a read for the listener that is left',
        );
        await _aWhile();
        await second.cancel();
        final int reads = indexedDbSyncReadCount(storage);
        await other.write('k', 'v4');
        web.window.dispatchEvent(web.Event('focus'));
        await _aWhile();
        expect(indexedDbSyncReadCount(storage), reads);
        expect(storage.isPolling, isFalse);
        expect(storage.pollCount, 0);
      },
    );

    test('close ends the streams; a new listener hears again', () async {
      final String name = _newDatabase();
      final _CountingIndexedDb storage = indexedDb(name);
      final _CountingIndexedDb other = indexedDb(name);
      final Completer<void> done = Completer<void>();
      storage.changes('k').listen((_) {}, onDone: done.complete);
      await storage.close();
      await done.future;
      int events = 0;
      final StreamSubscription<void> again = storage
          .changes('k')
          .listen((_) => events++);
      await storage.read('k');
      await other.write('k', 'v');
      await _until(() => events == 1, 'the change after the close');
      expect(storage.isPolling, isFalse);
      await again.cancel();
    });

    test('a poll interval that is not positive is refused', () {
      expect(
        () => IndexedDbAuthStorage(pollInterval: Duration.zero),
        throwsArgumentError,
      );
    });
  });

  group('BestWebAuthStorage', () {
    test('close closes the channel of its IndexedDB storage', () async {
      final String name = _newDatabase();
      final ({Map<String, int> opened, Map<String, int> closed}) channels =
          countChannels();
      final _CountingIndexedDb inner = indexedDb(name);
      final BestWebAuthStorage best = BestWebAuthStorage.forTesting(
        localStoragePrefix: _p,
        indexedDb: inner,
        indexedDbAvailable: () async => true,
      );
      final FirebaseAuth auth = client(best);
      await auth.restore();
      await _until(
        () => (channels.opened[_channelName(name)] ?? 0) > 0,
        'the channel to open',
      );
      await best.close();
      expect(
        channels.closed[_channelName(name)],
        channels.opened[_channelName(name)],
      );
      expect(inner.isPolling, isFalse);
    });

    // A tab without IndexedDB marks the key in localStorage and deletes it from IndexedDB. The tab
    // on IndexedDB hears the deletion; its read goes through the marker, so the state it takes is
    // the one in localStorage, not "deleted".
    for (final (String what, String? written, String? expectedUid)
        in <(String, String?, String?)>[
          ('a sign-out', null, null),
          ('a sign-in', '{"version":2,"uid":"u2","refreshToken":"r2"}', 'u2'),
        ]) {
      test(
        '$what in a tab without IndexedDB is followed through the marker',
        () async {
          final String name = _newDatabase();
          final BestWebAuthStorage withIndexedDb =
              BestWebAuthStorage.forTesting(
                localStoragePrefix: _p,
                indexedDb: indexedDb(name),
                indexedDbAvailable: () async => true,
              );
          final FirebaseAuth tabB = client(withIndexedDb);
          await tabB.restore();
          await tabB.signInAnonymously();
          expect(await withIndexedDb.kind, WebAuthStorageKind.indexedDb);

          final BestWebAuthStorage fallback = BestWebAuthStorage.forTesting(
            localStoragePrefix: _p,
            databaseName: name,
            indexedDbAvailable: () async => false,
          );
          await fallback.write(_key, written);
          // Waits for its deletion in IndexedDB.
          await fallback.close();

          await _until(() => tabB.uid == expectedUid, 'tab B to follow $what');
          await _until(
            () =>
                web.window.localStorage.getItem(
                  '$_p$_key.written-without-indexeddb',
                ) ==
                null,
            'the marker to be settled',
          );
          await _aWhile();
          expect(tabB.uid, expectedUid);
          // The marked state is in IndexedDB; the marker goes, a copy of a session stays.
          expect(await indexedDb(name).read(_key), written);
          expect(web.window.localStorage.getItem('$_p$_key'), written);
          expect(
            web.window.localStorage.getItem(
              '$_p$_key.written-without-indexeddb',
            ),
            isNull,
          );
        },
      );
    }

    // Tab A chose IndexedDB, tab B localStorage (its probe failed). Both are in this page, so the
    // `storage` event that tab A's changes would send to tab B is dispatched by hand.
    test(
      'tabs that chose differently follow each other through the copy',
      () async {
        final String name = _newDatabase();
        final BestWebAuthStorage onIndexedDb = BestWebAuthStorage.forTesting(
          localStoragePrefix: _p,
          indexedDb: indexedDb(name),
          indexedDbAvailable: () async => true,
        );
        final BestWebAuthStorage onLocal = BestWebAuthStorage.forTesting(
          localStoragePrefix: _p,
          databaseName: name,
          indexedDbAvailable: () async => false,
        );
        final FirebaseAuth tabA = client(onIndexedDb);
        final FirebaseAuth tabB = client(onLocal);
        await tabA.restore();
        await tabB.restore();
        expect(await onLocal.kind, WebAuthStorageKind.localStorage);
        await tabA.signInWithEmailAndPassword(email: 'a@x.com', password: 'pw');

        // Tab B's sign-in marks the key and deletes it from IndexedDB: tab A follows it, and keeps
        // the copy that tab B reads, so tab B is not signed out by the event that follows.
        await tabB.signInWithEmailAndPassword(email: 'c@x.com', password: 'pw');
        await _until(
          () => tabA.uid == 'uid-of-c@x.com',
          'tab A to follow tab B',
        );
        await _aWhile();
        expect(
          web.window.localStorage.getItem('$_p$_key'),
          contains('uid-of-c@x.com'),
        );
        _storageEventFromAnotherTab('$_p$_key');
        await _aWhile();
        expect(tabB.uid, 'uid-of-c@x.com');

        // Tab A's sign-in replaces the copy, which tab B follows.
        await tabA.signInWithEmailAndPassword(email: 'd@x.com', password: 'pw');
        expect(
          web.window.localStorage.getItem('$_p$_key'),
          contains('uid-of-d@x.com'),
        );
        _storageEventFromAnotherTab('$_p$_key');
        await _until(
          () => tabB.uid == 'uid-of-d@x.com',
          'tab B to follow tab A',
        );

        // Tab A's sign-out deletes the copy.
        await tabA.signOut();
        expect(web.window.localStorage.getItem('$_p$_key'), isNull);
        _storageEventFromAnotherTab('$_p$_key');
        await _until(() => tabB.currentUser == null, 'tab B to sign out');
      },
    );
  });

  group('localStorage', () {
    late _CountingLocal storage;
    late FirebaseAuth tab;

    setUp(() async {
      storage = _CountingLocal();
      tab = client(storage);
      await tab.restore();
    });

    test('a sign-out in another tab signs out here, without a write', () async {
      await tab.signInAnonymously();
      final int writes = storage.writes;
      final List<User?> states = <User?>[];
      tab.authStateChanges().skip(1).listen(states.add);

      web.window.localStorage.removeItem('$_p$_key');
      _storageEventFromAnotherTab('$_p$_key');
      await _until(() => tab.currentUser == null, 'the sign-out');

      expect(states, <User?>[null]);
      expect(storage.writes, writes);
      expect(web.window.localStorage.getItem('$_p$_key'), isNull);
    });

    test('another user signed in there becomes the user here', () async {
      await tab.signInAnonymously();
      final int writes = storage.writes;

      web.window.localStorage.setItem(
        '$_p$_key',
        '{"version":2,"uid":"u2","refreshToken":"refresh:u2"}',
      );
      _storageEventFromAnotherTab('$_p$_key');
      await _until(() => tab.uid == 'u2', 'the switch');

      expect(storage.writes, writes);
    });

    test('a clear of the storage in another tab signs out here', () async {
      await tab.signInAnonymously();
      // A real clear() would wipe the keys of the other test files: remove this file's key and
      // send the event of a clear (no key).
      web.window.localStorage.removeItem('$_p$_key');
      _storageEventFromAnotherTab(null);
      await _until(() => tab.currentUser == null, 'the sign-out');
    });

    test('events of another key or of sessionStorage are ignored', () async {
      await tab.signInAnonymously();
      web.window.localStorage.removeItem('$_p$_key');
      _storageEventFromAnotherTab('${_p}other');
      _storageEventFromAnotherTab('$_p$_key', area: web.window.sessionStorage);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(tab.uid, 'anon-user');
    });

    test('the listener is removed when the stream is cancelled', () async {
      final WebAuthStorage local = WebAuthStorage.local(prefix: _p);
      int events = 0;
      final StreamSubscription<void> subscription = local
          .changes('k')
          .listen((_) => events++);
      _storageEventFromAnotherTab('${_p}k');
      await _until(() => events == 1, 'the event');
      await subscription.cancel();
      _storageEventFromAnotherTab('${_p}k');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(events, 1);
    });
  });
}
