// The debug token in a server's answer: a 200 token that holds it is refused, and an echo in the
// error message is redacted even when invisible characters split it.
import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';
import 'support/rig.dart';

/// Ends [call] in fake time and returns what it threw.
FirebaseAppCheckException _failureOf(FakeAsync async, Future<Object?> call) {
  Object? error;
  bool done = false;
  unawaited(
    call.then<void>(
      (Object? _) => done = true,
      onError: (Object e) {
        error = e;
        done = true;
      },
    ),
  );
  async.flushMicrotasks();
  expect(done, isTrue, reason: 'the call did not end');
  expect(error, isA<FirebaseAppCheckException>());
  return error! as FirebaseAppCheckException;
}

/// The failure of a first `getToken` answered by [step].
FirebaseAppCheckException _failureFor(ScriptStep step) {
  late FirebaseAppCheckException failure;
  fakeAsync((FakeAsync async) {
    final AppCheckRig rig = AppCheckRig.debug(
      fakeTime: async,
      useStore: false,
      autoRefresh: false,
      script: <ScriptStep>[step],
    );
    failure = _failureOf(async, rig.appCheck.getToken());
    rig.tearDownInFake(async);
  });
  return failure;
}

/// [fakeDebugToken] with [separator] after its eighth character.
String _split(String separator) =>
    '${fakeDebugToken.substring(0, 8)}$separator${fakeDebugToken.substring(8)}';

void main() {
  group('a 200 whose token holds the debug token is fetch-parse-error', () {
    for (final String token in <String>[
      'x$fakeDebugToken',
      fakeDebugToken.toUpperCase(),
      'x${fakeDebugToken.toUpperCase()}y',
    ]) {
      test('token of ${token.length} characters', () {
        final FirebaseAppCheckException failure = _failureFor(
          ScriptStep.token(token),
        );

        expect(failure.code, 'fetch-parse-error');
        expect(
          failure.message,
          'The App Check server answered with an invalid token.',
        );
        expect(failure.toString().toLowerCase(), isNot(contains('deb00000')));
      });
    }
  });

  group('an echo split by an invisible character is redacted', () {
    for (final (String name, int rune) in <(String, int)>[
      ('U+FE0F', 0xfe0f),
      ('U+034F', 0x034f),
      ('U+180B', 0x180b),
      ('U+E0020', 0xe0020),
    ]) {
      test(name, () {
        final String echoed = _split(String.fromCharCode(rune));
        final FirebaseAppCheckException failure = _failureFor(
          ScriptStep.respond(
            403,
            body: jsonEncode(<String, Object>{
              'error': <String, Object>{
                'code': 403,
                'status': 'PERMISSION_DENIED',
                'message': 'Debug token $echoed is not registered.',
              },
            }),
          ),
        );

        expect(failure.code, 'fetch-status-error');
        expect(failure.serverStatus, 'PERMISSION_DENIED');
        expect(
          failure.serverMessage,
          'Debug token <redacted> is not registered.',
        );
        expect(failure.serverMessage, isNot(contains('deb00000')));
        expect(failure.serverMessage, isNot(contains('dead')));
      });
    }
  });
}
