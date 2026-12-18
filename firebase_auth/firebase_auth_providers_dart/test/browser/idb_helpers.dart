// Helpers shared by the browser tests of the web storages: raw IndexedDB access (without the
// storage under test), a held store, a blocked open, and patches of the browser's own prototypes
// (the platform edge) for failures and observations a browser does not give on demand.

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

/// The undo functions of the prototype patches of the current test; [undoPatches] calls them.
final List<JSFunction> _patches = <JSFunction>[];

/// Undoes the patches of [patch], newest first. Call it in `tearDown`.
void undoPatches() {
  for (final JSFunction undo in _patches.reversed) {
    undo.callAsFunction();
  }
  _patches.clear();
}

Future<void> deleteDatabase(String name) {
  final Completer<void> done = Completer<void>();
  final web.IDBOpenDBRequest request = web.window.indexedDB.deleteDatabase(
    name,
  );
  request.onsuccess = ((web.Event _) => done.complete()).toJS;
  request.onerror = ((web.Event _) => done.completeError(
    StateError('deleteDatabase($name) failed'),
  )).toJS;
  return done.future;
}

/// Opens [databaseName] at the version of the storage without the storage, creating the object
/// stores [stores] when it creates the database. The connection ignores `versionchange`, so it
/// blocks a delete until it is closed.
Future<web.IDBDatabase> openRaw(
  String databaseName, {
  List<String> stores = const <String>[IndexedDbAuthStorage.objectStoreName],
}) {
  final Completer<web.IDBDatabase> opened = Completer<web.IDBDatabase>();
  final web.IDBOpenDBRequest open = web.window.indexedDB.open(
    databaseName,
    IndexedDbAuthStorage.databaseVersion,
  );
  open.onupgradeneeded = ((web.Event _) {
    final web.IDBDatabase db = open.result as web.IDBDatabase;
    for (final String store in stores) {
      db.createObjectStore(store);
    }
  }).toJS;
  open.onsuccess = ((web.Event _) => opened.complete(
    open.result as web.IDBDatabase,
  )).toJS;
  open.onerror = ((web.Event _) => opened.completeError(
    StateError('open failed'),
  )).toJS;
  return opened.future;
}

/// Writes [value] under [key] in the store of [databaseName] without the storage, for an entry it
/// did not write. Nothing is announced to other tabs.
Future<void> putRaw(String databaseName, String key, JSAny value) async {
  final web.IDBDatabase db = await openRaw(databaseName);
  final Completer<void> done = Completer<void>();
  final web.IDBTransaction transaction = db.transaction(
    IndexedDbAuthStorage.objectStoreName.toJS,
    'readwrite',
  );
  transaction
      .objectStore(IndexedDbAuthStorage.objectStoreName)
      .put(value, key.toJS);
  transaction.oncomplete = ((web.Event _) => done.complete()).toJS;
  transaction.onabort = ((web.Event _) => done.completeError(
    StateError('put failed'),
  )).toJS;
  await done.future;
  db.close();
}

/// Reads [key] from the store of [databaseName] without the storage; null when there is no entry
/// or it is not a string.
Future<String?> getRaw(String databaseName, String key) async {
  final web.IDBDatabase db = await openRaw(databaseName);
  final Completer<String?> done = Completer<String?>();
  final web.IDBTransaction transaction = db.transaction(
    IndexedDbAuthStorage.objectStoreName.toJS,
    'readonly',
  );
  final web.IDBRequest request = transaction
      .objectStore(IndexedDbAuthStorage.objectStoreName)
      .get(key.toJS);
  transaction.oncomplete = ((web.Event _) {
    final JSAny? result = request.result;
    done.complete(
      result.typeofEquals('string') ? (result! as JSString).toDart : null,
    );
  }).toJS;
  transaction.onabort = ((web.Event _) => done.completeError(
    StateError('get failed'),
  )).toJS;
  try {
    return await done.future;
  } finally {
    db.close();
  }
}

/// Calls the JS function [source], which patches a prototype and returns the function that
/// undoes it; the undo runs at [undoPatches]. Returns a function that undoes this patch now.
void Function() patch(String source) {
  final JSFunction undo = globalContext.callMethod<JSFunction>(
    'eval'.toJS,
    '($source)()'.toJS,
  );
  _patches.add(undo);
  return () {
    if (_patches.remove(undo)) {
      undo.callAsFunction();
    }
  };
}

