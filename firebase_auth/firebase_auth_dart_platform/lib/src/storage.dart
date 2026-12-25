import 'dart:async';
import 'dart:convert';

import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart'
    show Persistence;
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    show
        AuthPersistence,
        AuthStorage,
        BestWebAuthStorage,
        FileAuthStorage,
        InMemoryAuthStorage,
        ObservableAuthStorage,
        WebAuthStorage;
import 'package:firebase_auth_secure_storage_flutter/firebase_auth_secure_storage_flutter.dart'
    show MigrationStep, SecureAuthStorage, SecureAuthStorageMigrationIssue;
import 'package:flutter/foundation.dart';

import 'secure_default_storage.dart';
import 'storage_path_stub.dart'
    if (dart.library.io) 'storage_path_io.dart'
    as path;

export 'storage_path_stub.dart'
    if (dart.library.io) 'storage_path_io.dart'
    show defaultSessionFile, isFileSystemException, runningUnderFlutterTest;

AuthStorage? _defaultStorage;

/// The storage of the sessions when the app passes none: the secure store of
/// the platform, or memory when that store is unavailable
/// ([secureDefaultStorage]), except on the web, where it is the
/// best storage of the browser ([BestWebAuthStorage]: IndexedDB, else
/// `localStorage`, else memory).
///
/// One object for the whole program, shared by the instances of every app: it
/// holds one session per app, and one object writes them one at a time, so
/// that two apps do not overwrite each other's session.
AuthStorage defaultStorage() =>
    _defaultStorage ??= defaultStorageFor(web: kIsWeb);

/// What [defaultStorage] creates: [webStorage] (by default a
/// [BestWebAuthStorage]) when [web] is true, else [secureDefaultStorage] with
/// the session file of earlier versions to move from and the marker of the
/// platform (`defaultMarkerFile`). Nothing is read or written here.
///
/// [mobile] is for tests: true builds what Android and iOS get (no session
/// file, the marker in the application support directory) on any platform;
/// null asks the platform.
@visibleForTesting
AuthStorage defaultStorageFor({
  required bool web,
  AuthStorage Function() webStorage = BestWebAuthStorage.new,
  bool? mobile,
}) => web
    ? webStorage()
    : secureDefaultStorage(
        mobile ?? false ? null : path.defaultSessionFile(),
        markerFile: path.defaultMarkerFile(mobile: mobile),
      );

/// The persistence of the client that `setPersistence(persistence)` picks;
/// the client moves the session to its storage.
///
/// * [Persistence.NONE]: [AuthPersistence.none], memory of the client.
/// * [Persistence.LOCAL] and [Persistence.INDEXED_DB]:
///   [AuthPersistence.local], the storage of the app (`storageFor` of
///   `FirebaseAuthDart.use`, else [defaultStorage]; on the web by default
///   IndexedDB, else `localStorage`, else memory).
/// * [Persistence.SESSION]: [AuthPersistence.session], the `sessionStorage`
///   of the tab (see [sessionStorageFor]), or memory when the client has none:
///   outside a browser, the nearest thing, and on the web with `storageFor`,
///   so that an app that chose its own storage never gets the session written
///   elsewhere.
AuthPersistence persistenceOf(Persistence persistence) => switch (persistence) {
  Persistence.NONE => AuthPersistence.none,
  Persistence.LOCAL || Persistence.INDEXED_DB => AuthPersistence.local,
  Persistence.SESSION => AuthPersistence.session,
};

/// Where [Persistence.SESSION] keeps the session of an app: on the web ([web])
/// when the app passed no `storageFor` ([customStorage] false), the
/// `sessionStorage` of the tab ([sessionStorage], by default
/// `WebAuthStorage.session`) with memory behind it. Null otherwise, and
/// [sessionStorage] is not called.
FallbackStorage? sessionStorageFor({
  required bool web,
  required bool customStorage,
  AuthStorage Function() sessionStorage = WebAuthStorage.session,
}) => web && !customStorage ? FallbackStorage(sessionStorage()) : null;

/// The persistence the client of an app starts on, and restores from:
/// [AuthPersistence.session] when [session] holds a session under [key] (the
/// app set [Persistence.SESSION] before the tab was reloaded), else
/// [AuthPersistence.local].
///
/// [session] is read synchronously, before the client exists; a read that is
/// asynchronous or throws (a browser that refuses `sessionStorage`) counts as
/// nothing stored there. A later `setPersistence(SESSION)` then finds the
/// client on [session] already and moves nothing, so the copy survives.
AuthPersistence initialPersistence({
  required AuthStorage? session,
  required String key,
}) {
  if (session == null) {
    return AuthPersistence.local;
  }
  final FutureOr<String?> stored;
  try {
    stored = session.read(key);
  } on Object {
    // sessionStorage refused: there is nothing to restore from it.
    return AuthPersistence.local;
  }
  if (stored is Future<String?>) {
    stored.ignore();
    return AuthPersistence.local;
  }
  return stored == null ? AuthPersistence.local : AuthPersistence.session;
}

