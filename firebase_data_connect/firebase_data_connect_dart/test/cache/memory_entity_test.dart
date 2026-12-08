// The entity suite on the memory store.
library;

import 'entity_suite.dart';
import 'support/cache_harness.dart';

void main() {
  entitySuite('the memory store', MemoryHarness.new);
}
