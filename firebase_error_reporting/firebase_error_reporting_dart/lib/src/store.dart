import 'dart:convert';

import 'package:meta/meta.dart';

import 'local_storage_stub.dart'
    if (dart.library.js_interop) 'local_storage_web.dart'
    as local_storage;
import 'model.dart';
import 'wire.dart';

/// What an `ErrorReporter` keeps between runs: the user, the collection switch and the queue of events not
/// sent yet.
@immutable
final class ErrorReportingState {
  /// Creates a state. The [queue] is copied into an unmodifiable list.
  ErrorReportingState({
    this.user,
    this.collectionEnabled,
    List<ErrorEvent> queue = const <ErrorEvent>[],
  }) : queue = List<ErrorEvent>.unmodifiable(queue),
       _authUids = const <String?>[];

  ErrorReportingState._labelled({
    this.user,
    this.collectionEnabled,
    required List<ErrorEvent> queue,
    required List<String?> authUids,
  }) : queue = List<ErrorEvent>.unmodifiable(queue),
       _authUids = List<String?>.unmodifiable(authUids);

  /// The state of a reporter that never ran.
  static final ErrorReportingState empty = ErrorReportingState();

  /// Decodes the JSON of [toJson]. Events that cannot be decoded are skipped, and a user that is not text is
  /// left out; anything that is not a state throws a [FormatException], and so does a `collectionEnabled`
  /// that is not a boolean: it may have been an opt-out, and the reporter stays off when a load throws.
  factory ErrorReportingState.fromJson(Object? json) {
    if (json is! Map<String, Object?>) {
      throw const FormatException('Not an error reporting state.');
    }
    final Object? queue = json['queue'];
    final Object? enabled = json['collectionEnabled'];
    final Object? user = json['user'];
    if (enabled != null && enabled is! bool) {
      throw const FormatException('The collection switch is not a boolean.');
    }
    final List<ErrorEvent> events = <ErrorEvent>[];
    final List<String?> authUids = <String?>[];
    if (queue is List) {
      for (final Object? item in queue) {
        if (_decode(item) case final ErrorEvent event) {
          events.add(event);
          authUids.add(_authUidOf(item));
        }
      }
    }
    return ErrorReportingState._labelled(
      user: user is String ? user : null,
      collectionEnabled: enabled as bool?,
      queue: events,
      authUids: authUids,
    );
  }

  /// The user of `ErrorReporter.setUser`, or null.
  final String? user;

  /// The value of the last `ErrorReporter.setCollectionEnabled`, or null when it was never called.
  final bool? collectionEnabled;

  /// The events not sent yet, oldest first. Unmodifiable.
  final List<ErrorEvent> queue;

  /// For each event of [queue], the Firebase user who was signed in when it was recorded, or null for nobody
  /// and for an event whose user is not known (a state made by the public constructor, a store written by a
  /// version that kept none). Shorter than [queue] when the last events have none. Not part of an
  /// [ErrorEvent]: it is never sent, it only decides whether the relay transport may add an ID token.
  final List<String?> _authUids;

  String? _authUidAt(int index) =>
      index < _authUids.length ? _authUids[index] : null;

  /// The JSON the stores keep. An event recorded while a Firebase user was signed in holds that user's uid as
  /// `authUid`; a state decoded with [ErrorReportingState.fromJson] keeps it.
  Map<String, Object?> toJson() => <String, Object?>{
    'version': 1,
    'user': ?user,
    'collectionEnabled': ?collectionEnabled,
    'queue': <Object?>[
      for (int index = 0; index < queue.length; index++)
        <String, Object?>{
          ...storeJson(queue[index]),
          'authUid': ?_authUidAt(index),
        },
    ],
  };

  @override
  bool operator ==(Object other) =>
      other is ErrorReportingState &&
      other.user == user &&
      other.collectionEnabled == collectionEnabled &&
      other.queue.length == queue.length &&
      _sameEvents(other, this);

  @override
  int get hashCode => Object.hash(
    user,
    collectionEnabled,
    Object.hashAll(queue),
    Object.hashAll(<String?>[
      for (int index = 0; index < queue.length; index++) _authUidAt(index),
    ]),
  );