/// A [SecureDefaultStorage]: the secure store, or memory for a run where the
/// secure store is unavailable. Never a file.
///
/// [sessionFile] (see `defaultSessionFile`) is the file where earlier
/// versions kept the sessions in plaintext: with the store available, a
/// session found there moves into the store and is deleted from the file.
/// It is passed as `legacyFile` only: nothing writes a session to it. A
/// second `SecureAuthStorage` in the same namespace, without `migrateFrom`,
/// serves the probe and the sessions the marker places in the store, so that
/// it never touches the file.
///
/// [markerFile] gives the path of the marker of the secure store, asked at
/// each use; by default `<sessionFile>.secure`.
///
/// * With [sessionFile] (Linux, macOS, Windows): the store moves the sessions
///   out of the file, and the marker is next to it.
/// * Without [sessionFile] and with [markerFile] (Android and iOS, where
///   `defaultMarkerFile` finds the application support directory): the store
///   and the marker, no session file and no move.
/// * With neither (no home directory to put a file in): the store alone,
///   without a marker.
SecureDefaultStorage secureDefaultStorage(
  String? sessionFile, {
  FutureOr<String> Function()? markerFile,
}) {
  final FutureOr<String> Function()? locate =
      markerFile ?? (sessionFile == null ? null : () => '$sessionFile.secure');
  final SecureStoreMarker? marker = locate == null
      ? null
      : SecureStoreMarker(locate);
  if (sessionFile == null) {
    return SecureDefaultStorage(
      secure: SecureAuthStorage(),
      direct: SecureAuthStorage(),
      marker: marker,
    );
  }
  final FileAuthStorage file = FileAuthStorage(sessionFile);
  return SecureDefaultStorage(
    secure: SecureAuthStorage(
      migrateFrom: MarkingFileStorage(file, marker!),
      onMigrationIssue: _printMigrationIssue,
    ),
    direct: SecureAuthStorage(),
    legacyFile: file,
    marker: marker,
  );
}

/// Prints a step of the move out of the old session file that failed,
/// without the session key (it contains the API key).
void _printMigrationIssue(SecureAuthStorageMigrationIssue issue) {
  final String what = switch (issue.step) {
    MigrationStep.readOld =>
      'read from the old session file; it was not moved to the secure store',
    MigrationStep.deleteOld =>
      'deleted from the old session file; a copy of it remains there: delete '
          'the file',
  };
  debugPrint(
    'firebase_auth_dart_platform: a session could not be $what '
    '(${storageErrorReason(issue.error)}).',
  );
}

/// The storage of the sessions of one auth instance: the storage of the app,
/// with memory behind it.
///
/// **A failed write of a session.** When a write to the storage of the app
/// fails (the secure store refused it, or the file of a `FileAuthStorage` the
/// app passed cannot be written), the session is kept in memory for the rest
/// of the run, so that the sign-in still succeeds, and the failure is printed
/// once. What the storage holds is then older than the session in memory, so
/// it is deleted from the storage, unless the storage is known to hold a
/// session of the same user (the last value this object read from it or wrote
/// to it; a value it cannot tell counts as another user's): the next start
/// must not restore another account. A delete that fails too is said in the
/// printed line and tried again at each later write of a session, once per
/// write.
///
/// **A secure store that was not used in the run.** One exception: the
/// storage of the app is the default storage ([SecureDefaultStorage]), no
/// probe of the secure store has succeeded in this run (an iPhone started
/// while locked), and this object never read or wrote the key. Nothing could
/// be restored then, and the session the store holds is one the user never
/// left: it is spared, at that write and at every later one, also when the
/// store answers again later in the run (another app's probe must not change
/// the answer). The first delete of the key (a sign-out) ends the exception.
///
/// **A delete (a sign-out).** It is never kept in memory only: memory is
/// cleared, the delete always goes to the storage of the app, also after a
/// failed write, and what the storage throws is thrown. The client then
/// reports the sign-out as failed, with the user signed out in memory, and
/// tries the delete again (`FirebaseAuth.signOut`). A failed delete does
/// not switch to memory: a sign-out is not "unavailable, use another storage".
///
/// A failed read is not caught: the restore fails, the app starts signed out
/// and the error reaches `authStateReady()`. A secure store that is
/// unavailable from the start never gets here: the default storage
/// ([SecureDefaultStorage]) keeps the session in memory itself.
///
/// The client itself rethrows a failed write (and stores the session again at
/// the next change); the official plugins never fail a sign-in because the
/// keychain or the preferences could not be written, so this package keeps
/// that behaviour here, in front of the client.
///
/// When the storage of the app reports the changes other tabs make (an
/// [ObservableAuthStorage]: the web storages), the object is one too and
/// passes them on, so that the client follows a sign-out or a sign-in made in
/// another tab; once memory is in use they are ignored. It also passes on the
/// conditional write of an update (`writeIf`), whose failure is thrown and
/// does not switch to memory. Otherwise it is a
/// plain [AuthStorage], so that the client never reads the store (the
/// Keychain, the Keystore) before it stores an update of the session.
class FallbackStorage implements AuthStorage {
  /// The storage of the app [persistent] with memory behind it; an
  /// [ObservableAuthStorage] when [persistent] is one.
  factory FallbackStorage(AuthStorage persistent) =>
      persistent is ObservableAuthStorage
      ? _ObservableFallbackStorage(persistent)
      : FallbackStorage._(persistent);

