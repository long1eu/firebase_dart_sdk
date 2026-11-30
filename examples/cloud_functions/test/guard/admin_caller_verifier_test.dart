import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:firebase_admin_sdk/firebase_admin_sdk.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pointycastle/export.dart' as pc;
import 'package:cloud_functions/relay_guard.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

// AdminCallerVerifier against the real firebase_admin_sdk. Its key fetches (the top-level http.get) are
// answered by a MockClient through http.runWithClient; App Check tokens are signed with a key made here and
// served as the JWKS, so no request leaves the machine.

const String _project = 'demo-test';
const String _number = '123456789';
const String _appId = '1:123456789:web:abc';
const String _jwks = 'https://firebaseappcheck.googleapis.com/v1/jwks';
const String _certificates =
    'https://www.googleapis.com/robot/v1/metadata/x509/securetoken@system.gserviceaccount.com';

const Map<String, Object?> _header = <String, Object?>{
  'alg': 'RS256',
  'typ': 'JWT',
  'kid': 'k1',
};

String _b64(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

String _segment(Object? json) => _b64(utf8.encode(jsonEncode(json)));

/// A token with a signature nobody made.
String _forged(Object? header, Object? payload) =>
    '${_segment(header)}.${_segment(payload)}.${'A' * 342}';

Uint8List _bytesOf(BigInt value) {
  final String hex = value.toRadixString(16);
  final String even = hex.length.isOdd ? '0$hex' : hex;
  return Uint8List.fromList(<int>[
    for (int i = 0; i < even.length; i += 2)
      int.parse(even.substring(i, i + 2), radix: 16),
  ]);
}

int _seconds(DateTime time) => time.millisecondsSinceEpoch ~/ 1000;

void main() {
  late pc.RSAPrivateKey privateKey;
  late String jwks;
  late List<String> logs;
  int apps = 0;

  setUpAll(() {
    final Random random = Random.secure();
    final pc.FortunaRandom fortuna = pc.FortunaRandom()
      ..seed(
        pc.KeyParameter(
          Uint8List.fromList(
            List<int>.generate(32, (_) => random.nextInt(256)),
          ),
        ),
      );
    final pc.RSAKeyGenerator generator = pc.RSAKeyGenerator()
      ..init(
        pc.ParametersWithRandom<pc.RSAKeyGeneratorParameters>(
          pc.RSAKeyGeneratorParameters(BigInt.from(65537), 2048, 64),
          fortuna,
        ),
      );
    final pc.AsymmetricKeyPair<pc.PublicKey, pc.PrivateKey> pair = generator
        .generateKeyPair();
    privateKey = pair.privateKey as pc.RSAPrivateKey;
    final pc.RSAPublicKey publicKey = pair.publicKey as pc.RSAPublicKey;
    jwks = jsonEncode(<String, Object?>{
      'keys': <Object?>[
        <String, Object?>{
          'kty': 'RSA',
          'use': 'sig',
          'alg': 'RS256',
          'kid': 'k1',
          'n': _b64(_bytesOf(publicKey.modulus!)),
          'e': _b64(_bytesOf(publicKey.exponent!)),
        },
      ],
    });
  });

  setUp(() {
    logs = <String>[];
  });

  /// A token signed with the key the JWKS holds.
  String signed(
    Map<String, Object?> payload, {
    Map<String, Object?> header = _header,
  }) {
    final String input = '${_segment(header)}.${_segment(payload)}';
    final pc.Signer signer = pc.Signer('SHA-256/RSA')
      ..init(true, pc.PrivateKeyParameter<pc.RSAPrivateKey>(privateKey));
    final pc.RSASignature signature =
        signer.generateSignature(Uint8List.fromList(utf8.encode(input)))
            as pc.RSASignature;
    return '$input.${_b64(signature.bytes)}';
  }

  Map<String, Object?> appCheckClaims({String number = _number}) {
    final DateTime now = DateTime.now();
    return <String, Object?>{
      'iss': 'https://firebaseappcheck.googleapis.com/$number',
      'sub': _appId,
      'aud': <String>['projects/$number', 'projects/$_project'],
      'iat': _seconds(now) - 60,
      'exp': _seconds(now) + 3600,
    };
  }

  /// What a real ID token of the project claims; only the signature is missing.
  Map<String, Object?> idTokenClaims() {
    final DateTime now = DateTime.now();
    return <String, Object?>{
      'iss': 'https://securetoken.google.com/$_project',
      'aud': _project,
      'sub': 'u1',
      'user_id': 'u1',
      'auth_time': _seconds(now) - 60,
      'iat': _seconds(now) - 60,
      'exp': _seconds(now) + 3600,
      'firebase': <String, Object?>{
        'identities': <String, Object?>{},
        'sign_in_provider': 'anonymous',
      },
    };
  }

  // Each app keeps the keys it fetched, so every verifier gets its own.
  FirebaseApp app() => FirebaseApp.initializeApp(
    options: const AppOptions(projectId: _project),
    name: 'admin-caller-${apps++}',
  );

  /// The status the guard answers for a request with these tokens.
  Future<int> status(
    CallerVerifier verifier, {
    String? appCheck,
    String? idToken,
  }) async {
    final Handler handler = const Pipeline()
        .addMiddleware(
          relayGuard(verifier: verifier, requireAppCheck: false, log: logs.add),
        )
        .addHandler((Request request) => Response.ok(callerOf(request).appId));
    final Response response = await handler(
      Request(
        'POST',
        Uri.parse('http://relay.test/'),
        body: '{}',
        headers: <String, String>{
          'content-type': 'application/json',
          'x-firebase-appcheck': ?appCheck,
          if (idToken != null) 'authorization': 'Bearer $idToken',
        },
      ),
    );
    return response.statusCode;
  }

  /// Runs [body] with the key fetches of firebase_admin_sdk answered by [answer]; [fetched] gets each URL.
  Future<void> withKeys(
    Future<void> Function() body, {
    required List<String> fetched,
    Future<http.Response> Function(Uri url)? answer,
  }) => http.runWithClient(
    body,
    () => MockClient((http.Request request) {
      fetched.add(request.url.toString());
      return answer == null
          ? Future<http.Response>.value(http.Response(jwks, 200))
          : answer(request.url);
    }),
  );

  group('a token of the wrong shape is 401, before any key is fetched:', () {
    final Map<String, (String Function(), String)> shapes =
        <String, (String Function(), String)>{
          'two segments': (
            () => '${_segment(_header)}.${_segment(<String, Object?>{})}',
            'not three base64url segments',
          ),
          'four segments': (
            () => '${_forged(_header, <String, Object?>{})}.AAAA',
            'not three base64url segments',
          ),
          'an empty header': (
            () => '.${_segment(<String, Object?>{})}.AAAA',
            'not three base64url segments',
          ),
          'an empty payload': (
            () => '${_segment(_header)}..AAAA',
            'not three base64url segments',
          ),
          'an empty signature': (
            () => '${_segment(_header)}.${_segment(<String, Object?>{})}.',
            'not three base64url segments',
          ),
          'a header that is not base64url': (
            () => '${_segment(_header)}+.${_segment(<String, Object?>{})}.AAAA',
            'not three base64url segments',
          ),
          'a payload that is not base64url': (
            () => '${_segment(_header)}.${_segment(<String, Object?>{})}=.AAAA',
            'not three base64url segments',
          ),
          'a signature that is not base64url': (
            () => '${_segment(_header)}.${_segment(<String, Object?>{})}.A/A*',
            'not three base64url segments',
          ),
          'longer than the limit': (
            () => _forged(_header, <String, Object?>{'pad': 'x' * 8192}),
            'longer than 8192 characters',
          ),
          'a header that is not JSON': (
            () => 'AAAA.${_segment(<String, Object?>{})}.AAAA',
            'the header is not a JSON object',
          ),
          'a header that is a list': (
            () => _forged(<Object?>['RS256'], <String, Object?>{}),
            'the header is not a JSON object',
          ),
          'no typ': (
            () => _forged(<String, Object?>{
              'alg': 'RS256',
              'kid': 'k1',
            }, <String, Object?>{}),
            'the header is not of a JWT',
          ),
          'alg none': (
            () => _forged(<String, Object?>{
              ..._header,
              'alg': 'none',
            }, <String, Object?>{}),
            'the algorithm is not RS256',
          ),
          'alg HS256': (
            () => _forged(<String, Object?>{
              ..._header,
              'alg': 'HS256',
            }, <String, Object?>{}),
            'the algorithm is not RS256',
          ),
          'no kid': (
            () => _forged(<String, Object?>{
              'alg': 'RS256',
              'typ': 'JWT',
            }, <String, Object?>{}),
            'no key id',
          ),
          'an empty kid': (
            () => _forged(<String, Object?>{
              ..._header,
              'kid': '',
            }, <String, Object?>{}),
            'no key id',
          ),
          'a payload that is not JSON': (
            () => '${_segment(_header)}.AAAA.AAAA',
            'the payload is not a JSON object',
          ),
          'a payload that is a list': (
            () => _forged(_header, <Object?>[1]),
            'the payload is not a JSON object',
          ),
        };

    for (final MapEntry<String, (String Function(), String)> shape
        in shapes.entries) {
      test(shape.key, () async {
        final List<String> fetched = <String>[];
        await withKeys(fetched: fetched, () async {
          final AdminCallerVerifier verifier = AdminCallerVerifier(app());
          final String token = shape.value.$1();
          expect(await status(verifier, appCheck: token), 401);
          expect(await status(verifier, idToken: token), 401);
          expect(logs, <String>[
            'refused: App Check: ${shape.value.$2}',
            'refused: ID token: ${shape.value.$2}',
          ]);
        });
        expect(fetched, isEmpty);
      });
    }

    // The three shapes firebase_admin_sdk 0.5.6 answers with a TypeError, which the guard would turn into 503.
    test('an ID token whose payload is a string', () async {
      final List<String> fetched = <String>[];
      await withKeys(fetched: fetched, () async {
        expect(
          await status(
            AdminCallerVerifier(app()),
            idToken: _forged(_header, 'a string'),
          ),
          401,
        );
      });
      expect(logs, <String>[
        'refused: ID token: the payload is not a JSON object',
      ]);
      expect(fetched, isEmpty);
    });

    test(
      'an ID token whose kid is a number, with the claims of the project',
      () async {
        final List<String> fetched = <String>[];
        await withKeys(fetched: fetched, () async {
          expect(
            await status(
              AdminCallerVerifier(app()),
              idToken: _forged(<String, Object?>{
                ..._header,
                'kid': 1,
              }, idTokenClaims()),
            ),
            401,
          );
        });
        expect(logs, <String>['refused: ID token: no key id']);
        expect(fetched, isEmpty);
      },
    );

    test('an App Check token whose kid is a number, without aud', () async {
      final List<String> fetched = <String>[];
      await withKeys(fetched: fetched, () async {
        expect(
          await status(
            AdminCallerVerifier(app()),
            appCheck: _forged(<String, Object?>{
              ..._header,
              'kid': 1,
            }, appCheckClaims()..remove('aud')),
          ),
          401,
        );
      });
      expect(logs, <String>['refused: App Check: no key id']);
      expect(fetched, isEmpty);
    });
  });

  test('a token of the Auth emulator passes the shape check only when the '
      'emulator is allowed', () async {
    const Map<String, String> emulator = <String, String>{
      'FIREBASE_AUTH_EMULATOR_HOST': '127.0.0.1:1',
    };
    final String unsigned =
        '${_segment(<String, Object?>{'alg': 'none', 'typ': 'JWT'})}.${_segment(idTokenClaims())}.';
    final List<String> fetched = <String>[];
    await withKeys(fetched: fetched, () async {
      expect(await status(AdminCallerVerifier(app()), idToken: unsigned), 401);
      final AdminCallerVerifier allowed = AdminCallerVerifier.forTesting(
        app(),
        environment: emulator,
        allowEmulator: true,
      );
      // firebase_admin_sdk reads the real environment, where the emulator is not set: it refuses the token
      // itself, which shows the token reached it.
      expect(await status(allowed, idToken: unsigned), 401);
      // The payload is still checked, and App Check tokens are never unsigned.
      expect(
        await status(
          allowed,
          idToken:
              '${_segment(<String, Object?>{'alg': 'none', 'typ': 'JWT'})}.${_segment('a string')}.',
        ),
        401,
      );
      expect(await status(allowed, appCheck: unsigned), 401);
    });
    expect(logs, <String>[
      'refused: ID token: not three base64url segments',
      'refused: ID token: auth/argument-error',
      'refused: ID token: the payload is not a JSON object',
      'refused: App Check: not three base64url segments',
    ]);
  });

  test('a signed App Check token is accepted; a forged one of the right shape '
      'is 401 after the keys were fetched once', () async {
    final List<String> fetched = <String>[];
    await withKeys(fetched: fetched, () async {
      final AdminCallerVerifier verifier = AdminCallerVerifier(
        app(),
        projectNumber: _number,
      );
      expect(await verifier.appIdOf(signed(appCheckClaims())), _appId);
      expect(
        await status(verifier, appCheck: _forged(_header, appCheckClaims())),
        401,
      );
      expect(
        await status(
          verifier,
          appCheck: signed(
            appCheckClaims(),
            header: <String, Object?>{..._header, 'kid': 'unknown'},
          ),
        ),
        401,
      );
    });
    expect(logs, <String>[
      'refused: App Check: app-check/invalid-argument',
      'refused: App Check: app-check/invalid-argument',
    ]);
    expect(fetched, <String>[_jwks]);
  });

  test('an App Check token of another project number is 401', () async {
    await withKeys(fetched: <String>[], () async {
      // Signed, and for the right project id: only the number differs.
      final String token = signed(appCheckClaims(number: '999'));
      expect(await AdminCallerVerifier(app()).appIdOf(token), _appId);
      expect(
        await status(
          AdminCallerVerifier(app(), projectNumber: _number),
          appCheck: token,
        ),
        401,
      );
      // The issuer alone, and the audience alone.
      for (final Map<String, Object?> claims in <Map<String, Object?>>[
        appCheckClaims()
          ..['iss'] = 'https://firebaseappcheck.googleapis.com/999',
        appCheckClaims()
          ..['aud'] = <String>['projects/999', 'projects/$_project'],
      ]) {
        expect(
          await status(
            AdminCallerVerifier(app(), projectNumber: _number),
            appCheck: signed(claims),
          ),
          401,
        );
      }
    });
    expect(
      logs,
      List<String>.filled(3, 'refused: App Check: wrong project number'),
    );
  });

  test('a TypeError for a token Google signed stays 503', () async {
    await withKeys(fetched: <String>[], () async {
      final AdminCallerVerifier verifier = AdminCallerVerifier(app());
      expect(
        await status(
          verifier,
          appCheck: signed(appCheckClaims()..remove('exp')),
        ),
        503,
      );
      expect(
        await status(
          verifier,
          appCheck: signed(appCheckClaims()..['aud'] = 'projects/$_project'),
        ),
        503,
      );
    });
    expect(
      logs,
      List<String>.filled(2, 'could not check the tokens (_TypeError)'),
    );
  });

  test('keys that do not arrive in time are 503, for both tokens, and the '
      'fetch is given up', () async {
    final List<String> fetched = <String>[];
    DateTime now = DateTime.utc(2026, 11, 29, 12);
    bool answers = false;
    await withKeys(
      fetched: fetched,
      answer: (_) => answers
          ? Future<http.Response>.value(http.Response(jwks, 200))
          : Completer<http.Response>().future,
      () async {
        final AdminCallerVerifier verifier = AdminCallerVerifier.forTesting(
          app(),
          environment: const <String, String>{},
          timeout: const Duration(milliseconds: 200),
          clock: () => now,
        );
        expect(
          await status(verifier, appCheck: _forged(_header, appCheckClaims())),
          503,
        );
        expect(
          await status(verifier, idToken: _forged(_header, idTokenClaims())),
          503,
        );
        expect(
          logs,
          List<String>.filled(
            2,
            'could not check the tokens (TimeoutException)',
          ),
        );
        // The fetch that never answered does not stay in the way of the next one.
        await Future<void>.delayed(const Duration(milliseconds: 100));
        answers = true;
        now = now.add(const Duration(seconds: 31));
        expect(await status(verifier, appCheck: signed(appCheckClaims())), 200);
      },
    );
    expect(fetched, <String>[_jwks, _certificates, _jwks]);
  });

  test('after a failed fetch no other is tried for 30 seconds', () async {
    final List<String> fetched = <String>[];
    DateTime now = DateTime.utc(2026, 11, 29, 12);
    int statusCode = 500;
    await withKeys(
      fetched: fetched,
      answer: (_) async => http.Response(jwks, statusCode),
      () async {
        final AdminCallerVerifier verifier = AdminCallerVerifier.forTesting(
          app(),
          environment: const <String, String>{},
          clock: () => now,
        );
        final String token = signed(appCheckClaims());
        expect(await status(verifier, appCheck: token), 503);
        expect(await status(verifier, appCheck: token), 503);
        expect(fetched, <String>[_jwks]);
        // The pause is per key set: the keys of ID tokens are still fetched, once.
        expect(
          await status(verifier, idToken: _forged(_header, idTokenClaims())),
          503,
        );
        expect(
          await status(verifier, idToken: _forged(_header, idTokenClaims())),
          503,
        );
        expect(fetched, <String>[_jwks, _certificates]);

        statusCode = 200;
        now = now.add(const Duration(seconds: 29));
        expect(await status(verifier, appCheck: token), 503);
        expect(fetched, hasLength(2));
        now = now.add(const Duration(seconds: 2));
        expect(await status(verifier, appCheck: token), 200);
        expect(fetched, <String>[_jwks, _certificates, _jwks]);
      },
    );
    expect(logs, hasLength(5));
    expect(logs, everyElement('could not check the tokens (ClientException)'));
  });

  test('checks that need the keys at the same time share one fetch', () async {
    final List<String> fetched = <String>[];
    final Completer<http.Response> answer = Completer<http.Response>();
    await withKeys(fetched: fetched, answer: (_) => answer.future, () async {
      final AdminCallerVerifier verifier = AdminCallerVerifier(app());
      final String token = signed(appCheckClaims());
      final List<Future<int>> waiting = <Future<int>>[
        for (int i = 0; i < 5; i++) status(verifier, appCheck: token),
      ];
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(fetched, <String>[_jwks]);
      answer.complete(http.Response(jwks, 200));
      expect(await Future.wait(waiting), List<int>.filled(5, 200));
    });
    expect(fetched, <String>[_jwks]);
    expect(logs, isEmpty);
  });

  test(
    'AdminCallerVerifier refuses the Auth emulator unless allowed, and a malformed project number',
    () {
      final FirebaseApp admin = app();
      const Map<String, String> emulator = <String, String>{
        'FIREBASE_AUTH_EMULATOR_HOST': '127.0.0.1:1',
      };
      expect(
        () => AdminCallerVerifier.forTesting(admin, environment: emulator),
        throwsArgumentError,
      );
      expect(
        AdminCallerVerifier.forTesting(
          admin,
          environment: emulator,
          allowEmulator: true,
        ),
        isA<AdminCallerVerifier>(),
      );
      expect(
        () => AdminCallerVerifier(admin, projectNumber: ''),
        throwsArgumentError,
      );
    },
  );
}
