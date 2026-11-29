/// The client in a browser (dart2js and dart2wasm) against the Functions emulator that
/// tool/test_browser_functions.sh starts; the port comes from test/browser/emulator_port.txt.
@TestOn('browser')
@Tags(<String>['browser'])
library;

import 'dart:async';

import 'package:cloud_functions_dart/cloud_functions_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

import 'emulator_port.dart';

/// True on dart2js, where an `int` is a JavaScript number and cannot hold 2^63 - 1.
const bool _jsNumbers = identical(0, 0.0);

void main() {
  late FirebaseApp app;
  late FirebaseFunctions functions;

  setUpAll(loadEmulatorPort);

  setUp(() {
    app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: 'fake-api-key',
        appId: '1:123:web:abc',
        projectId: 'demo-functions',
      ),
      name: 'functions-web-${DateTime.now().microsecondsSinceEpoch}',
    );
    functions = FirebaseFunctions.emulator(
      app,
      host: emulatorHostName,
      port: emulatorPort,
    );
  });

  tearDown(() async {
    await functions.close();
    await app.delete();
  });

  test('a unary call echoes its data', () async {
    final Map<String, Object?> data = <String, Object?>{
      'text': 'héllo \u{1F600}',
      'n': 42,
      'fraction': 1.5,
      'list': <Object?>[true, null, 'x'],
    };
    final HttpsCallableResult result = await functions
        .httpsCallable('echo')
        .call(data: data);
    expect(result.data, data);
  });

  test('an error code of the function reaches the caller', () async {
    await expectLater(
      functions
          .httpsCallable('fail')
          .call(
            data: <String, Object?>{
              'code': 'permission-denied',
              'message': 'not for you',
              'details': <String, Object?>{'why': 'test'},
            },
          ),
      throwsA(
        isA<FirebaseFunctionsException>()
            .having((e) => e.code, 'code', 'permission-denied')
            .having((e) => e.message, 'message', 'not for you')
            .having((e) => e.details, 'details', <String, Object?>{
              'why': 'test',
            }),
      ),
    );
  });

  // The emulator answers an unknown function with a 404 that has no CORS headers, so the browser
  // reports it as a network failure: `unavailable`, as the client's message says. On the VM the
  // same call is `not-found` (test/integration/emulator_test.dart).
  test(
    'an unknown function is unavailable in a browser (no CORS on the 404)',
    () async {
      await expectLater(
        functions.httpsCallable('doesNotExist').call(),
        throwsA(
          isA<FirebaseFunctionsException>()
              .having((e) => e.code, 'code', 'unavailable')
              .having(
                (e) => e.message,
                'message',
                endsWith(
                  'On the web this is also how a response without CORS '
                  'headers appears.',
                ),
              ),
        ),
      );
    },
  );

  test('a stream delivers its chunks while it is still open', () async {
    final Stopwatch watch = Stopwatch()..start();
    final List<String> seen = <String>[];
    final List<Duration> times = <Duration>[];
    await functions
        .httpsCallable(
          'streamHb',
          options: const HttpsCallableOptions(timeout: Duration(seconds: 5)),
        )
        .stream()
        .forEach((CallableStreamEvent event) {
          seen.add(switch (event) {
            CallableMessage(:final Object? data) => 'message:$data',
            CallableResult(:final Object? data) => 'result:$data',
          });
          times.add(watch.elapsed);
        });
    expect(seen, <String>['message:first', 'message:late', 'result:end']);
    // The first chunk is not held back until the end of the 7 s the function waits.
    expect(times[0], lessThan(const Duration(seconds: 4)));
    expect(times[1] - times[0], greaterThan(const Duration(seconds: 5)));
  });

  test('an abort during a stream ends it with cancelled', () async {
    final Completer<void> abort = Completer<void>();
    final List<Object?> seen = <Object?>[];
    final Future<void> done = functions
        .httpsCallable('streamSlow')
        .stream(data: null, abortTrigger: abort.future)
        .forEach((CallableStreamEvent event) {
          seen.add((event as CallableMessage).data);
          abort.complete();
        });
    await expectLater(
      done,
      throwsA(
        isA<FirebaseFunctionsException>()
            .having((e) => e.code, 'code', 'cancelled')
            .having((e) => e.message, 'message', 'The call was cancelled.')
            .having((e) => e.httpStatus, 'httpStatus', isNull),
      ),
    );
    expect(seen, <Object?>['a']);
  });

  test(
    'a 64-bit wrapper: internal on dart2js, the exact int on dart2wasm',
    () async {
      final Future<HttpsCallableResult> call = functions
          .httpsCallable('wrappedInt64')
          .call();
      if (_jsNumbers) {
        await expectLater(
          call,
          throwsA(
            isA<FirebaseFunctionsException>()
                .having((e) => e.code, 'code', 'internal')
                .having(
                  (e) => e.message,
                  'message',
                  'Response contains an invalid value.',
                )
                .having((e) => e.httpStatus, 'httpStatus', 200),
          ),
        );
      } else {
        final Map<String, Object?> data =
            (await call).data! as Map<String, Object?>;
        expect(data['v'], int.parse('9223372036854775807'));
      }
    },
  );

  test('a wrapper with an unknown @type is kept', () async {
    final HttpsCallableResult result = await functions
        .httpsCallable('wrappedUnknownType')
        .call();
    expect(result.data, <String, Object?>{
      'other': <String, Object?>{'@type': 'x', 'value': '1'},
    });
  });
}