  FallbackStorage._(this._persistent);

  final AuthStorage _persistent;
  final InMemoryAuthStorage _memory = InMemoryAuthStorage();

  /// Whether a write of a session to [_persistent] failed: the sessions are
  /// kept in memory from then on. A failed delete does not set it.
  bool _persistentFailed = false;

  /// What [_persistent] holds under each key, as far as this object saw it:
  /// the uid of the session it last read there or wrote there, or a null uid
  /// when that was no session. No entry: not known (never read, a value that
  /// is not a session of the client, or a delete that failed).
  final Map<String, ({String? uid})> _held = <String, ({String? uid})>{};

  /// The calls of `write` made to [_persistent]: a read that one of them
  /// overtook says nothing about what the storage holds now.
  int _writes = 0;

  /// The keys whose stored session is spared: the write that switched this
  /// object to memory found that the secure store had not been used in the
  /// run, that this object knew nothing of the key and that no delete of the
  /// key was asked for in the run ([_deleted]). Set once, at that write, and
  /// never asked of the storage again; cleared by [_delete].
  final Set<String> _spared = <String>{};

  /// The keys [_delete] was called for in this run, whether the delete
  /// succeeded or not. Such a key is never spared: once a sign-out was asked
  /// for, "nothing known of the key" means a delete that failed, also when
  /// the delete came before the write that switched this object to memory.
  final Set<String> _deleted = <String>{};

  /// Whether the line about an earlier session left in [_persistent] has been
  /// printed.
  bool _leftAnnounced = false;

  static const String _leftText =
      'The earlier session could not be deleted from the storage either: the '
      'next start may restore it.';

  @override
  FutureOr<String?> read(String key) {
    if (_persistentFailed) {
      return _memory.read(key);
    }
    final int writes = _writes;
    final FutureOr<String?> stored = _persistent.read(key);
    if (stored is Future<String?>) {
      return stored.then((String? value) {
        if (writes == _writes) {
          _learn(key, value);
        }
        return value;
      });
    }
    _learn(key, stored);
    return stored;
  }

  @override
  FutureOr<void> write(String key, String? value) {
    if (value == null) {
      return _delete(key);
    }
    if (!_persistentFailed) {
      return _writePersistent(key, value);
    }
    _memory.write(key, value);
    if (!_mayHoldOther(key, value)) {
      return null;
    }
    return _deleteOlderInMemoryMode(key);
  }

  /// A sign-out: memory is cleared and the delete goes to [_persistent],
  /// whatever happened before. Its error is thrown.
  Future<void> _delete(String key) async {
    // Whatever follows: from now on "not known" means a delete that failed.
    _deleted.add(key);
    _spared.remove(key);
    _memory.write(key, null);
    _writes++;
    try {
      await _persistent.write(key, null);
    } on Object {
      _held.remove(key);
      rethrow;
    }
    _held[key] = (uid: null);
  }

