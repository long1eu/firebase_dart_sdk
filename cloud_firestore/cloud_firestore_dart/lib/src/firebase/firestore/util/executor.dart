import 'dart:async';

/// Runs asynchronous work. This port runs it on the spot, on the caller's event loop, where the Android SDK hands it to
/// a java executor.
class Executor {
  /// Creates an executor; it keeps no state, so any two behave the same.
  Executor();

  /// Runs [handler] right away and returns its result.
  Future<T> run<T>(final Future<T> Function() handler) => handler();

  /// Releases the executor's resources; there are none, as work runs inline.
  void close() {}
}
