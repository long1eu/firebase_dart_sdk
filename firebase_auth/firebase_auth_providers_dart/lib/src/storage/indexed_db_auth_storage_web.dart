import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math' as math;

import 'package:firebase_auth_providers_dart/src/auth_storage.dart';
import 'package:firebase_auth_providers_dart/src/storage/indexed_db_types.dart';
import 'package:firebase_auth_providers_dart/src/storage/web_auth_storage_web.dart';
import 'package:meta/meta.dart';
import 'package:web/web.dart' as web;

/// An [AuthStorage] in an IndexedDB database of the origin (the JS SDK's
/// `indexedDBLocalPersistence`).
///
/// The session survives closing the browser and is shared by the tabs and workers of the origin.
/// Each value is a string under its key in the object store [objectStoreName] of the database
/// [databaseName], version [databaseVersion]. This is not the JS SDK's format: it uses its own
/// database (not `firebaseLocalStorageDb`), and the JS SDK cannot read these sessions.
///
/// * [write] completes when the transaction has completed, with `durability: 'strict'`: the browser
///   has committed it then, not only accepted it.
/// * The calls on one instance run one at a time, in the order they were made.
/// * Every request (the open, a transaction) has [requestTimeout] to finish. A request that takes
///   longer is aborted and throws an [IndexedDbTimeoutException]; the calls behind it go on.
/// * The connection is opened at the first call and kept. It is closed when another connection
///   asks for a new version or deletes the database (`versionchange`), and dropped when the browser
///   closes it (the user cleared the site data). The next call opens it again. A call that
///   finds the connection closed when its transaction starts, or whose transaction is aborted
///   without an error of its own (or with an `AbortError`, as when the browser closes the
///   connection), reopens once and tries again.
/// * A failure throws an [IndexedDbAuthStorageException], which names the operation, the key and
///   the browser's error, never the value. Nothing is logged.
///
/// Check [isAvailable] first where IndexedDB may be missing or refused (some private windows,
/// blocked site data, a worker without it), or use [BestWebAuthStorage], which does that and falls
/// back to `localStorage` or memory.
///
/// **What the storage exposes.** Like `localStorage`, IndexedDB is readable by every script of the
/// origin: a cross-site scripting flaw gives the refresh token (which does not expire) away. See
/// [WebAuthStorage].
///
/// **Other tabs.** Every write that the browser committed is announced on a `BroadcastChannel`
/// named `firebase_auth_providers_dart:<databaseName>`, with the key only, never the value. While
/// [changes] of a key is listened to, a message for the key makes this object read the watched
/// keys in a `readonly` transaction, and the stream emits when a value differs from the last one
/// this object read, wrote or saw. Another object on the same database, in this page or another
/// tab, counts as someone else; the writes of this object never emit.
///
/// * The same read is made when the page becomes visible (`visibilitychange`), gets the focus
///   (`focus`) or comes back from the back/forward cache (`pageshow`): a tab that was frozen may
///   have missed a message.
/// * A read that fails is made again after 250 ms, then after twice as long each time, at most
///   30 s, until one succeeds.
/// * At `pagehide` the connection, the channel and the timers are closed, so that the page can go
///   into the back/forward cache; `pageshow` opens them again.
/// * Only where `BroadcastChannel` does not exist, the watched keys are read every [pollInterval]
///   (800 ms by default, as in the JS SDK) instead.
/// * A service worker that writes without this class is not heard until one of the events above.
///
/// **A conditional write.** [writeIf] looks at the stored value and writes in one `readwrite`
/// transaction. The browser runs such transactions on one store one after another, across all
/// tabs, so no other write lands between the look and the write.
///
/// On the Dart VM the constructor throws an [UnsupportedError] and [isAvailable] returns false.
///
/// ```dart
/// final FirebaseAuth auth = await FirebaseAuth.forApp(
///   app,
///   storage: IndexedDbAuthStorage(),
/// );
/// ```
class IndexedDbAuthStorage implements ObservableAuthStorage {
  /// A storage in the IndexedDB database [databaseName], whose requests each have [requestTimeout]
  /// to finish, and whose [changes] look for the changes of other tabs every [pollInterval] where
  /// the browser has no `BroadcastChannel`. Does no I/O: the database is opened (and created) at
  /// the first [read] or [write].
  IndexedDbAuthStorage({
    this.databaseName = defaultDatabaseName,
    this.requestTimeout = defaultRequestTimeout,
    this.pollInterval = defaultPollInterval,
  }) {
    if (databaseName.isEmpty) {
      throw ArgumentError.value(
        databaseName,
        'databaseName',
        'must not be empty',
      );
    }
    if (requestTimeout <= Duration.zero) {
      throw ArgumentError.value(
        requestTimeout,
        'requestTimeout',
        'must be positive',
      );
    }
    if (pollInterval <= Duration.zero) {
      throw ArgumentError.value(
        pollInterval,
        'pollInterval',
        'must be positive',
      );
    }
  }

  /// The database used when none is given. Only a database of this name is deleted and created
  /// again when it exists without the object store [objectStoreName].
  static const String defaultDatabaseName = 'firebase_auth_providers_dart';

  /// The object store that holds the sessions, by key.
  static const String objectStoreName = 'sessions';

  /// The version the database is opened with.
  // Raising it locks out the tabs that still run older code: their versionchange handler closes
  // their connection, and every open they make afterwards asks for the lower version and fails
  // with a VersionError until they reload.
  static const int databaseVersion = 1;

  /// The time one request has when none is given (the JS SDK's limit).
  static const Duration defaultRequestTimeout = Duration(milliseconds: 2500);

  /// How often [changes] reads the watched keys when none is given (the JS SDK's
  /// `_POLLING_INTERVAL_MS`).
  static const Duration defaultPollInterval = Duration(milliseconds: 800);

  /// The key under which [isAvailable] writes, reads back and deletes its probe value.
  static const String probeKey = '.availability-probe';

  /// The name of the IndexedDB database.
  final String databaseName;

  /// The time each request (the open, the deletion of a database, a transaction) has to finish.
  final Duration requestTimeout;

  /// How often [changes] reads the keys that are listened to, where there is no
  /// `BroadcastChannel`.
  final Duration pollInterval;

  /// The first wait before a failed read of [changes] is made again; doubled up to [_lastRetry].
  static const Duration _firstRetry = Duration(milliseconds: 250);
  static const Duration _lastRetry = Duration(seconds: 30);

  /// The name of the channel on which the writes to [databaseName] are announced.
  String get _channelName => 'firebase_auth_providers_dart:$databaseName';

  web.IDBDatabase? _db;

  /// The listeners of [changes], by key.
  final Map<String, Set<MultiStreamController<void>>> _watchers =
      <String, Set<MultiStreamController<void>>>{};

  /// The last value of each key that this object read, wrote or saw.
  final Map<String, String?> _known = <String, String?>{};

  /// The channel of the announcements; null until the first write or listener, after [close] and
  /// while the page is hidden.
  web.BroadcastChannel? _channel;

  /// Whether a `BroadcastChannel` could not be made: then the poll replaces it.
  bool _channelMissing = false;

  /// Every reason to look again, before any read: the key of a message, or null for all keys (the
  /// page became visible, got the focus or was shown again, or a poll is due).
  final StreamController<String?> _triggers =
      StreamController<String?>.broadcast(sync: true);

  /// The listeners of [_triggered].
  int _triggerListeners = 0;

  Timer? _pollTimer;
  Timer? _retryTimer;
  Duration _retryDelay = _firstRetry;
  bool _reading = false;
  bool _readAgain = false;
  bool _pageHidden = false;
  List<(web.EventTarget, String, JSFunction)>? _lifecycle;
  int _polls = 0;
  int _syncReads = 0;

  /// Counts the connections opened, so that the event of an older one does not drop a newer one.
  int _generation = 0;

  Future<void> _last = Future<void>.value();

  /// Whether IndexedDB can be used here: it exists, and a value written to [databaseName] (under
  /// [probeKey]) reads back the same and can be deleted. False in a private window or with site
  /// data blocked where the browser refuses IndexedDB, in a worker without it, on the Dart VM, and
  /// when a request of the probe takes longer than [timeout] (a connection that blocks the open).
  /// Never throws.
  static Future<bool> isAvailable({
    String databaseName = defaultDatabaseName,
    Duration timeout = defaultRequestTimeout,
  }) async {
    if (databaseName.isEmpty || timeout <= Duration.zero) {
      return false;
    }
    final IndexedDbAuthStorage storage = IndexedDbAuthStorage(
      databaseName: databaseName,
      requestTimeout: timeout,
    );
    try {
      return await storage._available();
    } finally {
      // Queued behind the probe; never fails.
      unawaited(storage.close());
    }
  }

  /// The probe of [isAvailable] on this storage's own connection, which stays open for the calls
  /// that follow. The probe key is written with `durability: 'relaxed'`. Never throws.
  Future<bool> _available() async {
    if (_factory() == null) {
      return false;
    }
    try {
      return await _probe();
    } on Object {
      // The answer is "not available"; what failed does not matter to the caller.
      return false;
    }
  }

