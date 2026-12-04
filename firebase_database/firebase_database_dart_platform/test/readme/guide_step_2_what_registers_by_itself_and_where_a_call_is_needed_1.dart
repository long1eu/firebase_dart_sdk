// GENERATED from the docs by test/readme_snippets_test.dart. Do not edit: change the
// document and regenerate (see that file).
//
// This file is only analyzed, never run.

// ignore_for_file: type=lint, unused_local_variable, unused_import
// ignore_for_file: unused_element

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:firebase_database_dart_platform/firebase_database_dart_platform.dart';
import 'package:flutter/widgets.dart';

import 'package:firebase_core/firebase_core.dart' as ctx show FirebaseOptions;

/// Stands for the firebase_options.dart that `flutterfire configure` generates.
class DefaultFirebaseOptions {
  static ctx.FirebaseOptions get currentPlatform => throw UnimplementedError();
}

// ../../docs/guides/database_flutter.md#step-2-what-registers-by-itself-and-where-a-call-is-needed/1
Future<void> guide_step_2_what_registers_by_itself_and_where_a_call_is_needed_1() async {
  Future<void> main() async {
    WidgetsFlutterBinding.ensureInitialized();
    FirebaseDatabaseDart.use(); // not needed on Linux, Windows and macOS
    await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
    await FirebaseDatabase.instance.ref('notes/today').set('Hello');
  }
}
