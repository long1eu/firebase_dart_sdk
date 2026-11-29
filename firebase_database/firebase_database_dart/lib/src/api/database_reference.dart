// A location in the database, to read and write. JS: `api/Reference_impl.ts` (`ReferenceImpl`, `set`,
// `update`, `push`, `runTransaction`); Android: `DatabaseReference.java`.
library;

import 'package:firebase_database_dart/src/api/data_snapshot.dart';
import 'package:firebase_database_dart/src/api/firebase_database.dart';
import 'package:firebase_database_dart/src/api/on_disconnect.dart';
import 'package:firebase_database_dart/src/api/query.dart';
import 'package:firebase_database_dart/src/api/transaction.dart';
import 'package:firebase_database_dart/src/api/transaction_handler.dart';
import 'package:firebase_database_dart/src/api/transaction_result.dart';
import 'package:firebase_database_dart/src/api/user_value.dart';
import 'package:firebase_database_dart/src/core/compound_write.dart';
import 'package:firebase_database_dart/src/core/database_error.dart';
import 'package:firebase_database_dart/src/core/path.dart';
import 'package:firebase_database_dart/src/core/repo.dart';
import 'package:firebase_database_dart/src/core/snap/child_key.dart';
import 'package:firebase_database_dart/src/core/snap/children_node.dart';
import 'package:firebase_database_dart/src/core/snap/indexes/priority_index.dart';
import 'package:firebase_database_dart/src/core/snap/node.dart';
import 'package:firebase_database_dart/src/core/transaction_data.dart';
import 'package:firebase_database_dart/src/core/util/validation.dart';
import 'package:firebase_database_dart/src/core/view/query_spec.dart';
import 'package:meta/meta.dart';

/// A location in the database. Creating one makes no request.
///
/// Get one from [FirebaseDatabase.ref], and walk with [child], [parent] and [root]. As a [Query] it reads and
/// listens; it also writes.
///
/// Writes. A write's local events are queued before its Future completes, so listeners see it at once,
/// offline too. The Future completes when the server answers; while offline it stays pending, not failed. A
/// refused write rolls back with events, then fails (for example `permission-denied`). Writes are at least
/// once: a write whose acknowledgement was lost is sent again after reconnecting. After
/// [FirebaseDatabase.close] a valid write fails its Future with `database-closed`; an invalid value still
/// throws at the call.
///
/// Values. A value is null, a `bool`, a `num`, a `String`, a `List` or a `Map` with `String` keys, at any
/// depth, or a `ServerValue`. A map may also hold `.priority`, and `.value` when it has no other child: a
/// value with its priority. A `.priority` key wins over a `priority` argument. The client checks the value
/// at the call and throws an [ArgumentError] for any other key with forbidden
/// characters (`.`, `#`, `$`, `[`, `]`, `/` or control characters), a path deeper than 32 segments or
/// longer than 768 bytes (this location's path and the keys inside the value, in UTF-8, with one byte for
/// each `/`), NaN or Infinity, a `priority` argument that is not null, a `num`, a `String` or a
/// `ServerValue`, a leaf over 10 MB, a map key that is not a `String`, or a lone surrogate in a string or
/// key. [child], [push], [FirebaseDatabase.ref], [setPriority] and an empty [update] check no depth or
/// length. A `List` is written as a map with index keys. An empty map or list, or one that holds only
/// nulls, is no data: writing it removes the location. A `-0.0` is sent as 0, and a `double` with no
/// fraction is stored and read back as an `int` (`5.0` reads as `5`). Writes under `.info` throw an
/// [ArgumentError].
///
/// ```dart
/// final DatabaseReference post = db.ref('posts').push();
/// await post.set(<String, Object?>{'title': 'Hello', 'at': ServerValue.timestamp});
/// await post.update(<String, Object?>{'stats/views': 0});
/// ```
final class DatabaseReference extends Query {
  /// Creates the reference for the default query [spec] of [database]. Use [FirebaseDatabase.ref] instead.
  @internal
  const DatabaseReference.internal(super.database, super.spec)
    : super.internal();

  /// The last segment of the path, or null at the root.
  String? get key => spec.path.back?.name;

  /// The reference one level up, or null at the root.
  DatabaseReference? get parent {
    final Path? parentPath = spec.path.parent;
    return parentPath == null
        ? null
        : DatabaseReference.internal(database, QuerySpec.defaultAt(parentPath));
  }

  /// The root of the database.
  DatabaseReference get root => database.ref();

