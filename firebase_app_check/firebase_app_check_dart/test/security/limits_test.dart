// App Check specification v3, 5.4.2, 5.4.3 and 5.11 rules 1 and 4: the caps on bodies, on a
// token and on the server origin.
import 'dart:convert';

import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

import '../support/fakes.dart';
import '../support/rig.dart';

const int _cap = 16384;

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

/// A valid token answer padded with spaces to exactly [size] bytes.
List<int> _tokenBodyOfSize(int size) {
  final String json = jsonEncode(<String, String>{
    'token': fakeAppCheckToken,
    'ttl': '3600s',
  });
  final List<int> bytes = utf8.encode(json.padRight(size));
  expect(bytes, hasLength(size));
  return bytes;
}

/// An error answer padded with spaces to exactly [size] bytes, the padding after the JSON.
List<int> _errorBodyOfSize(int size) {
  final String json = jsonEncode(<String, Object>{
    'error': <String, Object>{'status': 'RESOURCE_EXHAUSTED', 'message': 'm'},
  });
  return utf8.encode(json.padRight(size));
}

Future<AppCheckToken> _customToken(String token) async => AppCheckToken(
  token: token,
  expireTime: fakeWallStart.add(const Duration(hours: 1)),
);

void main() {
  group('oversized bodies', () {
    test('a 200 of exactly 16 KiB is read', () async {
      final AppCheckRig rig = _rig(<ScriptStep>[
        ScriptStep.bytes(200, _tokenBodyOfSize(_cap)),
      ]);

      final AppCheckToken token = await rig.appCheck.getToken();

      expect(token.token, fakeAppCheckToken);
    });

    test('a 200 of 16 KiB and one byte → fetch-parse-error', () async {
      final AppCheckRig rig = _rig(<ScriptStep>[
        ScriptStep.bytes(200, _tokenBodyOfSize(_cap + 1)),
      ]);

      final FirebaseAppCheckException error = await _failureOf(
        rig.appCheck.getToken(),
      );

      expect(error.code, 'fetch-parse-error');
      expect(
        error.message,
        'The App Check server answered with an oversized body.',
      );
    });

    test('a 1 MiB 200 → fetch-parse-error', () async {
      final AppCheckRig rig = _rig(<ScriptStep>[
        ScriptStep.bytes(200, List<int>.filled(1024 * 1024, 0x20)),
      ]);

      final FirebaseAppCheckException error = await _failureOf(
        rig.appCheck.getLimitedUseToken(),
      );

      expect(error.code, 'fetch-parse-error');
      expect(
        error.message,
        'The App Check server answered with an oversized body.',
      );
    });

    test('a 17 KiB 429 is fetch-status-error, read up to 16 KiB', () async {
      final AppCheckRig rig = _rig(<ScriptStep>[
        ScriptStep.bytes(429, _errorBodyOfSize(17 * 1024)),
      ]);

      final FirebaseAppCheckException error = await _failureOf(
        rig.appCheck.getToken(),
      );

      expect(error.code, 'fetch-status-error');
      expect(error.httpStatus, 429);
      // The JSON is cut at 16 KiB inside its padding: the kept bytes are still the object.
      expect(error.serverStatus, 'RESOURCE_EXHAUSTED');
    });

    test('a 403 whose JSON is cut at 16 KiB gives nulls', () async {
      final String message = 'x' * (_cap + 100);
      final AppCheckRig rig = _rig(<ScriptStep>[
        ScriptStep.respond(
          403,
          body: jsonEncode(<String, Object>{
            'error': <String, Object>{
              'status': 'PERMISSION_DENIED',
              'message': message,
            },
          }),
        ),
      ]);

      final FirebaseAppCheckException error = await _failureOf(
        rig.appCheck.getToken(),
      );

      expect(error.code, 'fetch-status-error');
      expect(error.httpStatus, 403);
      expect(error.serverStatus, isNull);
      expect(error.serverMessage, isNull);
    });

    test('serverMessage is at most 1 KiB of UTF-8', () async {
      // Three bytes each: 1024 / 3 = 341 whole characters fit.
      final String message = '€' * 2000;
      final AppCheckRig rig = _rig(<ScriptStep>[
        ScriptStep.respond(
          400,
          body: jsonEncode(<String, Object>{
            'error': <String, Object>{'message': message},
          }),
        ),
      ]);

      final FirebaseAppCheckException error = await _failureOf(
        rig.appCheck.getToken(),
      );

      expect(error.serverMessage, '€' * 341);
      expect(utf8.encode(error.serverMessage!).length, lessThanOrEqualTo(1024));
    });
  });

  group('token length', () {
    test('a token of 8192 characters is accepted', () async {
      final String long = 't' * 8192;
      final AppCheckRig rig = _rig(<ScriptStep>[ScriptStep.token(long)]);

      final AppCheckToken token = await rig.appCheck.getToken();

      expect(token.token, long);
    });

    test(
      'a 9000-character token from the server → fetch-parse-error',
      () async {
        final AppCheckRig rig = _rig(<ScriptStep>[
          ScriptStep.token('t' * 9000),
        ]);

        final FirebaseAppCheckException error = await _failureOf(
          rig.appCheck.getToken(),
        );

        expect(error.code, 'fetch-parse-error');
        expect(
          error.message,
          'The App Check server answered with an invalid token.',
        );
      },
    );

    test(
      'a 9000-character limited-use token from the server → fetch-parse-error',
      () async {
        final AppCheckRig rig = _rig(<ScriptStep>[
          ScriptStep.token('t' * 9000),
        ]);

        final FirebaseAppCheckException error = await _failureOf(
          rig.appCheck.getLimitedUseToken(),
        );

        expect(error.code, 'fetch-parse-error');
      },
    );

    test(
      'a 9000-character token from a custom provider → provider-error',
      () async {
        final AppCheckRig rig = AppCheckRig.custom(
          getToken: ({required bool limitedUse, required bool forceRefresh}) =>
              _customToken('t' * 9000),
          useStore: false,
        );
        addTearDown(rig.tearDown);

        final FirebaseAppCheckException session = await _failureOf(
          rig.appCheck.getToken(),
        );
        final FirebaseAppCheckException limited = await _failureOf(
          rig.appCheck.getLimitedUseToken(),
        );

        for (final FirebaseAppCheckException error
            in <FirebaseAppCheckException>[session, limited]) {
          expect(error.code, 'provider-error');
          expect(
            error.message,
            'The custom App Check provider returned an invalid token.',
          );
        }
      },
    );
  });

  group('server origin', () {
    final Map<String, String> refused = <String, String>{
      'a non-loopback http origin': 'http://example.test',
      'a non-loopback http origin with a port': 'http://10.0.0.1:9399',
      'an origin with a path': 'https://example.test/v1',
      'an origin with a query': 'https://example.test?key=1',
      'an origin with a fragment': 'https://example.test#f',
      'an origin with user info': 'https://user:pass@example.test',
      'another scheme': 'ftp://example.test',
      'no host': 'https:///',
    };
    final Map<String, AppCheckProvider Function()> providers =
        <String, AppCheckProvider Function()>{
          'debug': () => DebugAppCheckProvider(debugToken: fakeDebugToken),
          'custom': () => CustomAppCheckProvider(
            getToken:
                ({required bool limitedUse, required bool forceRefresh}) =>
                    _customToken(fakeAppCheckToken),
          ),
        };
    providers.forEach((String kind, AppCheckProvider Function() provider) {
      refused.forEach((String name, String origin) {
        test('$name → ArgumentError ($kind provider)', () {
          final FirebaseApp app = FirebaseApp.withOptions(
            fakeOptions(),
            name: uniqueAppName(),
          );
          addTearDown(app.delete);
          final ScriptedClient client = ScriptedClient();

          expect(
            () => FirebaseAppCheck(
              app,
              provider: provider(),
              httpClient: client,
              serverOrigin: Uri.parse(origin),
            ),
            throwsArgumentError,
          );
          expect(
            app.appCheckProvider,
            isNull,
            reason: 'nothing left on the app',
          );
          expect(client.requests, isEmpty);
        });
      });
    });

    final List<String> accepted = <String>[
      'https://example.test',
      'https://example.test:8443',
      'http://localhost:9399',
      'http://127.0.0.1:9399',
      'http://127.1.2.3',
      'http://[::1]:9399',
    ];
    for (final String origin in accepted) {
      test('$origin is accepted, and the request goes there', () async {
        final AppCheckRig rig = AppCheckRig.debug(
          script: <ScriptStep>[ScriptStep.token(fakeAppCheckToken)],
          useStore: false,
          serverOrigin: Uri.parse(origin),
        );
        addTearDown(rig.tearDown);

        await rig.appCheck.getToken();

        final Uri sent = rig.client.requests.single.url;
        final Uri expected = Uri.parse(origin);
        expect(sent.scheme, expected.scheme);
        expect(sent.host, expected.host);
        expect(sent.port, expected.port);
      });
    }
  });
}
