import 'package:meta/meta.dart';

import 'limits.dart';

/// The policy of a `FirebaseAnalytics`: when sessions end, how events are batched and how many are kept.
///
/// The value is fixed once the client is created. The defaults suit most programs.
@immutable
final class AnalyticsOptions {
  /// Options with the given values.
  ///
  /// `FirebaseAnalytics` throws an [ArgumentError] for a value out of range (see the fields).
  const AnalyticsOptions({
    this.sessionTimeout = const Duration(minutes: 30),
    this.collectionEnabledByDefault = true,
    this.batchDelay = const Duration(seconds: 5),
    this.maxQueuedEvents = 1000,
  });

  /// A new session starts when no event was logged for this long. Must be positive.
  final Duration sessionTimeout;

  /// Whether events are collected until `setAnalyticsCollectionEnabled` is called; the value passed there is
  /// kept in the store and wins from then on.
  final bool collectionEnabledByDefault;

  /// How long the first event of a batch waits for others. Must not be negative.
  final Duration batchDelay;

  /// The most events kept unsent; when it is reached the oldest go first. At least 25, the events of one
  /// request.
  final int maxQueuedEvents;

  /// A copy with the given values replaced.
  AnalyticsOptions copyWith({
    Duration? sessionTimeout,
    bool? collectionEnabledByDefault,
    Duration? batchDelay,
    int? maxQueuedEvents,
  }) => AnalyticsOptions(
    sessionTimeout: sessionTimeout ?? this.sessionTimeout,
    collectionEnabledByDefault:
        collectionEnabledByDefault ?? this.collectionEnabledByDefault,
    batchDelay: batchDelay ?? this.batchDelay,
    maxQueuedEvents: maxQueuedEvents ?? this.maxQueuedEvents,
  );

  @override
  bool operator ==(Object other) =>
      other is AnalyticsOptions &&
      other.sessionTimeout == sessionTimeout &&
      other.collectionEnabledByDefault == collectionEnabledByDefault &&
      other.batchDelay == batchDelay &&
      other.maxQueuedEvents == maxQueuedEvents;

  @override
  int get hashCode => Object.hash(
    sessionTimeout,
    collectionEnabledByDefault,
    batchDelay,
    maxQueuedEvents,
  );

  @override
  String toString() =>
      'AnalyticsOptions(sessionTimeout: $sessionTimeout, collectionEnabledByDefault: '
      '$collectionEnabledByDefault, batchDelay: $batchDelay, maxQueuedEvents: $maxQueuedEvents)';
}

/// The range check of [AnalyticsOptions]. Not exported.
extension AnalyticsOptionsCheck on AnalyticsOptions {
  /// Throws an [ArgumentError] when a value is out of range.
  void check() {
    if (sessionTimeout <= Duration.zero) {
      throw ArgumentError.value(
        sessionTimeout,
        'sessionTimeout',
        'Must be positive',
      );
    }
    if (maxQueuedEvents < ProtocolLimits.maxEventsPerRequest) {
      throw ArgumentError.value(
        maxQueuedEvents,
        'maxQueuedEvents',
        'Must be at least ${ProtocolLimits.maxEventsPerRequest}',
      );
    }
    if (batchDelay < Duration.zero) {
      throw ArgumentError.value(
        batchDelay,
        'batchDelay',
        'Must not be negative',
      );
    }
  }
}
