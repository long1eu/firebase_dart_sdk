// GENERATED from the docs by test/readme_snippets_test.dart. Do not edit: change the
// document and regenerate (see that file).
//
// This file is only analyzed, never run.

// ignore_for_file: type=lint, unused_local_variable, unused_import
// ignore_for_file: unused_element

import 'package:firebase_auth_dart_platform/firebase_auth_dart_platform.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_data_connect/firebase_data_connect_dart_setup.dart';

// README.md#the-signed-in-user/1
Future<void> readme_the_signed_in_user_1() async {
  FirebaseDataConnectDart.use(
    tokenProviderFor: (FirebaseApp app) => FirebaseAuthDart.userAuthFor(app),
  );
}