  /// Writes, reads back and deletes the probe value; whether it came back the same.
  Future<bool> _probe() async {
    final String value = 'probe ${DateTime.now().microsecondsSinceEpoch}';
    await write(probeKey, value);
    final String? back = await read(probeKey);
    await write(probeKey, null);
    return back == value;
  }

  /// Whether IndexedDB exists here, for the choice of [BestWebAuthStorage]: not whether it answers
  /// now. Runs on this storage's own connection. Never throws.
  ///
  /// False only when the browser says that there is none: no `indexedDB` on the global, a
  /// `SecurityError` from the open or from the probe transaction, or an `InvalidStateError` from
  /// the open itself (blocked site data, private modes that refuse IndexedDB). Everything else is
  /// true: the probe passed, timed out, waits behind another connection, or failed with another
  /// error (`QuotaExceededError`, `UnknownError`, `VersionError`, an `InvalidStateError` of the
  /// probe transaction, which is a connection that was closing). A busy database may hold a
  /// session; calling it absent would hide the session, calling it present only makes its
  /// failures loud.
  Future<bool> _present() async {
    if (_factory() == null) {
      return false;
    }
    try {
      await _serial(_database);
    } on IndexedDbAuthStorageException catch (e) {
      return e.name != 'SecurityError' && e.name != 'InvalidStateError';
    } on Object {
      return true;
    }
    try {
      await _probe();
    } on IndexedDbAuthStorageException catch (e) {
      return e.name != 'SecurityError';
    } on Object {
      return true;
    }
    return true;
  }

  @override
  Future<String?> read(String key) => _serial(() async {
    final String? value = await _transact<String?>(
      IndexedDbOperation.read,
      key,
      (web.IDBTransaction transaction, IndexedDbOperation operation) =>
          _run(transaction, operation, key, null),
    );
    _known[key] = value;
    return value;
  });

  @override
  Future<void> write(String key, String? value) {
    _connectFor(key);
    return _serial(() => _write(key, value));
  }

  Future<void> _write(String key, String? value) async {
    await _transact<void>(
      value == null ? IndexedDbOperation.delete : IndexedDbOperation.write,
      key,
      (web.IDBTransaction transaction, IndexedDbOperation operation) =>
          _run(transaction, operation, key, value),
    );
    _known[key] = value;
  }

  /// [write], unless [skip] answers true directly before the request is made (behind the calls
  /// made before). Whether it wrote.
  Future<bool> _writeUnless(String key, String? value, bool Function() skip) {
    _connectFor(key);
    return _serial(() async {
      if (skip()) {
        return false;
      }
      await _write(key, value);
      return true;
    });
  }

  /// Stores [value] under [key] only when [replaces] answers true for the value stored now, in
  /// one `readwrite` transaction with `durability: 'strict'`: the stored value is read, [replaces]
  /// is called while the transaction is active, and the value is put in the same transaction or
  /// not at all. See [ObservableAuthStorage.writeIf].
  ///
  /// * [replaces] gets null for no entry and for an entry that is not a string.
  /// * [replaces] is called again when the step is run again (the connection was closed under the
  ///   transaction).
  /// * A [replaces] that throws aborts the transaction, and its error is thrown.
  /// * An [IndexedDbTimeoutException] means "unknown": the transaction is aborted when the time
  ///   is up, but a transaction that is already committing cannot be aborted, so the value may
  ///   still be written.
  @override
  Future<({bool written, String? existing})> writeIf(
    String key,
    String value,
    bool Function(String? existing) replaces,
  ) {
    _connectFor(key);
    return _serial(() => _writeIf(key, value, replaces));
  }

  Future<({bool written, String? existing})> _writeIf(
    String key,
    String value,
    bool Function(String? existing) replaces,
  ) async {
    final ({String? existing, _Change? change}) step = await _step(
      IndexedDbOperation.write,
      key,
      (String? existing) => replaces(existing) ? _Change(value) : null,
    );
    return (written: step.change != null, existing: step.existing);
  }

  /// [writeIf], unless [skip] answers true directly before the request is made (behind the calls
  /// made before); null then.
  Future<({bool written, String? existing})?> _writeIfUnless(
    String key,
    String value,
    bool Function(String? existing) replaces,
    bool Function() skip,
  ) {
    _connectFor(key);
    return _serial(() async {
      if (skip()) {
        return null;
      }
      return _writeIf(key, value, replaces);
    });
  }

  /// One `readwrite` transaction, behind the calls made before: reads [key], then [decide] chooses,
  /// while the transaction is active, what is done in the same transaction: a put, a delete
  /// ([_Change] of null) or nothing (null). [atComplete] runs when the transaction has completed,
  /// in its `complete` event. [decide] runs again when the step is run again.
  Future<({String? existing, _Change? change})> _settleStep(
    String key,
    _Change? Function(String? existing) decide,
    void Function(_Change? change) atComplete,
  ) {
    _connectFor(key);
    return _serial(
      () => _step(
        IndexedDbOperation.migrate,
        key,
        decide,
        atComplete: atComplete,
      ),
    );
  }

  Future<({String? existing, _Change? change})> _step(
    IndexedDbOperation operation,
    String key,
    _Change? Function(String? existing) decide, {
    void Function(_Change? change)? atComplete,
  }) async {
    final ({String? existing, _Change? change}) step = await _transact(
      operation,
      key,
      (web.IDBTransaction transaction, IndexedDbOperation operation) =>
          _runStep(transaction, operation, key, decide, atComplete),
      readwrite: true,
    );
    final _Change? change = step.change;
    _known[key] = change == null ? step.existing : change.value;
    return step;
  }

  /// Emits when another object (another tab, or another storage on [databaseName]) changed [key]:
  /// see "Other tabs" in [IndexedDbAuthStorage]. The channel is open while at least one stream is
  /// listened to. A key whose value this object does not know yet is read at the first listen, so
  /// that the first read after a message compares with it.
  @override
  Stream<void> changes(String key) => Stream<void>.multi((
    MultiStreamController<void> controller,
  ) {
    _watchers
        .putIfAbsent(key, () => <MultiStreamController<void>>{})
        .add(controller);
    if (!_known.containsKey(key)) {
      // Only fills [_known]; a failure leaves it to the first read after a message.
      unawaited(read(key).then<void>((_) {}, onError: (Object _) {}));
    }
    _connect();
    controller.onCancel = () => _unwatch(key, controller);
  });

  /// The reasons to look at [BestWebAuthStorage]'s marker, which is not in IndexedDB: the key of
  /// every message, and null for every key (a catch-up event, a poll where there is no channel).
  /// While it is listened to, the channel is open (or the poll runs), also with no listener of
  /// [changes].
  Stream<String?> get _triggered =>
      Stream<String?>.multi((MultiStreamController<String?> controller) {
        _triggerListeners++;
        _connect();
        final StreamSubscription<String?> subscription = _triggers.stream
            .listen(controller.addSync);
        controller.onCancel = () {
          _triggerListeners--;
          _syncPollTimer();
          return subscription.cancel();
        };
      });

  /// The number of polls started so far (only where there is no `BroadcastChannel`), for tests.
  @visibleForTesting
  int get pollCount => _polls;

  /// Whether the poll runs: there is no `BroadcastChannel`, someone listens and the page is not
  /// hidden. For tests.
  @visibleForTesting
  bool get isPolling => _pollTimer != null;

  /// Ends the streams of [changes], closes the channel and stops the timers at once, then closes
  /// the connection once the calls made before have finished. A later [read] or [write] opens it
  /// again, and a later listen to [changes] hears again. Never fails.
  Future<void> close() {
    final List<MultiStreamController<void>> controllers =
        <MultiStreamController<void>>[
          for (final Set<MultiStreamController<void>> set in _watchers.values)
            ...set,
        ];
    _watchers.clear();
    _disconnect();
    _forgetPageLifecycle();
    for (final MultiStreamController<void> controller in controllers) {
      controller.closeSync();
    }
    return _serial(() async => _drop());
  }

  void _unwatch(String key, MultiStreamController<void> controller) {
    final Set<MultiStreamController<void>>? set = _watchers[key];
    if (set == null) {
      return;
    }
    set.remove(controller);
    if (set.isEmpty) {
      _watchers.remove(key);
    }
    if (_watchers.isEmpty) {
      _retryTimer?.cancel();
      _retryTimer = null;
      _retryDelay = _firstRetry;
      _syncPollTimer();
    }
  }

  /// [_connect] for a call on [key]; the probe opens nothing.
  void _connectFor(String key) {
    if (key != probeKey) {
      _connect();
    }
  }

