import 'dart:async';
import 'dart:convert';

import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    show AuthStorage, InMemoryAuthStorage;
import 'package:firebase_auth_secure_storage_flutter/firebase_auth_secure_storage_flutter.dart'
    show SecureAuthStorageException;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show ServicesBinding;

import 'storage_path_stub.dart'
    if (dart.library.io) 'storage_path_io.dart'
    as path;

/// Whether the line that says the session is kept in memory, because the
/// secure store cannot be used, has been printed in this process.
bool _memoryAnnounced = false;

/// Lets the next unavailable store print its line again, for tests that check
/// it.
@visibleForTesting
void resetMemoryAnnouncement() => _memoryAnnounced = false;

/// Why a storage call failed, for a printed line: only text this package, the
/// Dart SDK or the plugin's error code gives. Never `'$error'` of a
/// [SecureAuthStorageException] or of an unknown storage: that includes free
/// text this package does not control.
String storageErrorReason(Object error) {
  if (error is SecureAuthStorageException) {
    return '${error.platform}, ${error.operation}, '
        '${error.code ?? error.cause.runtimeType}';
  }
  final String text = path.isFileSystemException(error)
      ? '$error'
      : '${error.runtimeType}';
  return text.replaceAll('\n', ' ');
}

/// What to do about [error], for a printed line; empty when unknown.
String storageErrorRemedy(Object error) => error is SecureAuthStorageException
    ? error.remedy.replaceAll('\n', ' ')
    : '';

/// Where the store stands for one [SecureDefaultStorage].
enum _Choice {
  /// The probe has not answered yet.
  undecided,

  /// The probe succeeded: every operation goes to the secure store.
  secure,

  /// The secure store is unavailable: the sessions are kept in memory.
  unavailable,
}

/// What the marker says about the session of one key.
enum SessionMark {
  /// The session lives in the secure store: it is never read from the session
  /// file again. Kept as `secure`.
  secure,

  /// The user signed out: the session is deleted from the secure store, and
  /// from the old session file, before anything reads it, at every read until
  /// the next session is written. Kept as `sign-out`.
  signOut,
}

/// What the marker file says, after the strict read.
typedef _Marks = ({Map<String, SessionMark> entries, bool all});

/// The marker of the secure store: a small plain file that says, for each
/// session key, whether its session lives in the secure store or was signed
/// out ([SessionMark]). It never holds a secret.
///
/// The file is a JSON object from the session key (as `FirebaseAuth`
/// passes it) to `secure` or `sign-out`. The entry `"*": "sign-out"` gives
/// every key without an entry of its own the mark `sign-out`; `*` is refused
/// as a session key. The path is asked from [locate] at each use and never
/// stored. On Linux, macOS and Windows the file is `<session file>.secure`;
/// on Android and iOS it is in the application support directory.
///
/// The marker reads and writes the file itself, and keeps nothing in memory:
///
/// * Every operation, [markOf] and [mark] alike, starts with a strict read of
///   the whole file.
/// * A write is one atomic replace of the whole file (a new owner-only file,
///   flushed, renamed over the old one), made only when the file does not say
///   the mark already.
/// * The operations on one file run one at a time in the isolate, whatever
///   the number of objects. Two isolates are not ordered: one isolate uses
///   the default storage.
///
/// **A damaged file** is one that exists and is empty, is not UTF-8, is not a
/// JSON object, is `{}`, has a value that is not `secure` or `sign-out`, or
/// has a `*` that is not `sign-out`: the marker writes none of these. It
/// counts as `sign-out` for every key, and is replaced in one step by
/// `{"*":"sign-out"}` before the operation goes on. A file that does not
/// exist is not damaged: no key has a mark.
///
/// **An unreadable marker** (the path cannot be found, the file cannot be
/// read, a damaged file cannot be replaced) throws a `FileSystemException`
/// from the operation; the next operation tries again.
class SecureStoreMarker {
  /// A marker in the file whose path [locate] gives. [locate] is called at
  /// each operation; what it throws, an `Error` too, becomes a
  /// `FileSystemException` with a fixed text.
  SecureStoreMarker(this.locate);

  /// A marker in the file at [file].
  SecureStoreMarker.at(String file) : this(() => file);

