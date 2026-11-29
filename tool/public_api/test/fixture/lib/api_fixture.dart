library;

import 'package:meta/meta.dart';

export 'src/hidden.dart' show Exposed, InternalHelper, makeHelper;

/// Clean: nothing is reported.
class Clean {
  Clean();
  Clean.named();

  /// The sanctioned seam.
  @visibleForTesting
  Clean.test({int? clock});

  @visibleForTesting
  Clean.forTesting();

  int get value => 1;

  void run(String name, {List<int>? items}) {}

  // Private members are not public API.
  @visibleForTesting
  void _hook() {}
}

class Bad {
  Bad();

  Bad.internal();

  @visibleForTesting
  Bad.seam();

  @internal
  void plumbing() {}

  @visibleForTesting
  int get peek => 1;

  @internal
  int field = 0;

  void takes(@visibleForTesting int clock) {}

  Map<String, List<InternalState>>? leaks() => null;

  void accepts(void Function(InternalState state) callback) {}
}

@internal
class Marked {}

class InternalState {}

class Child extends InternalState {}

typedef StateFn = InternalState Function();

@visibleForTesting
void helper() {}

InternalState? topLevel;

extension ClockX on int {
  @internal
  int get tick => this;
}

// Private types are not exported.
class _Private {
  @internal
  void m() {}
}