/// Makes `indexedDB` of the window null, as in a context without IndexedDB.
void Function() hideIndexedDb() => patch('''
(function () {
  let owner = globalThis;
  while (!Object.getOwnPropertyDescriptor(owner, 'indexedDB')) {
    owner = Object.getPrototypeOf(owner);
  }
  const original = Object.getOwnPropertyDescriptor(owner, 'indexedDB');
  Object.defineProperty(globalThis, 'indexedDB', { value: null, configurable: true });
  return function () {
    if (owner === globalThis) {
      Object.defineProperty(globalThis, 'indexedDB', original);
    } else {
      delete globalThis.indexedDB;
    }
  };
})''');

/// Keeps a readwrite transaction on the store of [databaseName] busy (one get after another) until
/// the returned function is called.
Future<void Function()> holdStore(String databaseName) async {
  final web.IDBDatabase db = await openRaw(databaseName);
  bool held = true;
  final web.IDBObjectStore store = db
      .transaction(IndexedDbAuthStorage.objectStoreName.toJS, 'readwrite')
      .objectStore(IndexedDbAuthStorage.objectStoreName);
  void next() {
    final web.IDBRequest request = store.get('busy'.toJS);
    request.onsuccess = ((web.Event _) {
      if (held) {
        next();
      }
    }).toJS;
  }

  next();
  void release() {
    held = false;
    db.close();
  }

  // Also after a failure, so that the deletion of the database after the test is not blocked.
  addTearDown(release);
  return release;
}

/// A connection that ignores `versionchange` and a deletion of [databaseName] waiting for it: an
/// open of the database waits behind that deletion until the returned function closes it.
Future<void Function()> blockOpens(String databaseName) async {
  final web.IDBDatabase holder = await openRaw(databaseName);
  final Completer<void> blocked = Completer<void>();
  final web.IDBOpenDBRequest deletion = web.window.indexedDB.deleteDatabase(
    databaseName,
  );
  deletion.onblocked = ((web.Event _) => blocked.complete()).toJS;
  await blocked.future;
  // Also after a failure, so that the deletion of the database after the test is not blocked.
  void release() => holder.close();
  addTearDown(release);
  return release;
}

// What follows is new with the tests of the sync by event and of the conditional write.

/// The `localStorage` keys that start with [prefix].
List<String> ownKeys(String prefix) => <String>[
  for (int i = 0; i < web.window.localStorage.length; i++)
    if (web.window.localStorage.key(i) case final String key
        when key.startsWith(prefix))
      key,
];

