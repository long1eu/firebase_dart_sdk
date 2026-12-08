// The isolation suite and the interleaving sweep on the memory store.
library;

import 'isolation_suite.dart';
import 'isolation_sweep.dart';
import 'support/cache_harness.dart';

void main() {
  isolationSuite('the memory store', MemoryHarness.new);
  isolationSweep('the memory store', MemoryHarness.new);
}