  /// Opens the channel, and listens to the events of the page, unless that is done or the page is
  /// hidden. Where no channel can be made, the poll takes its place while someone listens.
  void _connect() {
    _listenToPageLifecycle();
    if (_pageHidden) {
      return;
    }
    if (_channel == null) {
      try {
        final web.BroadcastChannel channel = web.BroadcastChannel(_channelName);
        channel.onmessage = ((web.MessageEvent event) {
          if (identical(_channel, channel)) {
            _onMessage(event);
          }
        }).toJS;
        _channel = channel;
        _channelMissing = false;
      } on Object {
        // No BroadcastChannel here (an old browser, some workers).
        _channelMissing = true;
      }
    }
    _syncPollTimer();
  }

  /// Closes the channel and stops every timer.
  void _disconnect() {
    final web.BroadcastChannel? channel = _channel;
    _channel = null;
    if (channel != null) {
      try {
        channel.onmessage = null;
        channel.close();
      } on Object {
        // Already closed.
      }
    }
    _pollTimer?.cancel();
    _pollTimer = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    _retryDelay = _firstRetry;
    _readAgain = false;
  }

  /// The poll runs exactly while there is no channel, someone listens and the page is shown.
  void _syncPollTimer() {
    final bool wanted =
        _channelMissing &&
        !_pageHidden &&
        (_watchers.isNotEmpty || _triggerListeners > 0);
    if (!wanted) {
      _pollTimer?.cancel();
      _pollTimer = null;
    } else {
      _pollTimer ??= Timer.periodic(pollInterval, (_) {
        _polls++;
        _lookAgain(null);
      });
    }
  }

  /// Tells another tab's objects that [key] was written. Only the key: the value is a credential.
  /// Best effort.
  void _announce(String key) {
    if (key == probeKey) {
      return;
    }
    try {
      final JSObject message = JSObject()..['key'] = key.toJS;
      final web.BroadcastChannel? channel = _channel;
      if (channel != null) {
        channel.postMessage(message);
      } else {
        // Closed meanwhile ([close] was called, or the page was hidden, while the write was under
        // way): a channel for this one message, so that nothing stays open afterwards.
        web.BroadcastChannel(_channelName)
          ..postMessage(message)
          ..close();
      }
    } on Object {
      // The other tabs find the change at their next catch-up.
    }
  }

  void _onMessage(web.MessageEvent event) {
    final String? key;
    try {
      final JSAny? data = event.data;
      if (data == null || !data.typeofEquals('object')) {
        return;
      }
      final JSAny? named = (data as JSObject)['key'];
      if (named == null || !named.typeofEquals('string')) {
        return;
      }
      key = (named as JSString).toDart;
    } on Object {
      // Not a message of this class.
      return;
    }
    _lookAgain(key);
  }

  /// A reason to look again: [key] was written elsewhere, or (null) anything may have been.
  void _lookAgain(String? key) {
    _triggers.add(key);
    if (key == null ? _watchers.isNotEmpty : _watchers.containsKey(key)) {
      // A new reason reads at once and starts the waits of the retry over.
      _retryTimer?.cancel();
      _retryTimer = null;
      _retryDelay = _firstRetry;
      _syncRead();
    }
  }

  /// Reads the watched keys, behind the calls made before, and tells the listeners of the keys
  /// whose value changed. One read at a time; a reason that comes during a read queues exactly one
  /// more. A read that fails is made again later.
  void _syncRead() {
    if (_watchers.isEmpty || _pageHidden) {
      return;
    }
    if (_reading) {
      _readAgain = true;
      return;
    }
    _reading = true;
    _syncReads++;
    unawaited(
      _serial(_readWatched).then<void>((bool read) {
        _reading = false;
        if (_readAgain) {
          _readAgain = false;
          _syncRead();
        } else if (read) {
          _retryDelay = _firstRetry;
        } else if (_watchers.isNotEmpty && !_pageHidden) {
          final Duration delay = _retryDelay;
          _retryDelay = delay * 2 > _lastRetry ? _lastRetry : delay * 2;
          _retryTimer?.cancel();
          _retryTimer = Timer(delay, () {
            _retryTimer = null;
            _syncRead();
          });
        }
      }),
    );
  }

  /// Whether every watched key could be read.
  Future<bool> _readWatched() async {
    for (final String key in List<String>.of(_watchers.keys)) {
      final String? stored;
      try {
        stored = await _transact<String?>(
          IndexedDbOperation.read,
          key,
          (web.IDBTransaction transaction, IndexedDbOperation operation) =>
              _run(transaction, operation, key, null),
        );
      } on Object {
        // Read again later: see [_syncRead].
        return false;
      }
      final bool knew = _known.containsKey(key);
      final String? before = _known[key];
      _known[key] = stored;
      if (!knew || before == stored) {
        continue;
      }
      final Set<MultiStreamController<void>>? set = _watchers[key];
      if (set == null) {
        continue;
      }
      for (final MultiStreamController<void> controller
          in List<MultiStreamController<void>>.of(set)) {
        controller.add(null);
      }
    }
    return true;
  }

  /// At `pagehide` the connection, the channel and the timers are closed, whether or not anybody
  /// listens: an open channel or transaction would keep the page out of the back/forward cache.
  /// `pageshow` opens the channel again when someone listens, and reads once; so do a page that
  /// becomes visible and a window that gets the focus, which may have missed a message.
  void _listenToPageLifecycle() {
    if (_lifecycle != null) {
      return;
    }
    final List<(web.EventTarget, String, JSFunction)> added = _lifecycle =
        <(web.EventTarget, String, JSFunction)>[];
    void listen(web.EventTarget target, String type, void Function() handle) {
      final JSFunction listener = ((web.Event _) => handle()).toJS;
      target.addEventListener(type, listener);
      added.add((target, type, listener));
    }

    try {
      final web.EventTarget global = globalContext as web.EventTarget;
      listen(global, 'pagehide', () {
        _pageHidden = true;
        _disconnect();
        unawaited(_serial(() async => _drop()));
      });
      listen(global, 'pageshow', () {
        _pageHidden = false;
        if (_watchers.isNotEmpty || _triggerListeners > 0) {
          _connect();
        }
        _lookAgain(null);
      });
      listen(global, 'focus', () {
        if (!_pageHidden) {
          _lookAgain(null);
        }
      });
    } on Object {
      // No event target here: nothing pauses, and nothing catches up.
    }
    try {
      // A worker has no document.
      final web.Document? document = globalContext.getProperty<web.Document?>(
        'document'.toJS,
      );
      if (document != null) {
        listen(document, 'visibilitychange', () {
          if (!_pageHidden && document.visibilityState == 'visible') {
            _lookAgain(null);
          }
        });
      }
    } on Object {
      // As without a document.
    }
  }

  void _forgetPageLifecycle() {
    final List<(web.EventTarget, String, JSFunction)>? added = _lifecycle;
    _lifecycle = null;
    _pageHidden = false;
    if (added == null) {
      return;
    }
    for (final (web.EventTarget target, String type, JSFunction listener)
        in added) {
      try {
        target.removeEventListener(type, listener);
      } on Object {
        // Nothing was added.
      }
    }
  }