  /// The reference at [path] below this one. [path] may have several segments; empty segments are dropped,
  /// so `child('a//b')` is `child('a/b')` and `child('/')` is this location. Throws an [ArgumentError]
  /// for an empty [path] or an invalid key; `.info` is accepted on the root only. It checks no depth or
  /// length; see the class documentation for the writes that do.
  DatabaseReference child(String path) {
    if (spec.path.isEmpty) {
      validateRootPathString('child', 'path', path);
    } else {
      validatePathString('child', 'path', path);
    }
    return DatabaseReference.internal(
      database,
      QuerySpec.defaultAt(spec.path.childPath(Path(path))),
    );
  }

  /// A new child with a unique key made on this device, ordered by creation time. It only makes the
  /// reference: nothing is written until you call [set] on it. Throws an [ArgumentError] under
  /// `.info`.
  ///
  /// ```dart
  /// await db.ref('messages').push().set(<String, Object?>{'text': 'hi'});
  /// ```
  DatabaseReference push() {
    validateWritablePath('push', spec.path);
    return DatabaseReference.internal(
      database,
      QuerySpec.defaultAt(spec.path.child(ChildKey(database.nextPushId()))),
    );
  }

  /// Replaces the data at this location with [value], and its priority with [priority]. Without
  /// [priority] the location has no priority afterwards, unless [value] is a map with a `.priority`
  /// key. A `null` [value], or an empty map or list (see the class documentation), removes the data,
  /// and no priority is kept. Fires local events before the Future completes; see the class
  /// documentation for completion, rollback and value rules. A transaction at, above or below this
  /// location may fail with `overridden-by-set` (see [runTransaction]). With `persistence` the write
  /// is stored on disk and sent again after a restart; the Future of the run that made it is gone
  /// then.
  ///
  /// A [value] whose longest chain of keys together with this path is longer than 768 bytes throws
  /// an [ArgumentError], and nothing is sent. The Database emulator refused, with `unknown`, a write
  /// the client accepts, with a chain of about 765 bytes; the production server accepted that write
  /// (measured once on each). A flat multi-path [update] is checked path by path.
  Future<void> set(Object? value, {Object? priority}) =>
      _set('set', value, priority);

  Future<void> _set(String fnName, Object? value, Object? priority) {
    final Path path = spec.path;
    validateWritablePath(fnName, path);
    validateUserValue(fnName, value, path);
    if (priority != null) {
      validateNotReadOnlyKey(fnName, path);
      validateUserPriority(fnName, priority);
    }
    final Node node = userValueNode(value, priority);
    return database.write(
      (Repo repo, WriteCompletion done) =>
          repo.setValue(path, node, onComplete: done),
    );
  }

  /// Writes each entry of [values] below this location, leaving other children alone. Keys may be
  /// multi-segment paths (`'a/b'`), which makes one atomic write to several places; a `null` value removes
  /// that child. Two keys where one path is the other or an ancestor of it (`'a'` and `'a/b'`, or
  /// `'a/b'` and `'/a//b'`) throw an [ArgumentError]; `'a'` and `'ab'` do not. A key that names this
  /// location itself (`''`, `'/'` or any string of only slashes) throws an [ArgumentError] that names
  /// the key, and nothing is written; use [set] to replace the location or [remove] to delete it.
  ///
  /// An entry that is, or holds, a map with a non-null `.priority` and no value (only nulls or empty
  /// maps) throws an [ArgumentError]: the server answers such a merge with an error tied to no
  /// request, so its Future would never complete. [set] does not check this: there such a map is no
  /// data. A transaction at, above or below a written path may fail with `overridden-by-set` (see
  /// [runTransaction]).
  ///
  /// An empty [values] map writes nothing and completes the Future in a microtask, with no write
  /// request.
  ///
  /// The server refuses the whole update when keys create a node and set its priority separately
  /// (`{'x/v': 1, 'x/.priority': 3}` with `x` missing): the local write reverts and the Future
  /// fails with `unknown` and the server's reason. Write the node as one object instead,
  /// `{'x': {'v': 1, '.priority': 3}}`.
  Future<void> update(Map<String, Object?> values) {
    final Path path = spec.path;
    validateWritablePath('update', path);
    validateUserMerge('update', values, path);
    final Map<String, Object?> normalized =
        normalizeUserValue(values)! as Map<String, Object?>;
    final CompoundWrite write = CompoundWrite.fromValue(normalized);
    return database.write(
      (Repo repo, WriteCompletion done) =>
          repo.updateChildren(path, write, normalized, onComplete: done),
    );
  }

  /// Sets the priority of this location: null, a `num`, a `String` or a `ServerValue`. The client
  /// keeps no priority for a location that holds no data: there the write is sent but raises no
  /// local event. To create data with a priority, use `set(value, priority: p)`. It checks no depth
  /// or length. With `persistence` the write is stored on disk and sent again after a restart; the
  /// Future of the run that made it is gone then.
  Future<void> setPriority(Object? priority) {
    final Path path = spec.path;
    validateWritablePath('setPriority', path);
    validateUserPriority('setPriority', priority);
    final Path priorityPath = path.child(ChildKey.priority);
    final Node node = userValueNode(priority);
    return database.write(
      (Repo repo, WriteCompletion done) =>
          repo.setValue(priorityPath, node, onComplete: done),
    );
  }

