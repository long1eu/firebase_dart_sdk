// Compiled (not run) by web_compile_test.dart.

import 'package:firebase_ai_dart/firebase_ai_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';

Future<void> main() async {
  final FirebaseApp app = FirebaseApp.withOptions(
    const FirebaseOptions(
      apiKey: 'AIzaSyDummyKeyForCompileOnly000000000000',
      appId: '1:123:web:abc',
      projectId: 'demo-test',
    ),
  );
  final FirebaseAI ai = FirebaseAI.googleAI(app: app);
  final GenerativeModel model = ai.generativeModel(model: 'gemini-test');
  final GenerateContentResponse response = await model.generateContent(
    <Content>[Content.text('Hello')],
  );
  // ignore: avoid_print
  print(<Object?>[response.text, response.usageMetadata?.totalTokenCount]);
  await ai.close();
}
