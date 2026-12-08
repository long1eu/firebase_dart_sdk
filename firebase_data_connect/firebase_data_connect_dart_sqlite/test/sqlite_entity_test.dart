// The entity suite of the client's cache, on real SQLite files: the same tests
// firebase_data_connect_dart runs on its memory store.
library;

import '../../firebase_data_connect_dart/test/cache/entity_suite.dart';
import 'support/sqlite_harness.dart';

void main() {
  entitySuite('SQLite files', SqliteHarness.new);
}
