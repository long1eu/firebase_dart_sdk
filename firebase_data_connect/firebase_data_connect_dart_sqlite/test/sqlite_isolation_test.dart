// The isolation suite and the interleaving sweep of the client's cache, on real SQLite files:
// the same tests firebase_data_connect_dart runs on its memory store.
library;

import '../../firebase_data_connect_dart/test/cache/isolation_suite.dart';
import '../../firebase_data_connect_dart/test/cache/isolation_sweep.dart';
import 'support/sqlite_harness.dart';

void main() {
  isolationSuite('SQLite files', SqliteHarness.new);
  isolationSweep('SQLite files', SqliteHarness.new);
}
