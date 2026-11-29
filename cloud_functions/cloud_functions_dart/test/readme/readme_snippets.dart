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

// README.md:53
Future<void> functionsReadmeLine53() async {
  final FirebaseApp app = FirebaseApp.withOptions(
    const FirebaseOptions(
      apiKey: '<the API key of the app>',
      appId: '1:1234567890:web:0123456789abcdef',
      projectId: 'my-project',
    ),
  );
  final FirebaseFunctions functions = FirebaseFunctions(app);
}

// README.md:88
Future<void> functionsReadmeLine88() async {
  final FirebaseFunctions emulated = FirebaseFunctions.emulator(app, host: '127.0.0.1', port: 5001);
}

// README.md:102
Future<void> functionsReadmeLine102() async {
  final HttpsCallable echo = functions.httpsCallable('echo');
  final HttpsCallableResult<Map<String, Object?>> result = await echo.call<Map<String, Object?>>(
    data: <String, Object?>{
      'hello': 'world',
      'numbers': <int>[1, 2, 3],
    },
  );
  print(result.data);
}

// README.md:121
Future<void> functionsReadmeLine121() async {
  final HttpsCallable slow = functions.httpsCallable(
    'report',
    options: const HttpsCallableOptions(timeout: Duration(minutes: 5)),
  );
  print('${slow.url} ${slow.timeout}');
}

// README.md:158
Future<void> functionsReadmeLine158() async {
  try {
    await functions.httpsCallable('fail').call(data: <String, Object?>{'code': 'aborted'});
  } on FirebaseFunctionsException catch (error) {
    print('${error.code}: ${error.message} (${error.httpStatus}) ${error.details}');
  }
}

// README.md:194
Future<void> functionsReadmeLine194() async {
  final Completer<void> cancel = Completer<void>();
  final Future<HttpsCallableResult<Object?>> pending = functions
      .httpsCallable('slow')
      .call<Object?>(abortTrigger: cancel.future);
  cancel.complete();
  try {
    await pending;
  } on FirebaseFunctionsException catch (error) {
    print(error.code); // cancelled
  }
}

// README.md:225
Future<void> functionsReadmeLine225() async {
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

// ../../docs/guides/functions.md:54
Future<void> functionsGuideLine54() async {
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

// ../../docs/guides/functions.md:86
Future<void> functionsGuideLine86() async {
  final HttpsCallable echo = functions.httpsCallable('echo');
  final HttpsCallableResult<Map<String, Object?>> result = await echo.call<Map<String, Object?>>(
    data: <String, Object?>{'name': 'Ada'},
  );
  print(result.data);
}

// ../../docs/guides/functions.md:102
Future<void> functionsGuideLine102() async {
  final HttpsCallable report = functions.httpsCallable(
    'report',
    options: const HttpsCallableOptions(
      timeout: Duration(minutes: 5),
      limitedUseAppCheckTokens: true,
    ),
  );
  print(report.timeout);
}

// ../../docs/guides/functions.md:127
Future<void> functionsGuideLine127() async {
  final HttpsCallableResult<Map<String, Object?>> result = await functions
      .httpsCallable('profile')
      .call<Map<String, Object?>>();
  final Map<String, Object?> profile = result.data;
  final int visits = (profile['visits']! as num).toInt();
  print('${profile['name']} visited $visits times');
}

// ../../docs/guides/functions.md:148
Future<void> functionsGuideLine148() async {
  try {
    await functions.httpsCallable('createItem').call(data: <String, Object?>{'id': 7});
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

// ../../docs/guides/functions.md:203
Future<void> functionsGuideLine203() async {
  final Completer<void> cancel = Completer<void>();
  final Future<HttpsCallableResult<Object?>> pending = functions
      .httpsCallable('slow')
      .call<Object?>(abortTrigger: cancel.future);
  Timer(const Duration(seconds: 2), cancel.complete);
  try {
    await pending;
  } on FirebaseFunctionsException catch (error) {
    print(error.code); // cancelled
  }
}

// ../../docs/guides/functions.md:228
Future<void> functionsGuideLine228() async {
  final Stream<CallableStreamEvent> events = functions
      .httpsCallable('summarize')
      .stream(data: <String, Object?>{'text': 'long text'});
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

// ../../docs/guides/functions.md:273
Future<void> functionsGuideLine273() async {
  final ({String host, int port})? address = FirebaseFunctions.emulatorFromEnvironment;
  final FirebaseFunctions emulated = address == null
      ? FirebaseFunctions.emulator(app)
      : FirebaseFunctions.emulator(app, host: address.host, port: address.port);
}

// ../../docs/guides/functions.md:300
Future<void> functionsGuideLine300() async {
  final FirebaseUserAuth auth = await FirebaseUserAuth.forApp(app);
  await auth.signInWithEmailAndPassword(
    email: 'user@example.com',
    password: 'a password',
  );
  final HttpsCallableResult<Object?> result = await functions.httpsCallable('whoami').call<Object?>();
  print(result.data);
}
