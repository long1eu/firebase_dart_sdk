// A Flutter program that uses the official cloud_functions API, with
// cloud_functions_dart making the calls underneath.
//
// On Linux and Windows the FirebaseFunctionsDart.use() call is optional:
// Flutter registers the package before main() runs. On the other platforms it
// replaces the official implementation. Run it against the Functions emulator
// with the fixture functions of this repository
// (tool/start_functions_emulator.sh 5001, project demo-functions).

import 'package:cloud_functions/cloud_functions.dart';
import 'package:cloud_functions_dart_platform/cloud_functions_dart_platform.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/widgets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  FirebaseFunctionsDart.use();
  await Firebase.initializeApp(
    // Use your own options (flutterfire configure) for a real project.
    options: const FirebaseOptions(
      apiKey: 'demo-api-key',
      appId: '1:1:web:1',
      messagingSenderId: '1',
      projectId: 'demo-functions',
    ),
  );
  final FirebaseFunctions functions = FirebaseFunctions.instance
    ..useFunctionsEmulator('127.0.0.1', 5001);

  final HttpsCallableResult<Object?> echoed = await functions
      .httpsCallable('echo')
      .call(<String, Object?>{'hello': 'world'});
  debugPrint('echo: ${echoed.data}');

  await for (final StreamResponse<Object?, Object?> event
      in functions.httpsCallable('stream').stream<Object?, Object?>()) {
    switch (event) {
      case Chunk<Object?, Object?>(:final Object? partialData):
        debugPrint('chunk: $partialData');
      case Result<Object?, Object?>(:final HttpsCallableResult<Object?> result):
        debugPrint('result: ${result.data}');
    }
  }

  try {
    await functions.httpsCallable('fail').call(<String, Object?>{
      'code': 'permission-denied',
    });
  } on FirebaseFunctionsException catch (e) {
    debugPrint('fail: ${e.code} ${e.message} ${e.details}');
  }
}
