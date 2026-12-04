// GENERATED from the README files by test/readme_snippets_test.dart. Do not edit: change the
// README and regenerate (see that file).
//
// This file is only analyzed, never run.

// ignore_for_file: type=lint, unused_local_variable, unused_import, unnecessary_import
// ignore_for_file: unused_element

import 'dart:async';
import 'package:cloud_functions_dart/cloud_functions_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';

late FirebaseApp app;
late FirebaseFunctions functions;

// README.md#create-an-instance/1
Future<void> functionsReadme_create_an_instance_1() async {
  final FirebaseApp app = FirebaseApp.withOptions(
    const FirebaseOptions(
      apiKey: '<the API key of the app>',
      appId: '1:1234567890:web:0123456789abcdef',
      projectId: 'my-project',
    ),
  );
  final FirebaseFunctions functions = FirebaseFunctions(app);
}

// README.md#the-emulator/1
Future<void> functionsReadme_the_emulator_1() async {
  final FirebaseFunctions emulated = FirebaseFunctions.emulator(app, port: 5001);
}

// README.md#call/1
Future<void> functionsReadme_call_1() async {
  final HttpsCallable echo = functions.httpsCallable('echo');
  final HttpsCallableResult<Map<String, Object?>> result = await echo.call(
    <String, Object?>{
      'hello': 'world',
      'numbers': <int>[1, 2, 3],
    },
  );
  print(result.data);
}

// README.md#call/2
Future<void> functionsReadme_call_2() async {
  final HttpsCallable slow = functions.httpsCallable(
    'report',
    options: const HttpsCallableOptions(timeout: Duration(minutes: 5)),
  );
  print('${slow.url} ${slow.timeout}');
}

// README.md#errors/1
Future<void> functionsReadme_errors_1() async {
  try {
    await functions.httpsCallable('fail').call(<String, Object?>{'code': 'aborted'});
  } on FirebaseFunctionsException catch (error) {
    print('${error.code}: ${error.message} (${error.httpStatus}) ${error.details}');
  }
}

// README.md#timeouts-and-cancellation/1
Future<void> functionsReadme_timeouts_and_cancellation_1() async {
  final Completer<void> cancel = Completer<void>();
  final Future<HttpsCallableResult<Object?>> pending = functions
      .httpsCallable('slow')
      .callAbortable<Object?>(null, abortTrigger: cancel.future);
  cancel.complete();
  try {
    await pending;
  } on FirebaseFunctionsException catch (error) {
    print(error.code); // cancelled
  }
}

// README.md#streaming/1
Future<void> functionsReadme_streaming_1() async {
  final Stream<CallableStreamEvent> events = functions.httpsCallable('stream').stream();
  await for (final CallableStreamEvent event in events) {
    switch (event) {
      case CallableMessage(:final Object? data):
        print('message: $data');
      case CallableResult(:final Object? data):
        print('result: $data');
    }
  }
}

// ../../docs/guides/functions.md#set-up/1
Future<void> functionsGuide_set_up_1() async {
  final FirebaseApp app = FirebaseApp.withOptions(
    const FirebaseOptions(
      apiKey: '<the API key of the app>',
      appId: '1:1234567890:web:0123456789abcdef',
      projectId: 'my-project',
    ),
  );
  final FirebaseFunctions functions = FirebaseFunctions(
    app,
    region: 'europe-west1',
    timeout: const Duration(seconds: 30),
  );
}

// ../../docs/guides/functions.md#calling-a-function/1
Future<void> functionsGuide_calling_a_function_1() async {
  final HttpsCallable echo = functions.httpsCallable('echo');
  final HttpsCallableResult<Map<String, Object?>> result = await echo.call(
    <String, Object?>{'name': 'Ada'},
  );
  print(result.data);
}

// ../../docs/guides/functions.md#calling-a-function/2
Future<void> functionsGuide_calling_a_function_2() async {
  final HttpsCallable report = functions.httpsCallable(
    'report',
    options: const HttpsCallableOptions(
      timeout: Duration(minutes: 5),
      limitedUseAppCheckTokens: true,
    ),
  );
  print(report.timeout);
}

// ../../docs/guides/functions.md#values/1
Future<void> functionsGuide_values_1() async {
  final HttpsCallableResult<Map<String, Object?>> result = await functions
      .httpsCallable('profile')
      .call<Map<String, Object?>>();
  final Map<String, Object?> profile = result.data;
  final int visits = (profile['visits']! as num).toInt();
  print('${profile['name']} visited $visits times');
}

// ../../docs/guides/functions.md#errors/1
Future<void> functionsGuide_errors_1() async {
  try {
    await functions.httpsCallable('createItem').call(<String, Object?>{'id': 7});
  } on FirebaseFunctionsException catch (error) {
    switch (error.code) {
      case 'already-exists':
      case 'aborted':
        print('conflict (HTTP ${error.httpStatus}): ${error.message}');
      case 'unauthenticated':
        print('sign in first');
      case 'unavailable' || 'deadline-exceeded':
        print('try again later');
      default:
        print('${error.code}: ${error.message}; details: ${error.details}');
    }
  }
}

// ../../docs/guides/functions.md#timeouts-and-cancellation/1
Future<void> functionsGuide_timeouts_and_cancellation_1() async {
  final Completer<void> cancel = Completer<void>();
  final Future<HttpsCallableResult<Object?>> pending = functions
      .httpsCallable('slow')
      .callAbortable<Object?>(null, abortTrigger: cancel.future);
  Timer(const Duration(seconds: 2), cancel.complete);
  try {
    await pending;
  } on FirebaseFunctionsException catch (error) {
    print(error.code); // cancelled
  }
}

// ../../docs/guides/functions.md#streaming/1
Future<void> functionsGuide_streaming_1() async {
  final Stream<CallableStreamEvent> events = functions
      .httpsCallable('summarize')
      .stream(<String, Object?>{'text': 'long text'});
  final StreamSubscription<CallableStreamEvent> subscription = events.listen(
    (CallableStreamEvent event) {
      switch (event) {
        case CallableMessage(:final Object? data):
          print('chunk: $data');
        case CallableResult(:final Object? data):
          print('final: $data');
      }
    },
    onError: (Object error) => print('failed: $error'),
  );
  await Future<void>.delayed(const Duration(seconds: 5));
  await subscription.cancel();
}

// ../../docs/guides/functions.md#the-emulator/1
Future<void> functionsGuide_the_emulator_1() async {
  final FirebaseFunctions emulated =
      FirebaseFunctions.emulatorFromEnvironment(app) ??
      FirebaseFunctions.emulator(app, port: 5001);
}

// ../../docs/guides/functions.md#signed-in-users-and-app-check/1
Future<void> functionsGuide_signed_in_users_and_app_check_1() async {
  final FirebaseUserAuth auth = await FirebaseUserAuth.forApp(app);
  await auth.signInWithEmailAndPassword(
    email: 'user@example.com',
    password: 'a password',
  );
  final HttpsCallableResult<Object?> result = await functions.httpsCallable('whoami').call<Object?>();
  print(result.data);
}