  /// The key that stands for every key without an entry of its own.
  static const String everyKey = '*';

  /// Gives the path of the file.
  final FutureOr<String> Function() locate;

  /// Called with the new text of the file at each replace, when the new file
  /// is complete in its staging directory and just before it is renamed over
  /// the old one, for tests that check what was written and how.
  @visibleForTesting
  void Function(String text)? onReplace;

  /// The last operation on each file, by its absolute path, for all the
  /// markers of the isolate.
  static final Map<String, Future<void>> _last = <String, Future<void>>{};

  Future<void> _own = Future<void>.value();

  /// The mark of the session of [key]; null when it has none (the session, if
  /// any, is in the store without a mark, or in the old session file).
  /// Throws when the marker is unreadable.
  Future<SessionMark?> markOf(String key) => _serial(key, (String file) async {
    final _Marks marks = await _load(file);
    return marks.entries[key] ?? (marks.all ? SessionMark.signOut : null);
  });

  /// Gives the session of [key] the mark [mark]. Writes nothing when the file
  /// says so already. A failure is thrown, and the mark is as the file says.
  Future<void> mark(String key, SessionMark mark) =>
      _serial(key, (String file) async {
        final _Marks marks = await _load(file);
        final SessionMark? current =
            marks.entries[key] ?? (marks.all ? SessionMark.signOut : null);
        if (current == mark) {
          return;
        }
        await _replace(file, (
          entries: <String, SessionMark>{...marks.entries, key: mark},
          all: marks.all,
        ));
      });

  /// Runs [operation] with the path of the file, after the earlier operations
  /// of this object and of every other marker of the same file.
  Future<T> _serial<T>(String key, Future<T> Function(String file) operation) {
    if (key == everyKey) {
      throw ArgumentError.value(key, 'key', 'is not a session key');
    }
    final Future<T> next = _own.then((_) async {
      final String file = await _path();
      final String id = path.markerFileId(file);
      final Future<T> turn = (_last[id] ?? Future<void>.value()).then(
        (_) => operation(file),
      );
      final Future<void> done = turn.then<void>((_) {}, onError: (Object _) {});
      _last[id] = done;
      unawaited(
        done.then((_) {
          if (identical(_last[id], done)) {
            _last.remove(id);
          }
        }),
      );
      return turn;
    });
    _own = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  Future<String> _path() async {
    try {
      return await locate();
    } on Object {
      // Not the text of what was thrown: it is a plugin's.
      throw path.markerFileException(
        'The path of the marker of the secure store could not be found',
      );
    }
  }

  /// The strict read of the whole file. A damaged file is replaced first.
  Future<_Marks> _load(String file) async {
    final Uint8List? bytes = await path.readMarkerFile(file);
    if (bytes == null) {
      return (entries: <String, SessionMark>{}, all: false);
    }
    final _Marks? marks = _parse(bytes);
    if (marks != null) {
      return marks;
    }
    const _Marks repaired = (entries: <String, SessionMark>{}, all: true);
    await _replace(file, repaired);
    return repaired;
  }

  /// What [bytes] say; null when they are damaged.
  static _Marks? _parse(Uint8List bytes) {
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      return null;
    }
    if (json is! Map<String, Object?> || json.isEmpty) {
      return null;
    }
    final Map<String, SessionMark> entries = <String, SessionMark>{};
    bool all = false;
    for (final MapEntry<String, Object?> entry in json.entries) {
      final SessionMark? mark = switch (entry.value) {
        'secure' => SessionMark.secure,
        'sign-out' => SessionMark.signOut,
        _ => null,
      };
      if (mark == null) {
        return null;
      }
      if (entry.key != everyKey) {
        entries[entry.key] = mark;
      } else if (mark == SessionMark.signOut) {
        all = true;
      } else {
        return null;
      }
    }
    return (entries: entries, all: all);
  }

  Future<void> _replace(String file, _Marks marks) {
    final String text = jsonEncode(<String, String>{
      if (marks.all) everyKey: 'sign-out',
      for (final MapEntry<String, SessionMark> entry in marks.entries.entries)
        entry.key: switch (entry.value) {
          SessionMark.secure => 'secure',
          SessionMark.signOut => 'sign-out',
        },
    });
    final void Function(String text)? onReplace = this.onReplace;
    return path.replaceMarkerFile(
      file,
      text,
      beforeRename: onReplace == null ? null : () => onReplace(text),
    );
  }
}

