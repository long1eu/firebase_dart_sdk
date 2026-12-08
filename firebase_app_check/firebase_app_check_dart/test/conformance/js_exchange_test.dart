// The exchange cases of the JS SDK's `packages/app-check/src/client.test.ts` (lines 38-202 at
// a086865), each run through the debug exchange and keeping the JS case's name. The JS file has
// no debug-exchange case of its own. Its reCAPTCHA Enterprise request-shape case is in
// recaptcha_provider_test.dart ("the request"); its reCAPTCHA v3 case has no counterpart here
// (there is no v3 provider yet), and request_shape_test.dart covers the debug request.
//
// The JS messages carry the original error text (`originalErrorMessage`); this package's messages
// are fixed texts (App Check specification v3, 5.9), so the cases check the code and the fixed
// text instead.
import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import '../support/fakes.dart';
import '../support/rig.dart';

/// The exception [call] throws; fails the test when it completes or throws anything else.
Future<FirebaseAppCheckException> _failureOf(Future<Object?> call) async {
  try {
    await call;
  } on FirebaseAppCheckException catch (error) {
    return error;
  }
  fail('expected a FirebaseAppCheckException');
}

AppCheckRig _rig(List<ScriptStep> steps) {
  final AppCheckRig rig = AppCheckRig.debug(script: steps, useStore: false);
  addTearDown(rig.tearDown);
  return rig;
}

void main() {
  group('client', () {
    // Departure from the JS case: it answers ttl '3.600s' and expects a lifetime of 3600 ms.
    // Specification 5.4.4 refuses a ttl under 60 s (a shorter lifetime would make every request
    // an exchange), so the same answer is a fetch-parse-error here.
    test('returns a AppCheck token', () async {
      final AppCheckRig rig = _rig(<ScriptStep>[
        ScriptStep.token('fake-appcheck-token', ttl: '3.600s'),
      ]);

      final FirebaseAppCheckException error = await _failureOf(
        rig.appCheck.getToken(),
      );

      expect(error.code, 'fetch-parse-error');
      expect(
        error.message,
        'The App Check server answered with an invalid ttl.',
      );
    });

    // The JS case's answer with a ttl this package accepts: the token, and an expiry counted
    // from the send time.
    test('returns a AppCheck token (ttl 3600s)', () async {
      final AppCheckRig rig = _rig(<ScriptStep>[
        ScriptStep.token('fake-appcheck-token', ttl: '3600s'),
      ]);

      final AppCheckToken token = await rig.appCheck.getToken();

      expect(token.token, 'fake-appcheck-token');
      expect(
        token.expireTime,
        fakeWallStart.add(const Duration(seconds: 3600)),
      );
    });

    test('throws when there is a network error', () async {
      final AppCheckRig rig = _rig(<ScriptStep>[
        ScriptStep.fail(http.ClientException('Network request failed')),
      ]);

      final FirebaseAppCheckException error = await _failureOf(
        rig.appCheck.getToken(),
      );

      expect(error, isA<FirebaseException>());
      expect(error.code, 'fetch-network-error');
      expect(
        error.message,
        'The App Check token request could not reach the server.',
      );
      // JS keeps 'Network request failed' as originalErrorMessage; this package keeps nothing.
      expect('$error', isNot(contains('Network request failed')));
      expect(error.cause, isNull);
    });

    test('throws when response status is not 200', () async {
      final AppCheckRig rig = _rig(<ScriptStep>[ScriptStep.respond(500)]);

      final FirebaseAppCheckException error = await _failureOf(
        rig.appCheck.getToken(),
      );

      expect(error, isA<FirebaseException>());
      expect(error.code, 'fetch-status-error');
      expect(error.message, 'The App Check server refused the token request.');
      expect(error.httpStatus, 500);
    });

    test('throws if the response body is not json', () async {
      final AppCheckRig rig = _rig(<ScriptStep>[
        ScriptStep.respond(200, body: 'invalid JSON string'),
      ]);

      final FirebaseAppCheckException error = await _failureOf(
        rig.appCheck.getToken(),
      );

      expect(error, isA<FirebaseException>());
      expect(error.code, 'fetch-parse-error');
      expect(
        error.message,
        'The App Check server answered with a body that is not JSON.',
      );
    });

    test('throws if timeToLive field is not a number', () async {
      final AppCheckRig rig = _rig(<ScriptStep>[
        ScriptStep.token('fake-appcheck-token', ttl: 'NAN'),
      ]);

      final FirebaseAppCheckException error = await _failureOf(
        rig.appCheck.getToken(),
      );

      expect(error, isA<FirebaseException>());
      expect(error.code, 'fetch-parse-error');
      expect(
        error.message,
        'The App Check server answered with an invalid ttl.',
      );
      // JS quotes the raw ttl in its message; this package does not.
      expect('$error', isNot(contains('NAN')));
    });
  });
}