  Future<T> _serial<T>(Future<T> Function() operation) {
    final Future<T> next = _last.then((_) => operation());
    _last = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  void _drop() {
    final web.IDBDatabase? db = _db;
    _db = null;
    _generation++;
    if (db != null) {
      try {
        db.close();
      } on Object {
        // Already closed.
      }
    }
  }

  /// Runs [run] in a transaction for [operation] on [key]; again, once, on a connection opened
  /// anew when the connection was closed under it.
  Future<T> _transact<T>(
    IndexedDbOperation operation,
    String key,
    Future<T> Function(web.IDBTransaction transaction, IndexedDbOperation op)
    run, {
    bool readwrite = false,
  }) async {
    for (int attempt = 0; ; attempt++) {
      final bool mayRetry = attempt == 0;
      final web.IDBDatabase db = await _database();
      final web.IDBTransaction transaction;
      try {
        transaction = _begin(db, operation, key, readwrite: readwrite);
      } on Object catch (e) {
        // InvalidStateError: the connection was closed (the database was deleted, or a
        // versionchange closed it) before this one heard of it.
        _drop();
        if (mayRetry) {
          continue;
        }
        throw _error(operation, key, e, 'the transaction could not start');
      }
      try {
        return await run(transaction, operation);
      } on _AbortedByBrowser catch (aborted) {
        // A forced close (site data cleared) aborts the transactions before the close event bumps
        // the generation: reopen whatever the generation says.
        _drop();
        if (mayRetry) {
          continue;
        }
        throw aborted.exception;
      }
    }
  }

  static web.IDBTransaction _begin(
    web.IDBDatabase db,
    IndexedDbOperation operation,
    String key, {
    bool readwrite = false,
  }) {
    if (operation == IndexedDbOperation.read && !readwrite) {
      return db.transaction(objectStoreName.toJS, 'readonly');
    }
    return db.transaction(
      objectStoreName.toJS,
      'readwrite',
      web.IDBTransactionOptions(
        durability: key == probeKey ? 'relaxed' : 'strict',
      ),
    );
  }

  Future<String?> _run(
    web.IDBTransaction transaction,
    IndexedDbOperation operation,
    String key,
    String? value,
  ) {
    final Completer<String?> done = Completer<String?>();
    final web.IDBRequest request;
    try {
      final web.IDBObjectStore store = transaction.objectStore(objectStoreName);
      request = switch (operation) {
        IndexedDbOperation.read => store.get(key.toJS),
        IndexedDbOperation.write => store.put(value!.toJS, key.toJS),
        _ => store.delete(key.toJS),
      };
    } on Object catch (e) {
      _abort(transaction);
      return Future<String?>.error(
        _error(operation, key, e, 'the request could not start'),
      );
    }
    JSAny? result;
    request.onsuccess = ((web.Event _) {
      result = request.result;
    }).toJS;
    transaction.oncomplete = ((web.Event _) {
      if (operation != IndexedDbOperation.read) {
        // Committed, also when the wait for it has ended: the other tabs hear of it.
        _announce(key);
      }
      if (!done.isCompleted) {
        _completeRead(done, operation, key, result);
      }
    }).toJS;
    transaction.onabort = ((web.Event _) {
      if (done.isCompleted) {
        return;
      }
      final web.DOMException? error =
          transaction.error ?? _requestError(request);
      final IndexedDbAuthStorageException exception = _error(
        operation,
        key,
        error,
        'aborted',
      );
      done.completeError(
        error == null || error.name == 'AbortError'
            ? _AbortedByBrowser(exception)
            : exception,
      );
    }).toJS;
    return _limited(done, operation, key, () => _abort(transaction));
  }

  /// The step of [_step] in [transaction].
  Future<({String? existing, _Change? change})> _runStep(
    web.IDBTransaction transaction,
    IndexedDbOperation operation,
    String key,
    _Change? Function(String? existing) decide,
    void Function(_Change? change)? atComplete,
  ) {
    final Completer<({String? existing, _Change? change})> done =
        Completer<({String? existing, _Change? change})>();
    final web.IDBObjectStore store;
    final web.IDBRequest request;
    try {
      store = transaction.objectStore(objectStoreName);
      request = store.get(key.toJS);
    } on Object catch (e) {
      _abort(transaction);
      return Future<({String? existing, _Change? change})>.error(
        _error(operation, key, e, 'the request could not start'),
      );
    }
    String? existing;
    _Change? change;
    web.IDBRequest? second;
    request.onsuccess = ((web.Event _) {
      if (done.isCompleted) {
        // The time was up: nothing more is asked of this transaction.
        return;
      }
      final JSAny? stored = request.result;
      existing = stored != null && stored.typeofEquals('string')
          ? (stored as JSString).toDart
          : null;
      try {
        change = decide(existing);
      } on Object catch (e, stackTrace) {
        _abort(transaction);
        done.completeError(e, stackTrace);
        return;
      }
      final _Change? chosen = change;
      if (chosen == null) {
        return;
      }
      final String? value = chosen.value;
      try {
        second = value == null
            ? store.delete(key.toJS)
            : store.put(value.toJS, key.toJS);
      } on Object catch (e) {
        _abort(transaction);
        done.completeError(
          _error(operation, key, e, 'the request could not start'),
        );
      }
    }).toJS;
    transaction.oncomplete = ((web.Event _) {
      if (change != null) {
        // Committed, also when the wait for it has ended: the other tabs hear of it.
        _announce(key);
      }
      if (!done.isCompleted) {
        atComplete?.call(change);
        done.complete((existing: existing, change: change));
      }
    }).toJS;
    transaction.onabort = ((web.Event _) {
      if (done.isCompleted) {
        return;
      }
      final web.IDBRequest? put = second;
      final web.DOMException? error =
          transaction.error ??
          (put == null ? null : _requestError(put)) ??
          _requestError(request);
      final IndexedDbAuthStorageException exception = _error(
        operation,
        key,
        error,
        'aborted',
      );
      done.completeError(
        error == null || error.name == 'AbortError'
            ? _AbortedByBrowser(exception)
            : exception,
      );
    }).toJS;
    return _limited(done, operation, key, () => _abort(transaction));
  }

  void _completeRead(
    Completer<String?> done,
    IndexedDbOperation operation,
    String key,
    JSAny? stored,
  ) {
    if (operation != IndexedDbOperation.read || stored.isUndefinedOrNull) {
      done.complete(null);
    } else if (stored.typeofEquals('string')) {
      done.complete((stored as JSString).toDart);
    } else {
      done.completeError(
        _error(operation, key, null, 'the stored entry is not a string'),
      );
    }
  }

  /// Waits for [done] at most [requestTimeout]. When the time is up first, the wait ends with an
  /// [IndexedDbTimeoutException], then [cancel] runs (it aborts the transaction).
  Future<T> _limited<T>(
    Completer<T> done,
    IndexedDbOperation operation,
    String? key,
    void Function() cancel,
  ) {
    final Timer timer = Timer(requestTimeout, () {
      if (done.isCompleted) {
        return;
      }
      done.completeError(
        IndexedDbTimeoutException(
          operation: operation,
          databaseName: databaseName,
          key: key,
          timeout: requestTimeout,
        ),
      );
      cancel();
    });
    return done.future.whenComplete(timer.cancel);
  }

  static web.DOMException? _requestError(web.IDBRequest request) {
    try {
      return request.error;
    } on Object {
      // InvalidStateError: the request has not finished.
      return null;
    }
  }

  static void _abort(web.IDBTransaction transaction) {
    try {
      transaction.abort();
    } on Object {
      // Already finished.
    }
  }

  /// An exception for [operation] on [key] with the `name` and `message` of [cause] (a
  /// `DOMException` or another JS error), read through interop; [fallback] when it has none.
  IndexedDbAuthStorageException _error(
    IndexedDbOperation operation,
    String? key,
    Object? cause,
    String fallback,
  ) => IndexedDbAuthStorageException(
    operation: operation,
    databaseName: databaseName,
    key: key,
    name: _jsString(cause, 'name'),
    message: _jsString(cause, 'message') ?? fallback,
  );

  /// The string [property] of the JS object [cause]; null when [cause] is not a JS object or the
  /// property is not a non-empty string.
  static String? _jsString(Object? cause, String property) {
    if (cause == null) {
      return null;
    }
    try {
      final JSAny? value = (cause as JSObject).getProperty<JSAny?>(
        property.toJS,
      );
      if (value.typeofEquals('string')) {
        final String text = (value as JSString).toDart;
        return text.isEmpty ? null : text;
      }
    } on Object {
      // Not a JS object (a Dart error): the fallback describes the failure.
    }
    return null;
  }

  Future<web.IDBDatabase> _database() async {
    final web.IDBDatabase? current = _db;
    if (current != null) {
      return current;
    }
    final web.IDBDatabase db = await _open(recreate: true);
    final int generation = ++_generation;
    db.onversionchange = ((web.Event _) {
      // Another connection deletes the database or upgrades it: let it.
      db.close();
      if (_generation == generation) {
        _db = null;
        _generation++;
      }
    }).toJS;
    db.onclose = ((web.Event _) {
      // Closed by the browser: the site data was cleared, or the disk failed.
      if (_generation == generation) {
        _db = null;
        _generation++;
      }
    }).toJS;
    return _db = db;
  }

  Future<web.IDBDatabase> _open({required bool recreate}) async {
    final web.IDBFactory factory = _factoryOrThrow();
    final Completer<web.IDBDatabase> done = Completer<web.IDBDatabase>();
    final web.IDBOpenDBRequest request;
    try {
      request = factory.open(databaseName, databaseVersion);
    } on Object catch (e) {
      throw _error(IndexedDbOperation.open, null, e, 'the open failed');
    }
    request.onupgradeneeded = ((web.Event _) {
      final web.IDBDatabase db = request.result as web.IDBDatabase;
      if (!db.objectStoreNames.contains(objectStoreName)) {
        db.createObjectStore(objectStoreName);
      }
    }).toJS;
    request.onsuccess = ((web.Event _) {
      final web.IDBDatabase db = request.result as web.IDBDatabase;
      if (done.isCompleted) {
        // Opened after the wait ended (timed out or blocked): nobody uses it.
        db.close();
        return;
      }
      done.complete(db);
    }).toJS;
    _failOn(request, done, 'the open failed', 'the open is blocked');
    final web.IDBDatabase db = await _limited(
      done,
      IndexedDbOperation.open,
      null,
      () {},
    );
    if (db.objectStoreNames.contains(objectStoreName)) {
      return db;
    }
    db.close();
    if (!recreate || databaseName != defaultDatabaseName) {
      throw _error(
        IndexedDbOperation.open,
        null,
        null,
        'the database has no object store "$objectStoreName": other code created it',
      );
    }
    // The default database without the store (created by other code): it holds nothing of ours.
    // Delete it and create it again, once, as the JS SDK does.
    await _delete(factory);
    return _open(recreate: false);
  }

  Future<void> _delete(web.IDBFactory factory) {
    final Completer<void> done = Completer<void>();
    final web.IDBOpenDBRequest request;
    try {
      request = factory.deleteDatabase(databaseName);
    } on Object catch (e) {
      return Future<void>.error(
        _error(IndexedDbOperation.open, null, e, 'the delete failed'),
      );
    }
    request.onsuccess = ((web.Event _) {
      if (!done.isCompleted) {
        done.complete();
      }
    }).toJS;
    _failOn(request, done, 'the delete failed', 'the delete is blocked');
    return _limited(done, IndexedDbOperation.open, null, () {});
  }

  /// Ends [done] with an error when [request] fails or is blocked by another connection that does
  /// not close (the request stays pending in the browser; a late open is closed by its handler).
  void _failOn(
    web.IDBOpenDBRequest request,
    Completer<Object?> done,
    String failed,
    String blocked,
  ) {
    request.onerror = ((web.Event event) {
      // Handled here: keeps the browser from reporting it as an uncaught error.
      event.preventDefault();
      if (!done.isCompleted) {
        done.completeError(
          _error(IndexedDbOperation.open, null, _requestError(request), failed),
        );
      }
    }).toJS;
    request.onblocked = ((web.Event _) {
      if (!done.isCompleted) {
        done.completeError(
          IndexedDbAuthStorageException(
            operation: IndexedDbOperation.open,
            databaseName: databaseName,
            name: 'BlockedError',
            message: '$blocked by another connection of the database',
          ),
        );
      }
    }).toJS;
  }

  web.IDBFactory _factoryOrThrow() =>
      _factory() ??
      (throw _error(
        IndexedDbOperation.open,
        null,
        null,
        'IndexedDB is not available here',
      ));

  /// The `indexedDB` of the window or worker; null where there is none, or where reading it throws
  /// (some private windows).
  static web.IDBFactory? _factory() {
    try {
      return globalContext.getProperty<web.IDBFactory?>('indexedDB'.toJS);
    } on Object {
      return null;
    }
  }
}

/// What a step writes after its look: [value], or a delete when it is null.
class _Change {
  _Change(this.value);