/// The session file as the storage that `SecureAuthStorage` moves the
/// sessions from: deleting a session from it (after it moved, or after a
/// sign-out reached the store) marks it `secure` first, so that from then on
/// the file is never read for it, even when the store cannot be opened.
///
/// It never replaces a `sign-out` mark: when the mark is `sign-out` (its own
/// or through `*`), nothing is marked; when the mark cannot be read, it
/// counts as `sign-out`, nothing is marked and a line is printed. A `secure`
/// mark that cannot be written is printed too. The session is deleted from
/// the file in every case: the store holds the copy that was read back, or
/// the user signed out, and a session left in the file would move back into
/// the store at the next start.
class MarkingFileStorage implements AuthStorage {
  /// The session file [file], marked in [marker].
  MarkingFileStorage(this.file, this.marker);

  /// The session file.
  final AuthStorage file;

  /// The marker of the secure store.
  final SecureStoreMarker marker;

  @override
  FutureOr<String?> read(String key) => file.read(key);

  @override
  Future<void> write(String key, String? value) async {
    if (value == null) {
      try {
        if (await marker.markOf(key) != SessionMark.signOut) {
          await marker.mark(key, SessionMark.secure);
        }
      } on Exception catch (e) {
        debugPrint(
          'firebase_auth_dart_platform: the marker of the secure store could '
          'not be read or written (${storageErrorReason(e)}); the session is '
          'deleted from the old session file all the same.',
        );
      }
    }
    await file.write(key, value);
  }
}

