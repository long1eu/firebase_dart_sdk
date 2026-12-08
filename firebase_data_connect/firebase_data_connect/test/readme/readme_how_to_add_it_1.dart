// GENERATED from the docs by test/readme_snippets_test.dart. Do not edit: change the
// document and regenerate (see that file).
//
// This file is only analyzed, never run.

// ignore_for_file: type=lint, unused_local_variable, unused_import
// ignore_for_file: unused_element

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_data_connect/firebase_data_connect.dart';
import 'package:flutter/widgets.dart';

import 'package:firebase_core/firebase_core.dart' as ctx show FirebaseOptions;

/// Stands for the firebase_options.dart that `flutterfire configure` generates.
class DefaultFirebaseOptions {
  static ctx.FirebaseOptions get currentPlatform => throw UnimplementedError();
}

// README.md#how-to-add-it/1
Future<void> readme_how_to_add_it_1() async {
  Future<void> main() async {
    WidgetsFlutterBinding.ensureInitialized();
    await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
    // The generated connector calls FirebaseDataConnect.instanceFor like this, with the FlutterFire app.
    final FirebaseDataConnect dataConnect = FirebaseDataConnect.instanceFor(
      connectorConfig: ConnectorConfig('us-central1', 'my-connector', 'my-service'),
      sdkType: CallerSDKType.generated,
    );
    dataConnect.useDataConnectEmulator('127.0.0.1', 9399); // for the emulator only
  }
}
