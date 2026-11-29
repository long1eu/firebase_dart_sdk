// The shape of the public API: the typed result, `data` on every stream event, the emulator
// constructor, the public constructor without test seams, `isClosed` and the named `abortTrigger`.
@TestOn('vm')
library;

import 'dart:async';

import 'package:cloud_functions_dart/cloud_functions_dart.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';

FirebaseFunctions _on(FakeServer server) {
  final FirebaseFunctions functions = FirebaseFunctions.test(
    testApp(),
    httpClient: server,
  );
  addTearDown(functions.close);
  return functions;
}

Matcher _internal() => isA<FirebaseFunctionsException>()
    .having((FirebaseFunctionsException e) => e.code, 'code', 'internal')
    .having(
      (FirebaseFunctionsException e) => e.message,
      'message',
      'The result is not of the type the call asked for.',
    );

void main() {
  group('call<T>', () {
    test('returns the data as T', () async {
      final FirebaseFunctions functions = _on(
        FakeServer(answer: ScriptedAnswer.result(<String, Object?>{'a': 1})),
      );
      final HttpsCallableResult<Map<String, Object?>> result = await functions
          .httpsCallable('f')
          .call<Map<String, Object?>>();
      expect(result.data, <String, Object?>{'a': 1});
    });

    test('without T the data is dynamic', () async {
      final FirebaseFunctions functions = _on(
        FakeServer(answer: ScriptedAnswer.result('text')),
      );
      final HttpsCallableResult<dynamic> result = await functions
          .httpsCallable('f')
          .call();
      expect(result.data, 'text');
    });

    test('a result of another type is an internal error', () async {
      final FirebaseFunctions functions = _on(
        FakeServer(answer: ScriptedAnswer.result('text')),
      );
      await expectLater(
        functions.httpsCallable('f').call<int>(),
        throwsA(_internal()),
      );
    });

    test('null is not a non-nullable T, and is an Object?', () async {
      final FirebaseFunctions functions = _on(
        FakeServer(answer: ScriptedAnswer.result(null)),
      );
      await expectLater(
        functions.httpsCallable('f').call<String>(),
        throwsA(_internal()),
      );
      final HttpsCallableResult<String?> result = await functions
          .httpsCallable('f')
          .call<String?>();
      expect(result.data, isNull);
    });
  });

  test('every stream event has data on the sealed base', () async {
    final FirebaseFunctions functions = _on(
      FakeServer(
        answer: ScriptedAnswer.sse(sseMessage('chunk') + sseResult('done')),
      ),
    );
    final List<CallableStreamEvent> events = await functions
        .httpsCallable('f')
        .stream()
        .toList();
    expect(events.map((CallableStreamEvent e) => e.data), <Object?>[
      'chunk',
      'done',
    ]);
    expect(events.first, isA<CallableMessage>());
    expect(events.last, isA<CallableResult>());
  });

  test('abortTrigger is named on call and stream', () async {
    final FirebaseFunctions functions = _on(FakeServer());
    final Completer<void> abort = Completer<void>()..complete();
    await expectLater(
      functions.httpsCallable('f').call(abortTrigger: abort.future),
      throwsA(
        isA<FirebaseFunctionsException>().having(
          (FirebaseFunctionsException e) => e.code,
          'code',
          'cancelled',
        ),
      ),
    );
    await expectLater(
      functions.httpsCallable('f').stream(abortTrigger: abort.future),
      emitsError(isA<FirebaseFunctionsException>()),
    );
  });

  group('FirebaseFunctions.emulator', () {
    test('calls go to the emulator, and the address reads back', () async {
      final FirebaseFunctions functions = FirebaseFunctions.emulator(
        testApp(),
        host: '127.0.0.1',
        port: 9501,
        httpClient: FakeServer(),
      );
      addTearDown(functions.close);
      expect(functions.emulatorAddress, (host: '127.0.0.1', port: 9501));
      expect(
        functions.httpsCallable('f').url,
        Uri.parse('http://127.0.0.1:9501/$demoProjectId/us-central1/f'),
      );
      expect(functions.customDomain, isNull);
    });

    test('the defaults are 127.0.0.1:5001', () {
      final FirebaseFunctions functions = FirebaseFunctions.emulator(
        testApp(),
        httpClient: FakeServer(),
      );
      addTearDown(functions.close);
      expect(functions.emulatorAddress, (host: '127.0.0.1', port: 5001));
    });

    test('a bad host or port is an ArgumentError', () {
      for (final (String, int) refused in <(String, int)>[
        ('foo.cloudfunctions.net', 443),
        ('http://localhost', 5001),
        ('localhost', 0),
        ('localhost', 65536),
        ('', 5001),
      ]) {
        expect(
          () => FirebaseFunctions.emulator(
            testApp(),
            host: refused.$1,
            port: refused.$2,
            httpClient: FakeServer(),
          ),
          throwsArgumentError,
          reason: '$refused',
        );
      }
    });

    test('the main constructor has no emulator', () {
      final FirebaseFunctions functions = FirebaseFunctions(
        testApp(),
        httpClient: FakeServer(),
      );
      addTearDown(functions.close);
      expect(functions.emulatorAddress, isNull);
    });
  });

  test('isClosed, and a use after close is a StateError', () async {
    final FirebaseFunctions functions = FirebaseFunctions(
      testApp(),
      httpClient: FakeServer(),
    );
    final HttpsCallable callable = functions.httpsCallable('f');
    expect(functions.isClosed, isFalse);
    final Future<void> closing = functions.close();
    expect(functions.isClosed, isTrue);
    expect(identical(functions.close(), closing), isTrue);
    await closing;
    expect(() => functions.httpsCallable('f'), throwsStateError);
    expect(callable.call, throwsStateError);
    expect(callable.stream, throwsStateError);
  });
}
