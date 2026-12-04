// GENERATED from the docs by test/readme_snippets_test.dart. Do not edit: change the
// document and regenerate (see that file).
//
// This file is only analyzed, never run.

// ignore_for_file: type=lint, unused_local_variable, unused_import
// ignore_for_file: unused_element

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:firebase_database_dart_platform/firebase_database_dart_platform.dart';

// ../../docs/guides/database_flutter.md#testing-an-app-on-the-adapter/1
Future<void> guide_testing_an_app_on_the_adapter_1() async {
  FirebaseDatabase.instance.useDatabaseEmulator('127.0.0.1', 9100);
}