/// The default storage of the sessions where the platform has a secure store:
/// the secure store, or memory when that store is unavailable. A session is
/// never written to a file.
///
/// **Used only behind a `FallbackStorage`.** After a session write that fails
/// or stays in memory this class marks nothing: whether the store then holds
/// the session of another user, and must lose it, is decided by the
/// `FallbackStorage` in front of it, which knows the user it last saw there.
/// Alone, this class does not protect against another user's older session.
///
/// **The calls of one key must be ordered:** the caller waits for a call of a
/// key to complete before it makes the next call of that key. A session
/// write reads the mark and writes `secure` later without reading it again,
/// so a delete of the same key that ran in between would lose its `sign-out`
/// mark without the delete of rule 3. The client does this (its `_Lane` runs
/// the storage calls of a key one at a time in the isolate); nothing in this
/// class does. Calls of different keys need no order.
///
/// Before the first operation, a probe decides for the whole life of the
/// object (the default storage is one object per program): it writes a value
/// under [probeKey] in [direct], reads it back and deletes it. A read alone
/// cannot tell: a macOS build without the keychain entitlement reads a
/// missing key as null and fails only at the first write.
///
/// * The probe succeeds: every operation goes to the secure store from then
///   on, and its errors are thrown, so that a session that is stored but
///   cannot be read is never mistaken for no session. When the store becomes
///   unavailable later in the run, the error is thrown too: the shim's
///   `FallbackStorage` keeps a failed write in memory.
/// * A step of the probe fails with a [SecureAuthStorageException] whose
///   `isUnavailable` is true (no plugin, no Secret Service, a locked keyring,
///   a macOS build without the keychain entitlement, DPAPI refusing access on
///   Windows): the store is unavailable for the run. Every session is kept in
///   memory until the program ends: the app starts signed out, and neither
///   the store nor [legacyFile] is read or written with a session. One line
///   per process says so.
/// * Any other failure of the probe (an iPhone that is locked for now) is
///   thrown by the operation that waited for it; the next operation probes
///   again.
///
/// [legacyFile] is the session file of earlier versions (Linux, macOS,
/// Windows), which kept the sessions there in plaintext. With the store
/// available, [secure] moves a session found in it into the store and deletes
/// it from the file; when the store already holds a session, that one is
/// returned and the file's is deleted. Nothing else reads it, and nothing
/// writes a session to it.
///
/// The [marker] keeps, for each session key, whether its session lives in the
/// secure store or was signed out. It is a plain file, so it can be written
/// when the store refuses, and a write of it is on disk when the call
/// returns. A session is marked `secure` before it is written to the store,
/// and before it is deleted from [legacyFile] after it moved; a marked
/// session is never read from [legacyFile]. Six rules:
///
/// 1. **A delete marks first.** A delete (a sign-out) marks the session
///    `sign-out` before the probe and before the store is asked, without
///    reading the mark. It completes normally when the store deleted the
///    session or the mark is written, and rethrows the error of the store or
///    of the probe otherwise. A mark that failed is tried once more before
///    that, and when it fails again it is owed: the next write of the key in
///    the run tries it before anything else. It is owed until it is written
///    or a later session of the key is written to the store, which replaces
///    the session the mark was for.
/// 2. **A `sign-out` mark stays until the next session is written.** A read
///    of a session marked `sign-out` deletes it from the store and from
///    [legacyFile] and returns null, at every read: on Android the store
///    reports a delete as done before it is on disk.
/// 3. **A session over a `sign-out` mark deletes first.** The session is
///    deleted from the store, then marked `secure`, then written. A failed
///    delete fails the write and leaves the mark. Nothing else turns
///    `sign-out` into `secure`.
/// 4. **A session the store refuses after a good probe marks nothing.** The
///    error is rethrown and the mark is left as it is.
/// 5. **The helper of the old file never replaces a `sign-out` mark**
///    ([MarkingFileStorage]).
/// 6. **While the store has not been used in the run, only a delete marks.**
///    When the probe threw, a session write rethrows; when the store is
///    unavailable, it goes to memory. Neither marks, and neither touches
///    [legacyFile]: no session could be read in such a run, and a sign-in in
///    it must not destroy the session the user never left
///    ([storeNotUsedInThisRun]). A delete still marks (rule 1), so the stored
///    session is deleted at the next start that can use the store.
///
/// A marker that cannot be read never lets a session in: a read throws (the
/// app starts signed out, nothing is read or deleted) and a session write
/// throws (the session stays in memory). It never keeps a delete from the
/// store.
///
/// What is not covered: a session stored by an earlier run comes back at the
/// next start when a run without the store ended without a delete (also when
/// another user signed in during it), and when both the delete and the mark
/// of a sign-out failed. On Linux such a run also comes from a keyring prompt
/// answered later than the timeout of the keyring gate of
/// `firebase_auth_secure_storage_flutter` (60 s): that user is signed out for
/// the run although the keyring holds his session.
///
/// The probe entry is deleted in every case where it may have been written.
/// Operations started while the probe runs wait for it. Without a services
/// binding (an app that uses Firebase before
/// `WidgetsFlutterBinding.ensureInitialized()`), no plugin can be called, so
/// the store counts as unavailable, without a probe.
class SecureDefaultStorage implements AuthStorage {
  /// A storage in [secure], or in memory when [secure] is unavailable.
  ///
  /// [direct] is a storage in the same secure store and namespace as [secure]
  /// that touches nothing else (no `migrateFrom`). [legacyFile] is the old
  /// session file; [secure] then moves the sessions from a
  /// [MarkingFileStorage] of that file. It is null where there never was one
  /// (Android, iOS). [marker] is the marker of the secure store; null only
  /// where there is no place for its file.
  SecureDefaultStorage({
    required this.secure,
    required this.direct,
    this.legacyFile,
    this.marker,
  });

  /// The key of the probe entry in [direct].
  static const String probeKey = '.probe';

  /// The secure store, a `SecureAuthStorage` that moves the sessions from the
  /// session file.
  final AuthStorage secure;

  /// The secure store without the move: the probe writes, reads and deletes
  /// [probeKey] in it, and the sessions the marker places in the store are
  /// read and written in it.
  final AuthStorage direct;

  /// The session file of earlier versions; null when there is none. Only
  /// deleted from here ([_deleteFromFile]); [secure] moves the sessions out
  /// of it. Never write a session to it.
  final AuthStorage? legacyFile;

  /// The marker of the secure store; null when there is no place for it.
  final SecureStoreMarker? marker;

