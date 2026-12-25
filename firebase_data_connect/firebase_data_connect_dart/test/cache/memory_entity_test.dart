// The entity suite on the memory store.
library;

import 'entity_suite.dart';
import 'entity_values_suite.dart';
import 'support/cache_harness.dart';

void main() {
  entityValuesSuite('the memory store', MemoryHarness.new);
  entitySuite('the memory store', MemoryHarness.new);
}