  final String? value;
}

/// A transaction aborted without an error of its own, or with an `AbortError`: what the browser
/// does to the transactions of a connection it closes. Retried once, then [exception] is thrown.
class _AbortedByBrowser implements Exception {
  _AbortedByBrowser(this.exception);

  final IndexedDbAuthStorageException exception;
}

/// The best persistent [AuthStorage] the browser offers, like the JS SDK's `getAuth`: an
/// [IndexedDbAuthStorage] when the browser has IndexedDB, else `localStorage`
/// ([WebAuthStorage.local]) when it can be written, else memory (`InMemoryAuthStorage`: the user
/// signs in again after a reload).
///
/// The choice ([kind]) is made once, before the first [read] or [write], and kept for the life of
/// the object. The probe runs on the connection the sessions then use. The checks never throw.
///
/// **Absent, or only busy.** IndexedDB counts as absent only when the browser says so: there is
/// no `indexedDB`, the open or the probe fails with a `SecurityError`, or the open fails with an
/// `InvalidStateError` (blocked site data, private modes that refuse it). A probe that times out,
/// waits behind another connection or fails with any other error keeps IndexedDB: the database
/// may hold a session, and choosing `localStorage` then would start the app signed out. While
/// IndexedDB does not answer, a [read] of a key throws (the app knows why nobody is signed in),
/// and a sign-in or sign-out is recorded in `localStorage` under the marker below.
///
/// **Moving from `localStorage`.** When IndexedDB is the choice, a [read] of a key that IndexedDB
/// does not have moves the session from `localStorage` (where an earlier version of the app kept
/// it with [WebAuthStorage.local] and [localStoragePrefix]): it is read there, written to
/// IndexedDB, read back and compared, and only then deleted from `localStorage`. The write is one
/// transaction that looks first: it puts only when IndexedDB still has nothing for the key, the
/// key is not marked and the copy is unchanged, so a tab that moved the copy and signed out
/// meanwhile is not written over; the key is then read again.
///
/// * IndexedDB already has a session for the key: it wins, and a copy in `localStorage` that
///   differs is deleted, unless the marker below says otherwise.
/// * The copy read back differs: the copy in IndexedDB is deleted, `localStorage` keeps the
///   session, and an [IndexedDbAuthStorageException] with [IndexedDbOperation.migrate] is thrown.
///   The next read tries again.
/// * IndexedDB fails: its exception is thrown and `localStorage` is left as it was.
/// * `localStorage` cannot be read: the read returns null, and the `onMigrationIssue` of the
///   constructor is called.
/// * `localStorage` cannot delete the key: the read returns the session, and the
///   `onMigrationIssue` of the constructor is called; a copy remains there.
///
/// **The marker.** A key can be marked in `localStorage` (an entry next to it, whose value is new
/// at every marking). **A marked key has its state in `localStorage`**: a copy there is the
/// session, no copy is "signed out", and IndexedDB may hold anything. The key is marked
///
/// * by every [write] of a tab that keeps the sessions in `localStorage` (IndexedDB is absent
///   there), which also tries to delete the key from IndexedDB;
/// * by a sign-out (`write(key, null)`) with IndexedDB, before IndexedDB is asked: the copy is
///   removed and the marker set first, so the sign-out holds when the page ends, or IndexedDB
///   does not answer, before the delete is done. The call returns normally once the marker
///   records it. Without a marker (a full or missing `localStorage`) a delete that fails throws;
/// * by a [write] of a session whose put into IndexedDB failed or timed out: the session is
///   recorded under the marker (the marker first, then the copy) and the call returns normally.
///   When `localStorage` does not take it either, the error of IndexedDB is thrown.
///
/// With IndexedDB, a marked key is read from `localStorage` without waiting for IndexedDB, and
/// its state is then written to IndexedDB in the background (the marker and the copy are read
/// inside the transaction that writes, so a sign-out made meanwhile is not overwritten); the
/// marker goes when it is still the same, the copy stays for a tab that reads `localStorage`.
/// That step is tried again (after 250 ms, doubling, at most 30 s) until it succeeds. A write
/// that finds the key marked when it has finished leaves the marked state alone: the other
/// decision was made later. [writeIf] (an update) is evaluated on the marked state when the key
/// is marked, and is never moved to the marker when IndexedDB fails: it throws.
///
/// **A marker that is lost.** Until its delete is done, a sign-out is recorded only by the marker,
/// and an app that clears `localStorage` removes it. This object remembers the sessions that such
/// a sign-out ended (the value it last saw in IndexedDB, and the copy), for as long as it lives:
/// when it finds the key unmarked, it deletes the key from IndexedDB only while one of them is
/// still there, and reads "signed out" until then. Anything else there is a newer sign-in, and
/// stays. A page that closes before that, or that never read the session from IndexedDB, leaves
/// it there, and the next load restores the user: clear `localStorage` before the sign-out, not
/// after.
///
/// When `localStorage` cannot be read for a marked key, the read throws an
/// [IndexedDbAuthStorageException] with [IndexedDbOperation.migrate] and changes nothing.
///
/// A write of a session with IndexedDB replaces the copy in `localStorage` when there is one, so
/// that the copy is never older than IndexedDB. The calls run one at a time, in order.
///
/// **Other tabs.** [changes] follows the storage in use: the messages of [IndexedDbAuthStorage],
/// or the `storage` events of [WebAuthStorage]; with memory it never emits. Every marking is
/// announced on the channel of [IndexedDbAuthStorage] (which does not need IndexedDB), and at
/// every message and catch-up event the marker is looked at: a marking this object has not seen
/// emits a change. The read that follows goes through the rules above. So a tab on IndexedDB
/// follows a sign-out of a tab on `localStorage` also when that tab could not delete from
/// IndexedDB. The tab on `localStorage` hears the writes of the tab on IndexedDB once a copy
/// exists there (after its own first write); before that, it does not see them.
///
/// On the Dart VM the constructor throws an [UnsupportedError].
///
/// ```dart
/// final FirebaseAuth auth = await FirebaseAuth.forApp(
///   app,
///   storage: BestWebAuthStorage(),
/// );
/// ```
class BestWebAuthStorage implements ObservableAuthStorage {
  /// A storage that chooses between IndexedDB (the database [databaseName]), `localStorage` (keys
  /// under [localStoragePrefix]) and memory.
  ///
  /// [onMigrationIssue] receives the key and the error of a step in `localStorage` that failed
  /// without failing the call (see [BestWebAuthStorage]); by default they are ignored. It never
  /// receives a value.
  BestWebAuthStorage({
    String databaseName = IndexedDbAuthStorage.defaultDatabaseName,
    String localStoragePrefix = '',
    void Function(String key, Object error)? onMigrationIssue,
  }) : this.forTesting(
         databaseName: databaseName,
         localStoragePrefix: localStoragePrefix,
         onMigrationIssue: onMigrationIssue,
       );