/// Waits until [condition] holds, looking every few milliseconds, for at most [seconds].
Future<void> until(
  FutureOr<bool> Function() condition,
  String what, {
  int seconds = 2,
}) async {
  final DateTime end = DateTime.now().add(Duration(seconds: seconds));
  while (!await condition()) {
    if (DateTime.now().isAfter(end)) {
      fail('timed out waiting for $what');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

Future<void> pause(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

int _hooks = 0;

/// Puts the Dart function [callback] on the global under a new name, for a patch to call.
String _hook(JSFunction callback) {
  final String name = '__authStorageTestHook${_hooks++}';
  globalContext[name] = callback;
  return name;
}

/// Records the mode of every transaction made on [databaseName] from now on, in the order they
/// are created (observation only: the call goes through unchanged).
List<String> recordTransactions(String databaseName) {
  final List<String> modes = <String>[];
  final String hook = _hook(
    ((JSString name, JSString mode) {
      if (name.toDart == databaseName) {
        modes.add(mode.toDart);
      }
    }).toJS,
  );
  patch('''
(function () {
  const proto = IDBDatabase.prototype;
  const original = proto.transaction;
  proto.transaction = function (...args) {
    const transaction = original.apply(this, args);
    globalThis.$hook(String(this.name), String(transaction.mode));
    return transaction;
  };
  return function () { proto.transaction = original; delete globalThis.$hook; };
})''');
  return modes;
}

/// The requests `get`, `put` or `delete` (as [methods] says) on [databaseName] fail with a
/// `DOMException` named [errorName] while the patch is on: the call throws it. Returns the undo.
void Function() requestsThrow(
  String databaseName,
  List<String> methods,
  String errorName,
) => patch('''
(function () {
  const proto = IDBObjectStore.prototype;
  const names = ${methods.map((String m) => "'$m'").toList()};
  const originals = {};
  for (const name of names) {
    originals[name] = proto[name];
    proto[name] = function (...args) {
      if (this.transaction.db.name === '$databaseName') {
        throw new DOMException('injected by the test', '$errorName');
      }
      return originals[name].apply(this, args);
    };
  }
  return function () { for (const name of names) { proto[name] = originals[name]; } };
})''');

/// `indexedDB.open` of [databaseName] fails while the patch is on: the call throws a
/// `DOMException` named [errorName] when [sync], else the request fails with it. Returns the undo.
void Function() opensFail(
  String databaseName,
  String errorName, {
  bool sync = true,
}) => patch('''
(function () {
  const proto = IDBFactory.prototype;
  const original = proto.open;
  proto.open = function (...args) {
    if (String(args[0]) !== '$databaseName') {
      return original.apply(this, args);
    }
    const error = new DOMException('injected by the test', '$errorName');
    if ($sync) {
      throw error;
    }
    const request = {
      error: error, result: undefined, readyState: 'done',
      onerror: null, onsuccess: null, onblocked: null, onupgradeneeded: null,
    };
    setTimeout(function () {
      if (request.onerror) { request.onerror({ preventDefault: function () {}, target: request }); }
    }, 0);
    return request;
  };
  return function () { proto.open = original; };
})''');

/// `Storage.prototype.setItem` throws a `QuotaExceededError` for the `localStorage` keys that
/// [refuses] says, while the patch is on. Returns the undo.
void Function() setItemThrows(bool Function(String key) refuses) {
  final String hook = _hook(((JSString key) => refuses(key.toDart).toJS).toJS);
  return patch('''
(function () {
  const proto = Storage.prototype;
  const original = proto.setItem;
  proto.setItem = function (key, value) {
    if (this === globalThis.localStorage && globalThis.$hook(String(key))) {
      throw new DOMException('injected by the test', 'QuotaExceededError');
    }
    return original.call(this, key, value);
  };
  return function () { proto.setItem = original; delete globalThis.$hook; };
})''');
}

/// Removes `BroadcastChannel` from the global while the patch is on. Returns the undo.
void Function() hideBroadcastChannel() => patch('''
(function () {
  const original = Object.getOwnPropertyDescriptor(globalThis, 'BroadcastChannel');
  Object.defineProperty(globalThis, 'BroadcastChannel', { value: undefined, configurable: true, writable: true });
  return function () {
    if (original) {
      Object.defineProperty(globalThis, 'BroadcastChannel', original);
    } else {
      delete globalThis.BroadcastChannel;
    }
  };
})''');

/// Counts, by channel name, the `BroadcastChannel`s made and closed from now on (observation
/// only). `open[name] - closed[name]` is the number of open channels of that name.
({Map<String, int> opened, Map<String, int> closed}) countChannels() {
  final Map<String, int> opened = <String, int>{};
  final Map<String, int> closed = <String, int>{};
  final String hook = _hook(
    ((JSString what, JSString name) {
      final Map<String, int> counts = what.toDart == 'open' ? opened : closed;
      counts[name.toDart] = (counts[name.toDart] ?? 0) + 1;
    }).toJS,
  );
  patch('''
(function () {
  const Original = globalThis.BroadcastChannel;
  const close = Original.prototype.close;
  const closedOnce = new WeakSet();
  function Counted(name) {
    globalThis.$hook('open', String(name));
    return new Original(name);
  }
  Counted.prototype = Original.prototype;
  globalThis.BroadcastChannel = Counted;
  Original.prototype.close = function () {
    if (!closedOnce.has(this)) {
      closedOnce.add(this);
      globalThis.$hook('close', String(this.name));
    }
    return close.call(this);
  };
  return function () {
    globalThis.BroadcastChannel = Original;
    Original.prototype.close = close;
    delete globalThis.$hook;
  };
})''');
  return (opened: opened, closed: closed);
}

/// Runs [body] synchronously the next time a `put` is made for [key] on [databaseName], right
/// after the request was made: inside the transaction, as another tab's process could run at
/// that moment.
void atNextPut(String databaseName, String key, void Function() body) {
  final String hook = _hook((() => body()).toJS);
  patch('''
(function () {
  const proto = IDBObjectStore.prototype;
  const original = proto.put;
  let done = false;
  proto.put = function (...args) {
    const request = original.apply(this, args);
    if (!done && this.transaction.db.name === '$databaseName' && args[1] === '$key') {
      done = true;
      globalThis.$hook();
    }
    return request;
  };
  return function () { proto.put = original; delete globalThis.$hook; };
})''');
}

/// Makes `document.visibilityState` answer [state] while the patch is on. Returns the undo.
void Function() visibilityIs(String state) => patch('''
(function () {
  Object.defineProperty(document, 'visibilityState', { value: '$state', configurable: true });
  return function () { delete document.visibilityState; };
})''');

/// [putRaw] of a string.
Future<void> putRawString(String databaseName, String key, String value) =>
    putRaw(databaseName, key, value.toJS);

/// The [nth] `get` made on [databaseName] from now on (1: the next) throws a `DOMException` named
/// [errorName]; the others go through.
void getThrowsAt(String databaseName, int nth, String errorName) => patch('''
(function () {
  const proto = IDBObjectStore.prototype;
  const original = proto.get;
  let count = 0;
  proto.get = function (...args) {
    if (this.transaction.db.name === '$databaseName' && ++count === $nth) {
      throw new DOMException('injected by the test', '$errorName');
    }
    return original.apply(this, args);
  };
  return function () { proto.get = original; };
})''');

/// The next `put` for [key] on [databaseName] keeps its transaction busy for [ms] milliseconds
/// after the put (one get after another), and `abort()` of a transaction of that database throws
/// an `InvalidStateError` meanwhile, as for a transaction that is committing: a time limit that
/// ends in between reports a timeout for a write that lands.
void putOutlastsTheLimit(String databaseName, String key, int ms) => patch('''
(function () {
  const store = IDBObjectStore.prototype;
  const put = store.put;
  const get = store.get;
  const transaction = IDBTransaction.prototype;
  const abort = transaction.abort;
  let armed = true;
  let busy = false;
  store.put = function (...args) {
    const request = put.apply(this, args);
    if (armed && this.transaction.db.name === '$databaseName' && args[1] === '$key') {
      armed = false;
      busy = true;
      const end = Date.now() + $ms;
      const self = this;
      const next = function () {
        if (Date.now() >= end) { busy = false; return; }
        get.call(self, 'busy').onsuccess = next;
      };
      next();
    }
    return request;
  };
  transaction.abort = function () {
    if (busy && this.db.name === '$databaseName') {
      throw new DOMException('the transaction is committing', 'InvalidStateError');
    }
    return abort.call(this);
  };
  return function () { store.put = put; transaction.abort = abort; };
})''');

/// The first [times] requests (get, put, delete) abort their transaction from script right after
/// they are made: the abort carries no error of its own, as when the browser closes a connection.
void requestsAbort(int times) => patch('''
(function () {
  const proto = IDBObjectStore.prototype;
  const originals = {};
  let left = $times;
  for (const name of ['get', 'put', 'delete']) {
    originals[name] = proto[name];
    proto[name] = function (...args) {
      const request = originals[name].apply(this, args);
      if (left > 0) {
        left--;
        this.transaction.abort();
      }
      return request;
    };
  }
  return function () {
    for (const name of ['get', 'put', 'delete']) { proto[name] = originals[name]; }
  };
})''');

/// `IDBDatabase.prototype.transaction` throws a `DOMException` named [errorName] for
/// [databaseName] while the patch is on. Returns the undo.
void Function() transactionsThrow(String databaseName, String errorName) =>
    patch('''
(function () {
  const proto = IDBDatabase.prototype;
  const original = proto.transaction;
  proto.transaction = function (...args) {
    if (this.name === '$databaseName') {
      throw new DOMException('injected by the test', '$errorName');
    }
    return original.apply(this, args);
  };
  return function () { proto.transaction = original; };
})''');

/// Runs [body] synchronously right before the next `readwrite` transaction on [databaseName] is
/// made: after the looks that came before it, as another tab's process could run at that moment.
/// A transaction that [body] makes itself is queued by the browser ahead of that one.
void beforeNextReadwrite(String databaseName, void Function() body) {
  final String hook = _hook((() => body()).toJS);
  patch('''
(function () {
  const proto = IDBDatabase.prototype;
  const original = proto.transaction;
  let done = false;
  proto.transaction = function (...args) {
    if (!done && this.name === '$databaseName' && args[1] === 'readwrite') {
      done = true;
      globalThis.$hook();
    }
    return original.apply(this, args);
  };
  return function () { proto.transaction = original; delete globalThis.$hook; };
})''');
}

/// For every message posted on the channel [channelName] from now on: the number of `readwrite`
/// transactions on [databaseName] that had neither completed nor aborted at that moment
/// (observation only). The listeners are added when a transaction is made, so they run before
/// the handlers of the code under test.
List<int> recordPosts(String databaseName, String channelName) {
  final List<int> posts = <int>[];
  final String hook = _hook(
    ((JSNumber open) {
      posts.add(open.toDartInt);
    }).toJS,
  );
  patch('''
(function () {
  const db = IDBDatabase.prototype;
  const transaction = db.transaction;
  const channel = BroadcastChannel.prototype;
  const post = channel.postMessage;
  let open = 0;
  db.transaction = function (...args) {
    const made = transaction.apply(this, args);
    if (this.name === '$databaseName' && made.mode === 'readwrite') {
      open++;
      let ended = false;
      const end = function () { if (!ended) { ended = true; open--; } };
      made.addEventListener('complete', end);
      made.addEventListener('abort', end);
    }
    return made;
  };
  channel.postMessage = function (...args) {
    if (this.name === '$channelName') { globalThis.$hook(open); }
    return post.apply(this, args);
  };
  return function () {
    db.transaction = transaction;
    channel.postMessage = post;
    delete globalThis.$hook;
  };
})''');
  return posts;
}
