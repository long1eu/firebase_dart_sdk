import 'package:meta/meta.dart';

import 'format.dart';

/// How an `ErrorReporter` formats, limits and queues events. Every field has a default.
@immutable
final class ErrorReporterOptions {
  /// The options. The limits must be at least 1, which `ErrorReporter` checks.
  const ErrorReporterOptions({
    this.messageFormat = MessageFormat.v8,
    this.libraryFramePrefixes = defaultLibraryFramePrefixes,
    this.collectionEnabledByDefault = true,
    this.maxQueueLength = 100,
    this.maxEventsPerMinute = 30,
    this.maxSimilarEventsPerMinute = 5,
    this.sendDelay = const Duration(seconds: 2),
  });

  /// How errors become messages; see [MessageFormat].
  final MessageFormat messageFormat;

  /// In the [MessageFormat.v8] format, the frames at the top of a stack whose URI starts with one of these are left
  /// out, up to the first other frame, so the console titles and groups the error by the program's own code. By
  /// default the core libraries and Flutter ([defaultLibraryFramePrefixes]); add the prefixes of other libraries
  /// (`'package:bloc/'`), or give an empty set to send every frame. When every frame is a library frame, all are
  /// sent.
  final Set<String> libraryFramePrefixes;

  /// Whether events are recorded until `setCollectionEnabled` is called. An app that must not report without
  /// consent sets it to false.
  final bool collectionEnabledByDefault;

  /// The most events kept in the queue; the oldest go first.
  final int maxQueueLength;

  /// The most events recorded in a minute.
  final int maxEventsPerMinute;

  /// The most events of one kind (error type and top frame) recorded in a minute.
  final int maxSimilarEventsPerMinute;

  /// How long after an error is recorded the queue is sent, so errors that come together go together. Fatal
  /// errors, and every event of the structured-log transport, skip it.
  final Duration sendDelay;

  /// A copy with the given fields replaced.
  ErrorReporterOptions copyWith({
    MessageFormat? messageFormat,
    Set<String>? libraryFramePrefixes,
    bool? collectionEnabledByDefault,
    int? maxQueueLength,
    int? maxEventsPerMinute,
    int? maxSimilarEventsPerMinute,
    Duration? sendDelay,
  }) => ErrorReporterOptions(
    messageFormat: messageFormat ?? this.messageFormat,
    libraryFramePrefixes: libraryFramePrefixes ?? this.libraryFramePrefixes,
    collectionEnabledByDefault:
        collectionEnabledByDefault ?? this.collectionEnabledByDefault,
    maxQueueLength: maxQueueLength ?? this.maxQueueLength,
    maxEventsPerMinute: maxEventsPerMinute ?? this.maxEventsPerMinute,
    maxSimilarEventsPerMinute:
        maxSimilarEventsPerMinute ?? this.maxSimilarEventsPerMinute,
    sendDelay: sendDelay ?? this.sendDelay,
  );

  @override
  bool operator ==(Object other) =>
      other is ErrorReporterOptions &&
      other.messageFormat == messageFormat &&
      other.libraryFramePrefixes.length == libraryFramePrefixes.length &&
      other.libraryFramePrefixes.containsAll(libraryFramePrefixes) &&
      other.collectionEnabledByDefault == collectionEnabledByDefault &&
      other.maxQueueLength == maxQueueLength &&
      other.maxEventsPerMinute == maxEventsPerMinute &&
      other.maxSimilarEventsPerMinute == maxSimilarEventsPerMinute &&
      other.sendDelay == sendDelay;

  @override
  int get hashCode => Object.hash(
    messageFormat,
    Object.hashAllUnordered(libraryFramePrefixes),
    collectionEnabledByDefault,
    maxQueueLength,
    maxEventsPerMinute,
    maxSimilarEventsPerMinute,
    sendDelay,
  );

  @override
  String toString() =>
      'ErrorReporterOptions(${messageFormat.name}, queue: $maxQueueLength, '
      '$maxEventsPerMinute/min, $maxSimilarEventsPerMinute similar/min, delay: $sendDelay)';
}

/// What an `ErrorReporter` tells its `onDiagnostic` callback.
enum ReporterDiagnosticKind {
  /// The saved state could not be read, also at a second try, or its collection switch is not a boolean. It
  /// may hold an opt-out: nothing is recorded, sent or saved until `ErrorReporter.setCollectionEnabled` is
  /// called. Reported once.
  stateNotRead,

  /// The state could not be saved.
  stateNotSaved,

  /// `close` did not send the queue in time; it stays in the store.
  closeTimedOut,

  /// An error was recorded after `close`, and is not recorded.
  recordedAfterClose,

  /// `beforeSend` threw; the event is dropped.
  beforeSendThrew,

  /// An error could not be recorded (formatting or storing it failed).
  recordFailed,

  /// The queue was full; the oldest events were dropped.
  queueFull,

  /// A send failed for a reason that may pass; the queue tries again after the backoff.
  sendFailed,

  /// The server refused an event; it is dropped.
  eventRefused,

  /// An event failed too many times in a row; it is dropped.
  eventGaveUp,
}

/// A problem the reporter met. It never holds a credential.
@immutable
final class ReporterDiagnostic {
  /// A diagnostic of [kind], said in [message].
  const ReporterDiagnostic(this.kind, this.message);

  /// What happened.
  final ReporterDiagnosticKind kind;

  /// One line for a log.
  final String message;

  @override
  bool operator ==(Object other) =>
      other is ReporterDiagnostic &&
      other.kind == kind &&
      other.message == message;

  @override
  int get hashCode => Object.hash(kind, message);

  @override
  String toString() => message;
}