  /// A storage whose parts are replaced, for tests: [indexedDb] and [localStorage] replace the
  /// storages made from [databaseName] and [localStoragePrefix]; [indexedDbAvailable] replaces the
  /// probe of IndexedDB (true: it exists, false: it is absent), and [localStorageAvailable] the
  /// write and delete of a probe key in `localStorage`. The checks must not throw.
  @visibleForTesting
  BestWebAuthStorage.forTesting({
    String databaseName = IndexedDbAuthStorage.defaultDatabaseName,
    String localStoragePrefix = '',
    void Function(String key, Object error)? onMigrationIssue,
    IndexedDbAuthStorage? indexedDb,
    WebAuthStorage? localStorage,
    Future<bool> Function()? indexedDbAvailable,
    bool Function()? localStorageAvailable,
  }) : _indexedDb =
           indexedDb ?? IndexedDbAuthStorage(databaseName: databaseName),
       _local =
           localStorage ?? WebAuthStorage.local(prefix: localStoragePrefix),
       _onMigrationIssue = onMigrationIssue ?? _ignoreIssue,
       _indexedDbAvailable = indexedDbAvailable,
       _localStorageAvailable = localStorageAvailable ?? _localStorageWorks;

  /// The suffix of the key of the marker in `localStorage`.
  static const String _markerSuffix = '.written-without-indexeddb';

  /// The waits before a settle that failed is tried again.
  static const Duration _firstRetry = Duration(milliseconds: 250);
  static const Duration _lastRetry = Duration(seconds: 30);

  final IndexedDbAuthStorage _indexedDb;
  final WebAuthStorage _local;
  final void Function(String key, Object error) _onMigrationIssue;
  final Future<bool> Function()? _indexedDbAvailable;
  final bool Function() _localStorageAvailable;

  /// What goes before every key in `localStorage`, when the sessions are kept there or moved from
  /// there.
  String get localStoragePrefix => _local.prefix;

  /// Whether `localStorage` can be used; checked once. Without it there is nothing to move from,
  /// and no marker.
  late final bool _localWorks = _check(_localStorageAvailable);
  final InMemoryAuthStorage _memory = InMemoryAuthStorage();
  final math.Random _random = math.Random();

  Future<WebAuthStorageKind>? _kind;
  Future<void> _last = Future<void>.value();
  bool _closed = false;

  /// The listeners of [changes], by key, and the subscription to the storage in use behind each.
  final Map<String, Map<MultiStreamController<void>, StreamSubscription<void>?>>
  _followers =
      <String, Map<MultiStreamController<void>, StreamSubscription<void>?>>{};

  /// The reasons to look at the markers, while someone listens to [changes].
  StreamSubscription<String?>? _triggers;

  /// The marker of each key that this object set itself, or whose state it gave to a caller or
  /// announced to the listeners of [changes].
  final Map<String, String> _seenMarkers = <String, String>{};

  /// What a sign-out whose delete failed left in IndexedDB, as far as this object knew: the
  /// sessions it ended, by key. Its marker can be lost (the app clears `localStorage`); then
  /// IndexedDB is deleted from only while it holds one of these. Kept until a settle has
  /// succeeded. A set is replaced, never changed.
  final Map<String, Set<String>> _signedOut = <String, Set<String>>{};

  /// The keys whose settle is under way, and the timers and waits of those that are tried again.
  final Set<String> _settling = <String>{};
  final Map<String, Timer> _settleTimers = <String, Timer>{};
  final Map<String, Duration> _settleDelays = <String, Duration>{};

  /// Where the sessions are kept; the checks run at the first use of this getter, [read] or
  /// [write].
  Future<WebAuthStorageKind> get kind => _kind ??= _decide();

  Future<WebAuthStorageKind> _decide() async {
    bool indexedDb;
    try {
      indexedDb = await (_indexedDbAvailable ?? _indexedDb._present)();
    } on Object {
      // A replaced check that throws counts as absent.
      indexedDb = false;
    }
    if (indexedDb) {
      return WebAuthStorageKind.indexedDb;
    }
    return _localWorks
        ? WebAuthStorageKind.localStorage
        : WebAuthStorageKind.memory;
  }

  static bool _check(bool Function() available) {
    try {
      return available();
    } on Object {
      // A replaced check that throws counts as unavailable.
      return false;
    }
  }

  @override
  Future<String?> read(String key) => _serial(() async {
    switch (await kind) {
      case WebAuthStorageKind.indexedDb:
        return _readIndexedDb(key);
      case WebAuthStorageKind.localStorage:
        _see(key);
        return _local.read(key);
      case WebAuthStorageKind.memory:
        return _memory.read(key);
    }
  });

  @override
  Future<void> write(String key, String? value) => _serial(() async {
    _closed = false;
    switch (await kind) {
      case WebAuthStorageKind.indexedDb:
        if (!_localWorks) {
          await _indexedDb.write(key, value);
        } else if (value == null) {
          await _signOutIndexedDb(key);
        } else {
          await _writeIndexedDb(key, value);
        }
      case WebAuthStorageKind.localStorage:
        _local.write(key, value);
        _invalidateIndexedDb(key);
      case WebAuthStorageKind.memory:
        _memory.write(key, value);
        _invalidateIndexedDb(key);
    }
  });

  /// Stores [value] under [key] only when [replaces] answers true for the state of the key: the
  /// one in `localStorage` when the key is marked (before, or when IndexedDB has answered), else
  /// the one in IndexedDB, looked at and written in one transaction. With IndexedDB a failure is
  /// thrown and nothing is recorded under the marker: an update that cannot see what is stored
  /// writes nowhere. See [ObservableAuthStorage.writeIf] and "The marker" in
  /// [BestWebAuthStorage].
  @override
  Future<({bool written, String? existing})> writeIf(
    String key,
    String value,
    bool Function(String? existing) replaces,
  ) => _serial(() async {
    _closed = false;
    switch (await kind) {
      case WebAuthStorageKind.indexedDb:
        if (!_localWorks) {
          return _indexedDb.writeIf(key, value, replaces);
        }
        return _writeIfIndexedDb(key, value, replaces);
      case WebAuthStorageKind.localStorage:
        final ({bool written, String? existing}) result = await _local.writeIf(
          key,
          value,
          replaces,
        );
        if (result.written) {
          _invalidateIndexedDb(key);
        }
        return result;
      case WebAuthStorageKind.memory:
        final String? existing = _memory.read(key);
        if (!replaces(existing)) {
          return (written: false, existing: existing);
        }
        _memory.write(key, value);
        _invalidateIndexedDb(key);
        return (written: true, existing: existing);
    }
  });

  /// Emits when another tab changed [key] in the storage in use, or marked it: see "Other tabs"
  /// in [BestWebAuthStorage]. Listening makes the choice of [kind] if it was not made yet.
  @override
  Stream<void> changes(String key) =>
      Stream<void>.multi((MultiStreamController<void> controller) {
        final Map<MultiStreamController<void>, StreamSubscription<void>?> of =
            _followers.putIfAbsent(
              key,
              () => <MultiStreamController<void>, StreamSubscription<void>?>{},
            );
        of[controller] = null;
        controller.onCancel = () {
          final StreamSubscription<void>? source = of.remove(controller);
          if (of.isEmpty && identical(_followers[key], of)) {
            _followers.remove(key);
          }
          if (_followers.isEmpty) {
            unawaited(_triggers?.cancel());
            _triggers = null;
          }
          return source?.cancel();
        };
        kind.then<void>((WebAuthStorageKind kind) {
          if (!of.containsKey(controller)) {
            return;
          }
          final Stream<void>? source = switch (kind) {
            WebAuthStorageKind.indexedDb => _indexedDb.changes(key),
            WebAuthStorageKind.localStorage => _local.changes(key),
            WebAuthStorageKind.memory => null,
          };
          of[controller] = source?.listen(controller.add);
          if (source != null && _localWorks) {
            _triggers ??= _indexedDb._triggered.listen(_onTrigger);
          }
        }, onError: (Object _) {});
      });

  /// Ends the streams of [changes], closes the channel and stops the timers at once, then closes
  /// the IndexedDB connection once the calls made before (and the deletions and settles they
  /// started) have finished. A later [read] or [write] opens it again. Never fails.
  Future<void> close() {
    final List<Map<MultiStreamController<void>, StreamSubscription<void>?>>
    followers = _followers.values.toList();
    _followers.clear();
    for (final Map<MultiStreamController<void>, StreamSubscription<void>?> of
        in followers) {
      for (final MapEntry<
            MultiStreamController<void>,
            StreamSubscription<void>?
          >
          entry
          in of.entries.toList()) {
        unawaited(entry.value?.cancel());
        entry.key.closeSync();
      }
      of.clear();
    }
    unawaited(_triggers?.cancel());
    _triggers = null;
    _closed = true;
    for (final Timer timer in _settleTimers.values) {
      timer.cancel();
    }
    _settleTimers.clear();
    _settleDelays.clear();
    return _serial(_indexedDb.close);
  }