  Future<void> _writePersistent(String key, String value) async {
    _writes++;
    try {
      await _persistent.write(key, value);
    } on Object catch (e) {
      // Not `on Exception`: what a browser throws (a full or refused
      // storage) is a JS object, neither an Exception nor an Error.
      if (e is Error) {
        rethrow;
      }
      _persistentFailed = true;
      _memory.write(key, value);
      final AuthStorage persistent = _persistent;
      if (persistent is SecureDefaultStorage &&
          persistent.storeNotUsedInThisRun &&
          !_held.containsKey(key) &&
          !_deleted.contains(key)) {
        _spared.add(key);
      }
      // Awaited here, so that it stays in the turn the client gave this
      // write among the calls of the key.
      final bool left = _mayHoldOther(key, value) && !await _deleteOlder(key);
      _leftAnnounced = _leftAnnounced || left;
      // Not '$e': the text of a plugin or of the app's own storage is not
      // this package's to print.
      debugPrint(
        'firebase_auth_dart_platform: the session could not be stored '
                '(${storageErrorReason(e)}); it is kept in memory until the program '
                'ends.${left ? ' $_leftText' : ''} ${storageErrorRemedy(e)}'
            .trimRight(),
      );
      return;
    }
    _learn(key, value);
  }

  /// After a write of a session that was kept in memory while [_persistent]
  /// may hold an older one of another user: tries the delete once more.
  Future<void> _deleteOlderInMemoryMode(String key) async {
    if (await _deleteOlder(key) || _leftAnnounced) {
      return;
    }
    _leftAnnounced = true;
    debugPrint('firebase_auth_dart_platform: $_leftText');
  }

  /// Deletes from [_persistent] the session a write that stayed in memory made
  /// older. Returns whether the storage deleted it; throws only an
  /// [Error]: the sign-in must not fail.
  Future<bool> _deleteOlder(String key) async {
    _writes++;
    try {
      await _persistent.write(key, null);
    } on Object catch (e) {
      // As in [_writePersistent]: a browser's error is no Exception.
      if (e is Error) {
        rethrow;
      }
      _held.remove(key);
      return false;
    }
    _held[key] = (uid: null);
    return true;
  }

  void _learn(String key, String? value) {
    if (value == null) {
      _held[key] = (uid: null);
      return;
    }
    final String? uid = _uidOf(value);
    if (uid == null) {
      _held.remove(key);
    } else {
      _held[key] = (uid: uid);
    }
  }

  /// Whether [_persistent] may hold under [key] a session of another user
  /// than the one of [value]: not when it is known to hold none, or one of the
  /// same user. If in doubt, yes. Not either while the key is spared
  /// ([_spared]): what the store holds then is not this object's to delete.
  bool _mayHoldOther(String key, String value) {
    if (_spared.contains(key)) {
      return false;
    }
    final ({String? uid})? held = _held[key];
    if (held == null) {
      return true;
    }
    return held.uid != null && held.uid != _uidOf(value);
  }

  /// The uid of the stored session [value] (the client's format: a JSON
  /// object with a `uid`); null for anything else.
  static String? _uidOf(String value) {
    final Object? json;
    try {
      json = jsonDecode(value);
    } on FormatException {
      return null;
    }
    final Object? uid = json is Map<String, Object?> ? json['uid'] : null;
    return uid is String && uid.isNotEmpty ? uid : null;
  }
}

/// A [FallbackStorage] in front of an [ObservableAuthStorage]: passes on its
/// changes until memory is in use. A failed delete does not stop them; the
/// client does not take back a session whose delete it owes.
///
/// The client depends on the changes being dropped once memory is in use:
/// it lets an empty read settle a delete it owes only after a change that was
/// reported since the delete failed, and a read here is answered from memory
/// then, which is empty after a refused delete while the storage still holds
/// the session.
class _ObservableFallbackStorage extends FallbackStorage
    implements ObservableAuthStorage {
  _ObservableFallbackStorage(ObservableAuthStorage super.persistent)
    : super._();

  @override
  Stream<void> changes(String key) => (_persistent as ObservableAuthStorage)
      .changes(key)
      .where((_) => !_persistentFailed);

  /// An update of the session: passed on to the storage of the app, which
  /// looks and writes in one step. Once memory is in use, the look and the
  /// write are made there.
  ///
  /// A failure is thrown and does not switch to memory, unlike the failed
  /// write of a sign-in: memory stops following the other tabs and loses
  /// every later sign-in at the reload, which is too much for one update that
  /// came while the storage was busy. The client writes the update again at
  /// the next refresh.
  @override
  Future<({bool written, String? existing})> writeIf(
    String key,
    String value,
    bool Function(String? existing) replaces,
  ) async {
    if (_persistentFailed) {
      final String? existing = _memory.read(key);
      if (!replaces(existing)) {
        return (written: false, existing: existing);
      }
      _memory.write(key, value);
      return (written: true, existing: existing);
    }
    _writes++;
    final ({bool written, String? existing}) result;
    try {
      result = await (_persistent as ObservableAuthStorage).writeIf(
        key,
        value,
        replaces,
      );
    } on Object {
      // Not known: the value may have been written.
      _held.remove(key);
      rethrow;
    }
    _learn(key, result.written ? value : result.existing);
    return result;
  }
}