  /// Removes the data at this location: the same as `set(null)`.
  Future<void> remove() => _set('remove', null, null);

  /// Atomically changes the data at this location with [handler].
  ///
  /// The handler's first run happens inside this call, on the value the client holds, so a [set] made right after this call comes after the transaction. Events and the Future
  /// still wait for a later microtask. While the database is still opening its persistence, the first run
  /// happens once it has opened. The handler returns a [Transaction], never a `Future`: it cannot wait. It
  /// may run again when the server's value differs (see [TransactionHandler]). With [applyLocally] each
  /// run raises local events, which a later run or an abort may revert; with [applyLocally] false there
  /// are no local events before the server answers.
  ///
  /// A write the handler makes to this location, above or below it fails this transaction with
  /// `overridden-by-set`. Other writes there ([set], [remove], [setPriority], an [update] that writes
  /// at, above or below this location, and the onDisconnect writes the client applies when the
  /// connection drops) fail it with `overridden-by-set` at once while it waits for an earlier
  /// transaction at, above or below it. Once its value is sent, it waits for the server's answer: it
  /// commits when the server accepts the value, and fails with `overridden-by-set` when the server
  /// answers that its data was stale. A transaction made while offline counts as sent.
  ///
  /// Completes with `committed` true when the server took the value, or false when the handler
  /// aborted. Fails with the handler's own error when it throws, `max-retries` when the handler has
  /// run 25 times and the server still refuses the value, `disconnected` when the connection drops
  /// after the value was sent, `overridden-by-set` when another write overrides it (see above), and
  /// `write-canceled` after [FirebaseDatabase.purgeOutstandingWrites]. While offline the handler
  /// runs on the local value (with [applyLocally] its result raises local events) and the Future
  /// stays pending until the connection returns; there is no timeout. Transactions are kept in
  /// memory only, also with persistence.
  ///
  /// ```dart
  /// final TransactionResult r = await db.ref('seats/left').runTransaction((Object? v) {
  ///   // Nothing cached yet: commit null. When the server holds a value, this runs again with it.
  ///   if (v == null) {
  ///     return Transaction.success(null);
  ///   }
  ///   final int left = v as int;
  ///   return left == 0 ? Transaction.abort() : Transaction.success(left - 1);
  /// });
  /// ```
  Future<TransactionResult> runTransaction(
    TransactionHandler handler, {
    bool applyLocally = true,
  }) {
    const String fnName = 'runTransaction';
    final Path path = spec.path;
    validateWritablePath(fnName, path);
    validateNotReadOnlyKey(fnName, path);

    // The handler's own error (or an invalid value it returned) fails the Future as it is; the
    // transaction aborts.
    Object? thrown;
    StackTrace? thrownStackTrace;

    TransactionOutcome update(Object? currentValue) {
      try {
        final Transaction result = handler(currentValue);
        if (result.aborted) {
          return TransactionOutcome.abort;
        }
        validateUserValue(fnName, result.value, path);
        final Object? priority = result.priority;
        if (priority != null) {
          validateUserPriority(fnName, priority);
        }
        final Object? value = normalizeUserValue(result.value);
        return TransactionSuccess(
          priority == null
              ? value
              : <String, Object?>{
                  '.value': value,
                  '.priority': normalizeUserValue(priority),
                },
        );
      } on Object catch (error, stackTrace) {
        thrown = error;
        thrownStackTrace = stackTrace;
        return TransactionOutcome.abort;
      }
    }

    return database.request<TransactionResult>((
      Repo repo,
      void Function(TransactionResult) complete,
      void Function(Object, [StackTrace?]) fail,
    ) {
      repo.startTransaction(
        path,
        update,
        applyLocally: applyLocally,
        onComplete:
            (DatabaseError? error, Node? node, {required bool committed}) {
              final Object? handlerError = thrown;
              if (handlerError != null) {
                fail(handlerError, thrownStackTrace);
              } else if (error != null) {
                fail(toApiError(error));
              } else {
                complete(
                  TransactionResult.internal(
                    committed: committed,
                    snapshot: DataSnapshot.internal(
                      this,
                      node ?? ChildrenNode.empty,
                      priorityIndex,
                    ),
                  ),
                );
              }
            },
      );
    });
  }

  /// The writes the server applies at this location when this client disconnects.
  OnDisconnect get onDisconnect => OnDisconnect.internal(this);
}
