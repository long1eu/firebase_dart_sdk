// Three ways to end a call early: a `timeout` that replaces the model's
// `requestTimeout` for one call, an `abortTrigger` that ends a call returning a
// future when that future completes, and cancelling a stream's subscription.
// An abort stops this program's work only; the service may still finish the
// request and bill it.
//
//     read -rs FIREBASE_API_KEY && export FIREBASE_API_KEY   # paste the key
//     dart run example/cancel.dart --app-id <id> \
//         --project-id <project> --model <model>

import 'dart:async';
import 'dart:io';

import 'package:firebase_ai_dart/firebase_ai_dart.dart';

import 'common.dart';

Future<void> main(List<String> arguments) async {
  final ExampleSetup setup = exampleSetup(arguments);
  try {
    final GenerativeModel model = setup.generativeModel();
    final List<Content> prompt = <Content>[
      Content.text('Write a long essay about the history of the telegraph.'),
    ];

    // 1. A deadline: the call fails with deadline-exceeded when it runs out.
    try {
      await model.generateContent(
        prompt,
        timeout: const Duration(milliseconds: 50),
      );
    } on FirebaseAIException catch (e) {
      print('timeout: ${e.code}, local failure: ${e.httpStatus == null}');
    }

    // 2. An abort trigger: stop a call after 100 ms.
    try {
      await model.generateContent(
        prompt,
        abortTrigger: Future<void>.delayed(const Duration(milliseconds: 100)),
      );
    } on FirebaseAIException catch (e) {
      print('abortTrigger: ${e.code}');
    }

    // 3. A stream: leaving the loop cancels the subscription, which aborts the
    // request. A cancel is not an error.
    await for (final GenerateContentResponse chunk
        in model.generateContentStream(prompt)) {
      stdout.write(chunk.text ?? '');
      break;
    }
    print('\nstream cancelled after the first chunk');
  } finally {
    await setup.close();
  }
}