  /// The sessions of a run where the store cannot be used.
  final InMemoryAuthStorage _memory = InMemoryAuthStorage();

  /// The keys whose `sign-out` mark could not be written at a delete: the
  /// next write of the key tries it again first. A key leaves the set when
  /// the mark is written, and when a later session is written to the store.
  final Set<String> _markOwed = <String>{};

  _Choice _choice = _Choice.undecided;
  Future<bool>? _deciding;
  String _reason = '';
  String _remedy = '';

  /// Whether the secure store was unavailable at the probe: the sessions are
  /// kept in memory.
  bool get usesMemory => _choice == _Choice.unavailable;

  /// Whether no probe has succeeded in this run so far: the store is
  /// unavailable, or every probe threw. No session could be read from the
  /// store then, so what it holds is not known to anybody.
  ///
  /// Worked out from the state at the time of the call, never remembered: it
  /// is false for good from the first probe that succeeds. A
  /// `FallbackStorage` asks it at the moment a session write failed, where it
  /// says "the probe threw for this write".
  bool get storeNotUsedInThisRun => _choice != _Choice.secure;

  @override
  Future<String?> read(String key) async {
    if (!await _decide()) {
      _announceMemory();
      return _memory.read(key);
    }
    final SessionMark? mark = await marker?.markOf(key);
    switch (mark) {
      case null:
        final String? value = await secure.read(key);
        if (value != null) {
          // The store's session wins over a copy the file still holds (an
          // install from before the marker): the copy is deleted now.
          await _deleteFromFile(key);
        }
        return value;
      case SessionMark.signOut:
        // The mark stays: only a session written later replaces it.
        await direct.write(key, null);
        await _deleteFromFile(key);
        return null;
      case SessionMark.secure:
        final String? value = await direct.read(key);
        await _deleteFromFile(key);
        return value;
    }
  }

  @override
  Future<void> write(String key, String? value) =>
      value == null ? _delete(key) : _writeSession(key, value);

  /// A sign-out: the mark first, then the store.
  Future<void> _delete(String key) async {
    final bool marked = await _markSignOut(key, announce: true);
    try {
      final bool usable;
      try {
        usable = await _decide();
      } on Exception {
        // Nothing can be asked of the store. The copy in the old session
        // file goes, whether the mark was written or not.
        await _deleteFromFile(key);
        rethrow;
      }
      if (!usable) {
        _announceMemory();
        _memory.write(key, null);
        await _deleteFromFile(key);
      } else {
        // Deletes the session from the old file too (MarkingFileStorage).
        await secure.write(key, null);
      }
    } on Exception {
      if (marked || await _markSignOut(key, announce: false)) {
        // The mark completes the sign-out: every later read deletes the
        // session before anything is read.
        return;
      }
      _oweMark(key);
      rethrow;
    }
    if (!marked && !await _markSignOut(key, announce: false)) {
      _oweMark(key);
    }
  }

  Future<void> _writeSession(String key, String value) async {
    if (_markOwed.contains(key)) {
      await _markSignOut(key, announce: true);
    }
    // A probe that throws is rethrown, and nothing is marked.
    if (!await _decide()) {
      // Nothing is marked, and the old session file is not touched.
      _announceMemory();
      _memory.write(key, value);
      return;
    }
    final SecureStoreMarker? marker = this.marker;
    if (marker == null) {
      return secure.write(key, value);
    }
    final SessionMark? mark = await marker.markOf(key);
    if (mark == SessionMark.signOut) {
      await direct.write(key, null);
    }
    await marker.mark(key, SessionMark.secure);
    // A refused write is rethrown, and the mark is left as it is.
    await direct.write(key, value);
    // The session a `sign-out` mark was owed for is overwritten now: the mark
    // is no longer owed, or it would sign out this session at its next write.
    _markOwed.remove(key);
    if (mark != SessionMark.secure) {
      await _deleteFromFile(key);
    }
  }

