import 'package:firebase_installations_dart/firebase_installations_dart.dart';

/// The `retryAfter` of [error], which only the throttled and bad-config errors carry.
DateTime? retryAfterOf(Object? error) => switch (error) {
  InstallationsThrottledException(:final retryAfter) => retryAfter,
  InstallationsBadConfigException(:final retryAfter) => retryAfter,
  _ => throw ArgumentError.value(error, 'error', 'has no retryAfter'),
};
