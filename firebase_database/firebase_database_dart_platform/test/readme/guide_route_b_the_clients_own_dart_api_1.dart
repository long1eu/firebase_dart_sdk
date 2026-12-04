// GENERATED from the docs by test/readme_snippets_test.dart. Do not edit: change the
// document and regenerate (see that file).
//
// This file is only analyzed, never run.

// ignore_for_file: type=lint, unused_local_variable, unused_import
// ignore_for_file: unused_element

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_database_dart/firebase_database_dart.dart';

// ../../docs/guides/database_flutter.md#route-b-the-clients-own-dart-api/1
Future<void> guide_route_b_the_clients_own_dart_api_1() async {
  final FirebaseApp app = FirebaseApp.withOptions(
    const FirebaseOptions(
      apiKey: '<the apiKey of your options>',
      appId: '<the appId>',
      projectId: '<the projectId>',
    ),
  );
  final FirebaseDatabase database = FirebaseDatabase.emulator(app, host: '127.0.0.1', port: 9100);
}