  /// Marks the session of [key] `sign-out`. Returns whether the file says so
  /// now: false without a marker, and when the mark failed, which is printed
  /// when [announce] is true. Never throws an [Exception].
  Future<bool> _markSignOut(String key, {required bool announce}) async {
    final SecureStoreMarker? marker = this.marker;
    if (marker == null) {
      return false;
    }
    try {
      await marker.mark(key, SessionMark.signOut);
    } on Exception catch (e) {
      if (announce) {
        debugPrint(
          'firebase_auth_dart_platform: a sign-out could not be recorded in '
          'the marker of the secure store (${storageErrorReason(e)}); the '
          'session the store holds may come back at the next start.',
        );
      }
      return false;
    }
    _markOwed.remove(key);
    return true;
  }

  void _oweMark(String key) {
    if (marker != null) {
      _markOwed.add(key);
    }
  }

  /// Deletes the session of [key] from the old session file. A failure is
  /// printed, not thrown.
  Future<void> _deleteFromFile(String key) async {
    final AuthStorage? file = legacyFile;
    if (file == null) {
      return;
    }
    try {
      if (await file.read(key) != null) {
        await file.write(key, null);
      }
    } on Exception catch (e) {
      debugPrint(
        'firebase_auth_dart_platform: a session could not be deleted from '
        'the old session file (${storageErrorReason(e)}); delete the file.',
      );
    }
  }

  /// Whether the secure store can be used in this run; probes it first.
  Future<bool> _decide() async {
    switch (_choice) {
      case _Choice.secure:
        return true;
      case _Choice.unavailable:
        return false;
      case _Choice.undecided:
        return _deciding ??= _probeOnce().whenComplete(() => _deciding = null);
    }
  }

  Future<bool> _probeOnce() async {
    if (!_hasServicesBinding()) {
      _unavailable(
        'no services binding',
        'Call WidgetsFlutterBinding.ensureInitialized() before the first use '
            'of Firebase.',
      );
      return false;
    }
    try {
      await _probe();
    } on SecureAuthStorageException catch (e) {
      if (!e.isUnavailable) {
        rethrow;
      }
      _unavailable(storageErrorReason(e), storageErrorRemedy(e));
      return false;
    }
    _choice = _Choice.secure;
    return true;
  }

  Future<void> _probe() async {
    final String value = 'probe ${DateTime.now().microsecondsSinceEpoch}';
    // A failed write stores nothing: there is nothing to delete then.
    await direct.write(probeKey, value);
    try {
      final String? back = await direct.read(probeKey);
      if (back != value) {
        throw SecureAuthStorageException(
          platform: kIsWeb ? 'web' : defaultTargetPlatform.name,
          operation: 'read',
          cause: Exception(
            'the probe value read back from the secure store differs from '
            'the one written',
          ),
        );
      }
    } on Exception {
      await _deleteProbeAfterFailure();
      rethrow;
    }
    await direct.write(probeKey, null);
  }

  /// Deletes the probe entry after its read failed. That failure is what the
  /// probe reports, so a failure here is printed, not thrown over it, unless
  /// it only repeats that the store is unavailable (the line of
  /// [_announceMemory] says so already).
  Future<void> _deleteProbeAfterFailure() async {
    try {
      await direct.write(probeKey, null);
    } on SecureAuthStorageException catch (e) {
      if (!e.isUnavailable) {
        debugPrint(
          'firebase_auth_dart_platform: the probe entry of the secure store '
          'could not be deleted (${storageErrorReason(e)}).',
        );
      }
    }
  }

  void _unavailable(String reason, String remedy) {
    _choice = _Choice.unavailable;
    _reason = reason;
    _remedy = remedy;
  }

  /// The one line of the process. It names no session, token or session key.
  void _announceMemory() {
    if (_memoryAnnounced) {
      return;
    }
    _memoryAnnounced = true;
    debugPrint(
      'firebase_auth_dart_platform: the secure store is unavailable '
      '($_reason); the session is kept in memory until the program ends. '
      '$_remedy To keep a session file, pass storageFor.',
    );
  }

  /// Whether a services binding exists, through which the plugin is called.
  ///
  /// `ServicesBinding.instance` has no nullable form: without a binding it
  /// throws a `FlutterError` in debug builds and a `TypeError` (a null check)
  /// in release builds, both `Error`s.
  static bool _hasServicesBinding() {
    try {
      return identical(ServicesBinding.instance, ServicesBinding.instance);
    } on Error {
      return false;
    }
  }
}
