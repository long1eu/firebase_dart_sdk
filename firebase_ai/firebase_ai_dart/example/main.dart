// Asks a Gemini model one question through Firebase AI Logic and prints the
// answer.
//
// There is no emulator for AI Logic; pass your own project. The call is billed
// to it:
//
//     read -rs FIREBASE_API_KEY && export FIREBASE_API_KEY   # paste the key
//     dart run example/main.dart <app id> <project id> <model name>
//
// The API key comes from FIREBASE_API_KEY, never from the command line, where
// it would show in the process list and the shell history.

import 'dart:io';

import 'package:firebase_ai_dart/firebase_ai_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';

Future<void> main(List<String> arguments) async {
  final String? apiKey = Platform.environment['FIREBASE_API_KEY'];
  if (arguments.length != 3 || apiKey == null || apiKey.isEmpty) {
    stderr.writeln(
      'Set FIREBASE_API_KEY, then run: dart run example/main.dart '
      '<app id> <project id> <model name>',
    );
    exit(64);
  }
  final FirebaseApp app = FirebaseApp.withOptions(
    FirebaseOptions(
      apiKey: apiKey,
      appId: arguments[0],
      projectId: arguments[1],
    ),
  );
  final FirebaseAI ai = FirebaseAI.googleAI(app: app);
  try {
    final GenerativeModel model = ai.generativeModel(model: arguments[2]);
    final GenerateContentResponse response = await model.generateContent(
      <Content>[Content.text('Write a haiku about Dart.')],
    );
    print(response.text);
  } on FirebaseAIException catch (e) {
    print('Failed: ${e.code}: ${e.message}');
  } finally {
    await ai.close();
    await app.delete();
  }
}
