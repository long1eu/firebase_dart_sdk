import 'dart:async';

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
/// the session file of earlier versions to move from. Nothing is read or
/// written here.
@visibleForTesting
AuthStorage defaultStorageFor({
  required bool web,
  AuthStorage Function() webStorage = BestWebAuthStorage.new,
}) => web ? webStorage() : secureDefaultStorage(path.defaultSessionFile());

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
/// It is passed as `legacyFile` only: nothing writes a session to it. The
/// marker of the secure store is at `<sessionFile>.secure`. A second
/// `SecureAuthStorage` in the same namespace, without `migrateFrom`, serves
/// the probe and the sessions the marker places in the store, so that it
/// never touches the file.
SecureDefaultStorage secureDefaultStorage(String? sessionFile) {
  if (sessionFile == null) {
    return SecureDefaultStorage(
      secure: SecureAuthStorage(),
      direct: SecureAuthStorage(),
    );
  }
  final FileAuthStorage file = FileAuthStorage(sessionFile);
  final SecureStoreMarker marker = SecureStoreMarker(
    FileAuthStorage('$sessionFile.secure'),
  );
  return SecureDefaultStorage(
    secure: SecureAuthStorage(
      migrateFrom: MarkingFileStorage(file, marker),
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
/// When a write to the storage of the app fails (the secure store refused it,
/// or the file of a `FileAuthStorage` the app passed cannot be written), the
/// session is kept in memory for the rest of the run, so that the sign-in
/// still succeeds, and the failure is printed once. A failed read is not
/// caught: the restore fails, the app starts signed out and the error reaches
/// `authStateReady()`. A secure store that is unavailable from the start
/// never gets here: the default storage ([SecureDefaultStorage]) keeps the
/// session in memory itself.
///
/// The client itself rethrows a failed write (and stores the session again at
/// the next change); the official plugins never fail a sign-in because the
/// keychain or the preferences could not be written, so this package keeps
/// that behaviour here, in front of the client.
///
/// When the storage of the app reports the changes other tabs make (an
/// [ObservableAuthStorage]: the web storages), the object is one too and
/// passes them on, so that the client follows a sign-out or a sign-in made in
/// another tab; once memory is in use they are ignored. Otherwise it is a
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

  /// Whether a write to [_persistent] failed: memory is used from then on.
  bool _persistentFailed = false;

  @override
  FutureOr<String?> read(String key) =>
      _persistentFailed ? _memory.read(key) : _persistent.read(key);

  @override
  FutureOr<void> write(String key, String? value) {
    if (_persistentFailed) {
      _memory.write(key, value);
      return null;
    }
    return _writePersistent(key, value);
  }

  Future<void> _writePersistent(String key, String? value) async {
    try {
      await _persistent.write(key, value);
    } on Exception catch (e) {
      _persistentFailed = true;
      _memory.write(key, value);
      // Not '$e': the text of a plugin or of the app's own storage is not
      // this package's to print.
      debugPrint(
        'firebase_auth_dart_platform: the session could not be stored '
                '(${storageErrorReason(e)}); it is kept in memory until the program '
                'ends. ${storageErrorRemedy(e)}'
            .trimRight(),
      );
    }
  }
}

/// A [FallbackStorage] in front of an [ObservableAuthStorage]: passes on its
/// changes until memory is in use.
class _ObservableFallbackStorage extends FallbackStorage
    implements ObservableAuthStorage {
  _ObservableFallbackStorage(ObservableAuthStorage super.persistent)
    : super._();

  @override
  Stream<void> changes(String key) => (_persistent as ObservableAuthStorage)
      .changes(key)
      .where((_) => !_persistentFailed);
}