  @override
  String toString() =>
      'ErrorReportingState(collectionEnabled: $collectionEnabled, ${queue.length} queued)';

  static bool _sameEvents(ErrorReportingState a, ErrorReportingState b) {
    for (int i = 0; i < a.queue.length; i++) {
      if (a.queue[i] != b.queue[i] || a._authUidAt(i) != b._authUidAt(i)) {
        return false;
      }
    }
    return true;
  }

  /// The `authUid` a store kept with [item]; null when there is none or it is not a uid.
  static String? _authUidOf(Object? item) {
    final Object? uid = item is Map<String, Object?> ? item['authUid'] : null;
    return uid is String && uid.isNotEmpty ? uid : null;
  }

  static ErrorEvent? _decode(Object? item) {
    if (item is! Map<String, Object?>) {
      return null;
    }
    try {
      return eventFromStoreJson(item);
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }
}

/// Where an `ErrorReporter` keeps its [ErrorReportingState].
///
/// Three stores ship: [ErrorReportingStore.memory], [ErrorReportingStore.localStorage] in a browser, and
/// `FileErrorReportingStore` in `package:firebase_error_reporting_dart/io.dart`. A store of your own
/// implements [load] and [save].
abstract interface class ErrorReportingStore {
  /// A store that keeps the state in memory: the queue is lost when the program ends.
  factory ErrorReportingStore.memory() = _MemoryStore;

  /// A store in the browser's `localStorage` under [key]. Throws an [UnsupportedError] outside a browser.
  factory ErrorReportingStore.localStorage({
    String key = 'firebase_error_reporting',
  }) => local_storage.LocalStorageStore(key);

  /// Loads the saved state; [ErrorReportingState.empty] only when nothing was saved, a first run.
  ///
  /// Throws when a saved state exists and cannot be read or is not valid: it may hold an opt-out. The
  /// reporter then loads once more and, when that fails too, records, sends and saves nothing until
  /// `ErrorReporter.setCollectionEnabled` is called (decided 2026-12-25; before, it started empty with the
  /// default and its next save wrote over the saved state). A store of your own must not answer
  /// [ErrorReportingState.empty] for a state it could not read.
  Future<ErrorReportingState> load();

  /// Saves [state] in place of the saved one.
  ///
  /// Keep the state itself or its [ErrorReportingState.toJson], and give back that state or
  /// [ErrorReportingState.fromJson] of it: the state holds, beside each event, the Firebase user it was recorded
  /// for. A state rebuilt from [ErrorReportingState.queue] with the constructor has lost them, and its events go
  /// to a relay without an ID token.
  Future<void> save(ErrorReportingState state);
}

final class _MemoryStore implements ErrorReportingStore {
  ErrorReportingState _state = ErrorReportingState.empty;

  @override
  Future<ErrorReportingState> load() async => _state;

  @override
  Future<void> save(ErrorReportingState state) async {
    _state = state;
  }
}

/// A state whose events carry the Firebase user signed in when each was recorded: [authUids] holds, for the
/// event of [queue] at the same place, the uid, or null for nobody.
@internal
ErrorReportingState labelledState({
  String? user,
  bool? collectionEnabled,
  required List<ErrorEvent> queue,
  required List<String?> authUids,
}) => ErrorReportingState._labelled(
  user: user,
  collectionEnabled: collectionEnabled,
  queue: queue,
  authUids: authUids,
);

/// The Firebase user who was signed in when the event of [state] at [index] was recorded; null for nobody and
/// when it is not known.
@internal
String? authUidAt(ErrorReportingState state, int index) =>
    state._authUidAt(index);

/// [state] without its [count] oldest events.
@internal
ErrorReportingState withoutOldest(ErrorReportingState state, int count) =>
    ErrorReportingState._labelled(
      user: state.user,
      collectionEnabled: state.collectionEnabled,
      queue: state.queue.sublist(count),
      authUids: <String?>[
        for (int index = count; index < state.queue.length; index++)
          state._authUidAt(index),
      ],
    );

/// Encodes [state] for a store that keeps text.
@internal
String encodeState(ErrorReportingState state) => jsonEncode(state.toJson());

/// Decodes the text of [encodeState].
@internal
ErrorReportingState decodeState(String text) =>
    ErrorReportingState.fromJson(jsonDecode(text));
