// Compiled (not run) by web_compile_test.dart.

import 'package:cloud_functions_dart/cloud_functions_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';

Future<void> main() async {
  final FirebaseApp app = FirebaseApp.withOptions(
    const FirebaseOptions(
      apiKey: 'AIzaSyDummyKeyForCompileOnly000000000000',
      appId: '1:123:web:abc',
      projectId: 'demo-test',
    ),
  );
  final FirebaseFunctions functions = FirebaseFunctions.test(
    app,
    region: 'europe-west1',
    timeout: const Duration(seconds: 30),
  );
  final HttpsCallable callable = functions.httpsCallable(
    'echo',
    options: const HttpsCallableOptions(limitedUseAppCheckTokens: true),
  );
  final HttpsCallableResult result = await callable.call(
    data: <String, Object?>{'hello': 'world'},
  );
  // ignore: avoid_print
  print(<Object?>[
    result.data,
    await functions.httpsCallable('stream').stream().toList(),
    functions
        .httpsCallableFromUrl(Uri.parse('https://example.com/fn'))
        .stream()
        .listen((CallableStreamEvent event) {
          if (event is CallableMessage) {
            // ignore: avoid_print
            print(event.data);
          }
        }),
  ]);
  await functions.close();
}
