// verifyRs256Jwt in a browser: the same answers as on the VM, with the BigInt and the 32-bit
// arithmetic of JavaScript and of WebAssembly. test/rs256_test.dart has the whole set; it signs too
// much for a browser.
//
// dart test -p chrome test/browser/rs256_test.dart
// dart test -p chrome --compiler dart2wasm test/browser/rs256_test.dart

@TestOn('browser')
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:secure_flow/crypto.dart';
import 'package:test/test.dart';

import '../support/rsa_test_keys.dart';

const String _kid = 'test-key-a';

const Map<String, Object?> _claims = <String, Object?>{
  'iss': 'https://accounts.google.com',
  'aud': '1234987819200.apps.googleusercontent.com',
  'sub': '10769150350006150715113082367',
  'exp': 1353604926,
};

String _b64(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

String _hex(List<int> bytes) =>
    bytes.map((int b) => b.toRadixString(16).padLeft(2, '0')).join();

Uint8List _bytes(BigInt value, int length) => Uint8List.fromList(<int>[
  for (int i = 0; i < length; i++)
    int.parse(
      value
          .toRadixString(16)
          .padLeft(length * 2, '0')
          .substring(i * 2, i * 2 + 2),
      radix: 16,
    ),
]);

/// The RS256 signature of [input] by [testKeyA], made with package:crypto's SHA-256.
Uint8List _sign(String input) {
  final int k = testKeyA.length;
  final String block =
      '0001${'ff' * (k - 54)}003031300d060960864801650304020105000420'
      '${_hex(crypto.sha256.convert(ascii.encode(input)).bytes)}';
  return _bytes(
    BigInt.parse(block, radix: 16).modPow(testKeyA.d, testKeyA.n),
    k,
  );
}

void main() {
  final List<Map<String, Object?>> keys = <Map<String, Object?>>[
    <String, Object?>{
      'kty': 'RSA',
      'kid': _kid,
      'use': 'sig',
      'alg': 'RS256',
      'n': _b64(_bytes(testKeyA.n, testKeyA.length)),
      'e': 'AQAB',
    },
  ];
  final String input =
      '${_b64(utf8.encode(jsonEncode(<String, Object?>{'alg': 'RS256', 'kid': _kid})))}'
      '.${_b64(utf8.encode(jsonEncode(_claims)))}';
  late final Uint8List signature = _sign(input);

  test('a valid token gives its claims', () {
    expect(verifyRs256Jwt('$input.${_b64(signature)}', keys), _claims);
  });

  test('one changed bit of the signature or of the payload is refused', () {
    final Uint8List changed = Uint8List.fromList(signature)..[200] ^= 0x10;
    expect(
      () => verifyRs256Jwt('$input.${_b64(changed)}', keys),
      throwsA(
        isA<Rs256JwtException>().having(
          (Rs256JwtException e) => e.failure,
          'failure',
          Rs256JwtFailure.signature,
        ),
      ),
    );
    final String other =
        '${input.split('.')[0]}'
        '.${_b64(utf8.encode(jsonEncode(<String, Object?>{..._claims, 'exp': 1353604927})))}';
    expect(
      () => verifyRs256Jwt('$other.${_b64(signature)}', keys),
      throwsA(isA<Rs256JwtException>()),
    );
  });

  test('alg none and an unknown kid are refused', () {
    final String none =
        '${_b64(utf8.encode(jsonEncode(<String, Object?>{'alg': 'none', 'kid': _kid})))}'
        '.${input.split('.')[1]}';
    expect(
      () => verifyRs256Jwt('$none.${_b64(signature)}', keys),
      throwsA(
        isA<Rs256JwtException>().having(
          (Rs256JwtException e) => e.failure,
          'failure',
          Rs256JwtFailure.header,
        ),
      ),
    );
    expect(
      () => verifyRs256Jwt(
        '$input.${_b64(signature)}',
        const <Map<String, Object?>>[],
      ),
      throwsA(
        isA<Rs256JwtException>().having(
          (Rs256JwtException e) => e.failure,
          'failure',
          Rs256JwtFailure.unknownKey,
        ),
      ),
    );
  });
}