  Future<T> _serial<T>(Future<T> Function() operation) {
    final Future<T> next = _last.then((_) => operation());
    _last = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  // ---- The marker ----

  static String _markerOf(String key) => '$key$_markerSuffix';

  /// The marker of [key]; null when the key is not marked, or `localStorage` cannot be read.
  String? _markerValue(String key) => _readOld(_markerOf(key));

  bool _marked(String key) => _markerValue(key) != null;

  /// Marks [key] with a new value and announces it. Whether the marker is in `localStorage`.
  String? _mark(String key) {
    final String marker =
        '${DateTime.now().microsecondsSinceEpoch}-${_random.nextInt(0x7fffffff)}';
    try {
      _local.write(_markerOf(key), marker);
    } on Object catch (e) {
      _onMigrationIssue(key, e);
      return null;
    }
    _seenMarkers[key] = marker;
    return marker;
  }

  /// Records the session [value] of [key] under the marker: the marker first, so that a state cut
  /// in half does not read as an older copy without a marker; then the copy; then the
  /// announcement. Done only when both are in `localStorage`. When the copy cannot be written,
  /// it is removed: a marker without a copy reads "signed out", never the older session.
  bool _record(String key, String value) {
    if (_mark(key) == null) {
      return false;
    }
    try {
      _local.write(key, value);
    } on Object catch (e) {
      _onMigrationIssue(key, e);
      _deleteOld(key);
      _indexedDb._announce(key);
      return false;
    }
    _indexedDb._announce(key);
    return true;
  }

  /// The state of the marked [key], for a caller: the copy in `localStorage`.
  ///
  /// Throws when `localStorage` cannot be read: never fall back to IndexedDB's copy (it may be the
  /// one the marking replaced), and never answer null, which reads as a sign-out.
  String? _markedState(String key) {
    final String? marker = _markerValue(key);
    final String? newest;
    try {
      newest = _local.read(key);
    } on Object catch (e) {
      throw IndexedDbAuthStorageException(
        operation: IndexedDbOperation.migrate,
        databaseName: _indexedDb.databaseName,
        key: key,
        name: e.runtimeType.toString(),
        message:
            'the key is marked (its newest state is in localStorage), and localStorage cannot be '
            'read',
      );
    }
    if (marker != null) {
      _seenMarkers[key] = marker;
    }
    return newest;
  }

  /// The caller of a read gets the state of [key] now: a marker on it needs no announcement.
  void _see(String key) {
    if (!_localWorks) {
      return;
    }
    final String? marker = _markerValue(key);
    if (marker != null) {
      _seenMarkers[key] = marker;
    }
  }

  /// A marking of [key] that this object neither made nor saw: another tab decided. The listeners
  /// of [changes] hear of it, and read.
  void _noticeMarker(String key) {
    final String? marker = _markerValue(key);
    if (marker == null || _seenMarkers[key] == marker) {
      return;
    }
    _seenMarkers[key] = marker;
    final Map<MultiStreamController<void>, StreamSubscription<void>?>? of =
        _followers[key];
    if (of == null) {
      return;
    }
    for (final MultiStreamController<void> controller
        in List<MultiStreamController<void>>.of(of.keys)) {
      controller.add(null);
    }
  }

  /// A message for [key], or (null) a catch-up event or a poll: look at the markers.
  void _onTrigger(String? key) {
    for (final String watched
        in key == null
            ? List<String>.of(_followers.keys)
            : <String>[if (_followers.containsKey(key)) key]) {
      _noticeMarker(watched);
    }
  }

  /// Writes the marked state of [key] to IndexedDB, in the background: never fails the call that
  /// started it. One at a time for a key. Tried again until it succeeds.
  void _settleSoon(String key) {
    if (_closed || _settling.contains(key)) {
      return;
    }
    _settleTimers.remove(key)?.cancel();
    _settling.add(key);
    unawaited(
      _settle(key)
          .then<bool>((bool settled) => settled, onError: (Object _) => false)
          .then<void>((bool settled) {
            _settling.remove(key);
            if (settled) {
              _settleDelays.remove(key);
              return;
            }
            if (_closed) {
              return;
            }
            final Duration delay = _settleDelays[key] ?? _firstRetry;
            _settleDelays[key] = delay * 2 > _lastRetry
                ? _lastRetry
                : delay * 2;
            _settleTimers[key] = Timer(delay, () {
              _settleTimers.remove(key);
              _settleSoon(key);
            });
          }),
    );
  }

  /// One `readwrite` transaction, and everything is decided inside it: after its get, while the
  /// transaction is active, the marker and the copy are read from `localStorage` (which is
  /// synchronous). Not marked: nothing is asked. Marked: the copy is put, or the key deleted when
  /// there is none. When the transaction has completed, the marker is removed if it and the copy
  /// are still the ones that were read; else a newer marking owns it.
  ///
  /// The state is never read before the transaction exists: a sign-out of another tab has either
  /// set its marker before the look (it is read here), or makes its delete after this
  /// transaction (the delete lands last).
  ///
  /// Not marked, and a sign-out of this object still owes its delete (the marker was lost): the
  /// key is deleted when it holds a session that sign-out ended, and left alone when it holds
  /// anything else, which is a newer sign-in.
  ///
  /// Whether the key needs no further settle.
  Future<bool> _settle(String key) async {
    bool unreadable = false;
    bool superseded = false;
    Set<String>? signedOut;
    await _indexedDb._settleStep(
      key,
      (String? existing) {
        unreadable = false;
        signedOut = _signedOut[key];
        final String? marker = _markerValue(key);
        if (marker == null) {
          return existing != null && (signedOut?.contains(existing) ?? false)
              ? _Change(null)
              : null;
        }
        final String? copy;
        try {
          copy = _local.read(key);
        } on Object {
          // The marker stays; the read of the key reports that localStorage cannot be read.
          unreadable = true;
          return null;
        }
        return _Settled(copy, marker);
      },
      (_Change? change) {
        if (change is! _Settled) {
          return;
        }
        if (_markerValue(key) == change.marker &&
            _readOld(key) == change.value) {
          _deleteOld(_markerOf(key), issueKey: key);
        } else {
          superseded = true;
        }
      },
    );
    if (superseded) {
      // Another tab marked the key during the transaction: its state is written next.
      _noticeMarker(key);
    }
    if (unreadable || superseded) {
      return false;
    }
    if (!identical(_signedOut[key], signedOut)) {
      // A sign-out failed after the look: once more.
      return false;
    }
    _signedOut.remove(key);
    return true;
  }

  /// Whether [value] is a session that a sign-out of this object ended and has yet to delete
  /// from IndexedDB.
  bool _endedBySignOut(String key, String? value) =>
      value != null && (_signedOut[key]?.contains(value) ?? false);

  /// This object writes [value]: it is not deleted for a sign-out made before.
  void _keep(String key, String value) {
    final Set<String>? signedOut = _signedOut[key];
    if (signedOut != null && signedOut.contains(value)) {
      _signedOut[key] = <String>{
        for (final String ended in signedOut)
          if (ended != value) ended,
      };
    }
  }

  // ---- With IndexedDB ----

  Future<String?> _readIndexedDb(String key, {int moves = 0}) async {
    if (!_localWorks) {
      return _indexedDb.read(key);
    }
    if (_marked(key)) {
      return _readMarked(key);
    }
    final String? stored = await _indexedDb.read(key);
    if (_marked(key)) {
      // Marked during the read: a reader without a listener would not hear of it otherwise.
      return _readMarked(key);
    }
    if (_endedBySignOut(key, stored)) {
      // The marker of that sign-out is gone, and its delete is still owed.
      _settleSoon(key);
      return null;
    }
    if (stored != null) {
      final String? copy = _readOld(key);
      if (copy != null && copy != stored) {
        _deleteOld(key);
      }
      return stored;
    }
    final String? old;
    try {
      old = _local.read(key);
    } on Object catch (e) {
      _onMigrationIssue(key, e);
      return null;
    }
    if (old == null) {
      return null;
    }
    return _move(key, old, moves);
  }

  /// The state of a marked key is answered from `localStorage` at once; IndexedDB gets it in the
  /// background.
  String? _readMarked(String key) {
    final String? newest = _markedState(key);
    _settleSoon(key);
    return newest;
  }

  /// A sign-out. First `localStorage`: the copy goes, then the marker is set and announced; then
  /// the delete in IndexedDB. From the marker on, every reader in every tab reads "signed out",
  /// whether IndexedDB answers or not, also when the page ends now.
  Future<void> _signOutIndexedDb(String key) async {
    // What this sign-out ends, as far as this object knows.
    final Set<String> ended = <String>{
      if (_indexedDb._known[key] case final String known) known,
      if (_readOld(key) case final String copy) copy,
    };
    bool copyGone = true;
    try {
      _local.write(key, null);
    } on Object catch (e) {
      _onMigrationIssue(key, e);
      copyGone = false;
    }
    // A marker next to a copy that could not be removed would read as that session.
    final String? marker = copyGone ? _mark(key) : null;
    if (marker != null) {
      _indexedDb._announce(key);
    }
    Object? failure;
    StackTrace? failedAt;
    try {
      await _indexedDb.write(key, null);
    } on Object catch (e, stackTrace) {
      failure = e;
      failedAt = stackTrace;
    }
    if (!copyGone) {
      // A copy without a marker can come back (it is moved to IndexedDB at a read).
      if (failure != null) {
        Error.throwWithStackTrace(failure, failedAt!);
      }
      throw IndexedDbAuthStorageException(
        operation: IndexedDbOperation.delete,
        databaseName: _indexedDb.databaseName,
        key: key,
        message: 'the copy of the session in localStorage could not be removed',
      );
    }
    if (marker == null) {
      // Nothing durable records the sign-out: the caller owes the delete.
      if (failure != null) {
        Error.throwWithStackTrace(failure, failedAt!);
      }
      return;
    }
    if (failure != null) {
      // The marker is the record; IndexedDB is asked again later. Should the marker be lost,
      // the delete is still made while IndexedDB holds what was ended here.
      _signedOut[key] = <String>{...?_signedOut[key], ...ended};
      _settleSoon(key);
      return;
    }
    if (_markerValue(key) == marker && _readOld(key) == null) {
      _deleteOld(_markerOf(key), issueKey: key);
    } else {
      // Another tab decided after this sign-out.
      _noticeMarker(key);
      _settleSoon(key);
    }
  }

  /// A write of a session.
  Future<void> _writeIndexedDb(String key, String value) async {
    _keep(key, value);
    bool put = false;
    Object? failure;
    StackTrace? failedAt;
    try {
      put = await _indexedDb._writeUnless(key, value, () => _marked(key));
    } on Object catch (e, stackTrace) {
      failure = e;
      failedAt = stackTrace;
    }
    if (failure == null && !put) {
      // Marked before: localStorage is the state.
      if (!_record(key, value)) {
        throw IndexedDbAuthStorageException(
          operation: IndexedDbOperation.write,
          databaseName: _indexedDb.databaseName,
          key: key,
          message:
              'the key is marked (its state is in localStorage), and localStorage did not take '
              'the session',
        );
      }
      _settleSoon(key);
      return;
    }
    if (_marked(key)) {
      // Marked while IndexedDB was asked: the marker wins. A tab without IndexedDB wrote, or a
      // tab signed out, later than this write started. Whatever was put is replaced by the
      // settle, and the listeners hear of the other tab's state.
      _noticeMarker(key);
      _settleSoon(key);
      return;
    }
    if (failure == null) {
      if (_readOld(key) != null) {
        _writeOld(key, value);
      }
      return;
    }
    // IndexedDB did not take the sign-in: it is recorded under the marker, which every tab reads,
    // and moved to IndexedDB later. If the put that timed out lands after all, it is this value.
    if (!_record(key, value)) {
      Error.throwWithStackTrace(failure, failedAt!);
    }
    _settleSoon(key);
  }

  Future<({bool written, String? existing})> _writeIfIndexedDb(
    String key,
    String value,
    bool Function(String? existing) replaces,
  ) async {
    _keep(key, value);
    // A session that a sign-out still has to delete counts as none.
    final Set<String> ended = _signedOut[key] ?? const <String>{};
    // A failure is thrown: an update is never moved to the marker.
    final ({bool written, String? existing})? result = await _indexedDb
        ._writeIfUnless(
          key,
          value,
          (String? existing) =>
              replaces(ended.contains(existing) ? null : existing),
          () => _marked(key),
        );
    if (result == null || _marked(key)) {
      // Marked before, or while IndexedDB was asked: the marked state decides. When that is "not
      // written", the settle replaces what was just put.
      final String? copy = _markedState(key);
      if (!replaces(copy)) {
        _settleSoon(key);
        return (written: false, existing: copy);
      }
      if (!_record(key, value)) {
        throw IndexedDbAuthStorageException(
          operation: IndexedDbOperation.write,
          databaseName: _indexedDb.databaseName,
          key: key,
          message:
              'the key is marked (its state is in localStorage), and localStorage did not take '
              'the session',
        );
      }
      _settleSoon(key);
      return (written: true, existing: copy);
    }
    if (result.written && _readOld(key) != null) {
      _writeOld(key, value);
    }
    if (ended.contains(result.existing)) {
      if (!result.written) {
        _settleSoon(key);
      }
      return (written: result.written, existing: null);
    }
    return result;
  }

  /// Moves the unmarked copy [old] of `localStorage` to IndexedDB, and answers the read of [key].
  ///
  /// The put is one `readwrite` transaction that decides after its get, as [_settle] does: [old]
  /// is put only when IndexedDB still holds nothing, the key is still not marked and the copy is
  /// still [old], all looked at inside the transaction. So a tab that moved the same copy and
  /// then signed out (or signed somebody in) between this tab's look and its put is not written
  /// over: its sign-out has removed the copy or set the marker before the look here, or deletes
  /// after this transaction. When nothing was put, the key is read again.
  ///
  /// Then the value is read back and compared, and only then deleted from `localStorage`.
  Future<String?> _move(String key, String old, int moves) async {
    Object? unreadable;
    final ({String? existing, _Change? change}) step = await _indexedDb
        ._settleStep(key, (String? existing) {
          unreadable = null;
          if (existing != null) {
            return null;
          }
          try {
            return _local.read(_markerOf(key)) == null &&
                    _local.read(key) == old
                ? _Change(old)
                : null;
          } on Object catch (e) {
            // What cannot be looked at is not moved.
            unreadable = e;
            return null;
          }
        }, (_) {});
    if (step.change == null) {
      final Object? error = unreadable;
      if (error != null) {
        _onMigrationIssue(key, error);
        return null;
      }
      return _readAgain(key, moves);
    }
    final String? back = await _indexedDb.read(key);
    if (_marked(key)) {
      // Marked since the put: that state is the newer one, and the settle writes it.
      return _readMarked(key);
    }
    if (_readOld(key) != old) {
      // Another tab has written or signed out since the put; nothing here is this move's any more.
      return _readAgain(key, moves);
    }
    if (back != old) {
      try {
        await _indexedDb.write(key, null);
      } on IndexedDbAuthStorageException catch (e) {
        _onMigrationIssue(key, e);
      }
      throw IndexedDbAuthStorageException(
        operation: IndexedDbOperation.migrate,
        databaseName: _indexedDb.databaseName,
        key: key,
        message:
            'the session read back from IndexedDB differs from the one written; '
            'localStorage still holds it',
      );
    }
    _deleteOld(key);
    return old;
  }

  /// The read of [key] once more, after a move that another tab overtook; not without end.
  Future<String?> _readAgain(String key, int moves) {
    if (moves >= 2) {
      throw IndexedDbAuthStorageException(
        operation: IndexedDbOperation.migrate,
        databaseName: _indexedDb.databaseName,
        key: key,
        message:
            'the key kept changing while its session was moved from localStorage',
      );
    }
    return _readIndexedDb(key, moves: moves + 1);
  }

  // ---- Without IndexedDB ----

  /// A write without IndexedDB: mark the key, announce it, and try to delete the older copy in
  /// IndexedDB.
  void _invalidateIndexedDb(String key) {
    if (_localWorks) {
      _mark(key);
      _indexedDb._announce(key);
    }
    // Best effort: IndexedDB may be what is missing. When the delete fails, the marker decides.
    unawaited(
      _indexedDb.write(key, null).then<void>((_) {}, onError: (Object _) {}),
    );
  }

  // ---- localStorage ----

  /// The entry of [key] in `localStorage`; null when there is none or it cannot be read.
  String? _readOld(String key) {
    try {
      return _local.read(key);
    } on Object {
      // Unreadable counts as absent; the read of the session itself reports a failure.
      return null;
    }
  }

  /// Deletes [key] from `localStorage`; a failure goes to `onMigrationIssue` under [issueKey]
  /// (the session's key), else [key].
  void _deleteOld(String key, {String? issueKey}) {
    try {
      _local.write(key, null);
    } on Object catch (e) {
      _onMigrationIssue(issueKey ?? key, e);
    }
  }

  /// Writes [value] under [key] in `localStorage`; a failure goes to `onMigrationIssue`.
  void _writeOld(String key, String value) {
    try {
      _local.write(key, value);
    } on Object catch (e) {
      _onMigrationIssue(key, e);
    }
  }

  static void _ignoreIssue(String key, Object error) {}

  /// Whether `localStorage` exists and takes a write (a worker has none; a browser with site data
  /// blocked throws).
  static bool _localStorageWorks() {
    try {
      const String probe = '.firebase_auth_providers_dart.probe';
      final web.Storage storage = web.window.localStorage;
      storage.setItem(probe, '1');
      storage.removeItem(probe);
      return true;
    } on Object {
      return false;
    }
  }
}

/// What a settle writes: the copy that was read with [marker], inside the transaction.
class _Settled extends _Change {
  _Settled(super.value, this.marker);

  final String marker;
}

/// The number of reads of the watched keys [storage] started so far for
/// [IndexedDbAuthStorage.changes] (after a message, a catch-up event, a poll or a failed read).
/// Internal, for tests: hidden from the package exports.
int indexedDbSyncReadCount(IndexedDbAuthStorage storage) => storage._syncReads;
