// verifyRs256Jwt of package:secure_flow/crypto.dart: RSASSA-PKCS1-v1_5 with SHA-256 over a JWT, against the
// keys of a JWK Set. The tokens are signed (and forged) here with the TEST KEYS of
// support/rsa_test_keys.dart; the hashes of the test side come from package:crypto, not from the
// package's own SHA-256.

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:secure_flow/crypto.dart';
import 'package:secure_flow/src/rs256.dart'
    show rs256EncodedMessage, rs256SignatureMatches;
import 'package:test/test.dart';

import 'support/rsa_test_keys.dart';

/// DigestInfo prefixes of RFC 8017, section 9.2, note 1.
const List<int> _sha256Prefix = <int>[
  0x30, 0x31, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, //
  0x04, 0x02, 0x01, 0x05, 0x00, 0x04, 0x20,
];
const List<int> _sha512Prefix = <int>[
  0x30, 0x51, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, //
  0x04, 0x02, 0x03, 0x05, 0x00, 0x04, 0x40,
];
const List<int> _sha1Prefix = <int>[
  0x30, 0x21, 0x30, 0x09, 0x06, 0x05, 0x2b, 0x0e, 0x03, 0x02, 0x1a, 0x05, //
  0x00, 0x04, 0x14,
];

/// SHA-256's DigestInfo with the NULL parameters left out: valid DER for the same algorithm, which
/// a verifier that parses the block accepts and RFC 8017 does not produce.
const List<int> _sha256PrefixWithoutNull = <int>[
  0x30, 0x2f, 0x30, 0x0b, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, //
  0x04, 0x02, 0x01, 0x04, 0x20,
];

const String _kidA = '1f40f0a8ef3d880978dc82f25c3ec317c6a5b781';
const String _kidB = 'c8ab71530972bba20b49f78a09c9852c43ff9118';

String _b64(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

String _part(Object? json) => _b64(utf8.encode(jsonEncode(json)));

BigInt _int(List<int> bytes) =>
    bytes.fold(BigInt.zero, (BigInt v, int b) => (v << 8) | BigInt.from(b));

Uint8List _bytes(BigInt value, int length) {
  final Uint8List out = Uint8List(length);
  BigInt rest = value;
  for (int i = length - 1; i >= 0; i--) {
    out[i] = (rest & BigInt.from(0xff)).toInt();
    rest >>= 8;
  }
  if (rest != BigInt.zero) {
    throw StateError('The value does not fit in $length bytes.');
  }
  return out;
}

List<int> _unsignedBytes(BigInt value) =>
    _bytes(value, (value.bitLength + 7) ~/ 8);

/// The block `00 01 FF.. 00 || prefix || hash` of [length] bytes.
Uint8List _block(int length, List<int> prefix, List<int> hash) {
  final int padding = length - 3 - prefix.length - hash.length;
  return Uint8List.fromList(<int>[
    0x00,
    0x01,
    ...List<int>.filled(padding, 0xff),
    0x00,
    ...prefix,
    ...hash,
  ]);
}

/// The RSA private-key operation on [block]: the "signature" whose public-key operation gives
/// [block] back, whatever [block] is.
Uint8List _signBlock(TestRsaKey key, List<int> block) {
  if (block.length != key.length) {
    throw StateError('The block is not as long as the modulus.');
  }
  return _bytes(_int(block).modPow(key.d, key.n), key.length);
}

List<int> _sha256(String input) =>
    crypto.sha256.convert(ascii.encode(input)).bytes;

/// A correct RS256 signature of [input].
Uint8List _sign(TestRsaKey key, String input) =>
    _signBlock(key, _block(key.length, _sha256Prefix, _sha256(input)));

Map<String, Object?> _jwk(
  TestRsaKey key,
  String kid, {
  Map<String, Object?> more = const <String, Object?>{},
}) => <String, Object?>{
  'kty': 'RSA',
  'kid': kid,
  'n': _b64(_unsignedBytes(key.n)),
  'e': _b64(_unsignedBytes(BigInt.from(key.e))),
  ...more,
};

/// A key set in the shape of https://www.googleapis.com/oauth2/v3/certs.
final List<Map<String, Object?>> _googleKeys = <Map<String, Object?>>[
  _jwk(testKeyB, _kidB, more: <String, Object?>{'alg': 'RS256', 'use': 'sig'}),
  _jwk(testKeyA, _kidA, more: <String, Object?>{'alg': 'RS256', 'use': 'sig'}),
];

const Map<String, Object?> _header = <String, Object?>{
  'alg': 'RS256',
  'kid': _kidA,
  'typ': 'JWT',
};

/// The claims of a Google ID token.
const Map<String, Object?> _claims = <String, Object?>{
  'iss': 'https://accounts.google.com',
  'azp': '1234987819200.apps.googleusercontent.com',
  'aud': '1234987819200.apps.googleusercontent.com',
  'sub': '10769150350006150715113082367',
  'email': 'jsmith@example.com',
  'email_verified': true,
  'nonce': '0394852-3190485-2490358',
  'iat': 1353601026,
  'exp': 1353604926,
};

final String _input = '${_part(_header)}.${_part(_claims)}';

/// A valid token of [testKeyA].
final String _valid = '$_input.${_b64(_sign(testKeyA, _input))}';

/// A token over [header] and [claims] with a correct RS256 signature of [key].
String _signed(Object? header, Object? claims, {TestRsaKey? key}) {
  final String input = '${_part(header)}.${_part(claims)}';
  return '$input.${_b64(_sign(key ?? testKeyA, input))}';
}

/// [_input] with a signature whose public-key operation gives [block].
String _forged(List<int> block) =>
    '$_input.${_b64(_signBlock(testKeyA, block))}';

Matcher _fails(Rs256JwtFailure failure) => throwsA(
  isA<Rs256JwtException>().having(
    (Rs256JwtException e) => e.failure,
    'failure',
    failure,
  ),
);

void main() {
  group('a valid token', () {
    test('of a Google-style key set gives its claims', () {
      expect(verifyRs256Jwt(_valid, _googleKeys), _claims);
    });

    test('is found by kid, wherever the key is in the set', () {
      final String token = _signed(
        <String, Object?>{'alg': 'RS256', 'kid': _kidB},
        _claims,
        key: testKeyB,
      );
      expect(verifyRs256Jwt(token, _googleKeys), _claims);
      expect(verifyRs256Jwt(token, _googleKeys.reversed), _claims);
    });

    test('a JWK with more members than the verifier reads is accepted', () {
      final List<Map<String, Object?>> keys = <Map<String, Object?>>[
        _jwk(
          testKeyA,
          _kidA,
          more: <String, Object?>{
            'alg': 'RS256',
            'use': 'sig',
            'key_ops': <String>['verify'],
            'x5c': <String>['MIIC'],
            'x5t': 'abc',
            'ext': true,
            'some_new_member': <String, Object?>{'a': 1},
          },
        ),
      ];
      expect(verifyRs256Jwt(_valid, keys), _claims);
    });

    test('a JWK with only kty, kid, n and e is accepted', () {
      expect(
        verifyRs256Jwt(_valid, <Map<String, Object?>>[_jwk(testKeyA, _kidA)]),
        _claims,
      );
    });

    test('other members of the header (typ, cty, x5t) are ignored', () {
      final String token = _signed(<String, Object?>{
        'alg': 'RS256',
        'kid': _kidA,
        'typ': 'at+jwt',
        'cty': 'x',
        'x5t': 'y',
      }, _claims);
      expect(verifyRs256Jwt(token, _googleKeys), _claims);
    });

    test('the claims are not checked: an expired token of another issuer '
        'still verifies', () {
      const Map<String, Object?> claims = <String, Object?>{
        'iss': 'https://elsewhere.example',
        'aud': 'someone else',
        'exp': 1,
      };
      expect(verifyRs256Jwt(_signed(_header, claims), _googleKeys), claims);
    });
  });

  group('one changed bit', () {
    test('in the signature, at either end', () {
      final Uint8List signature = _sign(testKeyA, _input);
      for (final int index in <int>[0, 100, signature.length - 1]) {
        for (final int bit in <int>[0x01, 0x80]) {
          final Uint8List changed = Uint8List.fromList(signature)
            ..[index] ^= bit;
          expect(
            () => verifyRs256Jwt('$_input.${_b64(changed)}', _googleKeys),
            _fails(Rs256JwtFailure.signature),
            reason: 'byte $index, bit $bit',
          );
        }
      }
    });

    test('in the payload', () {
      // "exp":1353604926 -> "exp":1353604927, the signature kept.
      final String signature = _valid.split('.')[2];
      final String payload = _part(<String, Object?>{
        ..._claims,
        'exp': 1353604927,
      });
      expect(
        () => verifyRs256Jwt(
          '${_part(_header)}.$payload.$signature',
          _googleKeys,
        ),
        _fails(Rs256JwtFailure.signature),
      );
    });

    test('in the header', () {
      // "typ":"JWT" -> "typ":"JWU" (0x54 -> 0x55): still RS256 and the same kid.
      final String signature = _valid.split('.')[2];
      final String header = _part(<String, Object?>{
        'alg': 'RS256',
        'kid': _kidA,
        'typ': 'JWU',
      });
      expect(
        () =>
            verifyRs256Jwt('$header.${_part(_claims)}.$signature', _googleKeys),
        _fails(Rs256JwtFailure.signature),
      );
    });

    test('a signature of the other key of the set', () {
      expect(
        () => verifyRs256Jwt(
          '$_input.${_b64(_sign(testKeyB, _input))}',
          _googleKeys,
        ),
        _fails(Rs256JwtFailure.signature),
      );
    });
  });

  group('the key', () {
    List<Map<String, Object?>> keyWith(Map<String, Object?> more) =>
        <Map<String, Object?>>[_jwk(testKeyA, _kidA, more: more)];

    test('e = 1 is refused (the signature would be the block itself)', () {
      // With e = 1 the public-key operation changes nothing: the expected block is its own
      // "signature", and anyone can write it.
      final String token =
          '$_input.${_b64(_block(testKeyA.length, _sha256Prefix, _sha256(_input)))}';
      expect(
        () => verifyRs256Jwt(token, keyWith(<String, Object?>{'e': 'AQ'})),
        _fails(Rs256JwtFailure.key),
      );
    });

    test('e = 3 is refused, with a correct signature of that key', () {
      final String token = _signed(_header, _claims, key: testKeyE3);
      expect(testKeyE3.e, 3);
      expect(
        () => verifyRs256Jwt(token, <Map<String, Object?>>[
          _jwk(testKeyE3, _kidA),
        ]),
        _fails(Rs256JwtFailure.key),
      );
    });

    test('an even exponent, zero and an empty one are refused', () {
      for (final String e in <String>['AQAA', 'AA', 'Ag', '']) {
        expect(
          () => verifyRs256Jwt(_valid, keyWith(<String, Object?>{'e': e})),
          _fails(Rs256JwtFailure.key),
          reason: e,
        );
      }
    });

    test('65537 is the only exponent accepted', () {
      // 65539 is odd and larger than 1.
      expect(
        () => verifyRs256Jwt(_valid, keyWith(<String, Object?>{'e': 'AQAD'})),
        _fails(Rs256JwtFailure.key),
      );
      // 0x020001 and 0x010101 differ from 65537 in one byte each.
      for (final String e in <String>['AgAB', 'AQEB']) {
        expect(
          () => verifyRs256Jwt(_valid, keyWith(<String, Object?>{'e': e})),
          _fails(Rs256JwtFailure.key),
          reason: e,
        );
      }
      expect(
        verifyRs256Jwt(_valid, keyWith(<String, Object?>{'e': 'AQAB'})),
        _claims,
      );
    });

    test('a 1024-bit modulus is refused, with a correct signature of it', () {
      final String token = _signed(_header, _claims, key: testKeySmall);
      expect(testKeySmall.n.bitLength, 1024);
      expect(
        () => verifyRs256Jwt(token, <Map<String, Object?>>[
          _jwk(testKeySmall, _kidA),
        ]),
        _fails(Rs256JwtFailure.key),
      );
    });

    test('a 2047-bit and an even modulus are refused', () {
      for (final BigInt n in <BigInt>[
        testKeyA.n >> 1,
        testKeyA.n - BigInt.one,
      ]) {
        expect(
          () => verifyRs256Jwt(
            _valid,
            keyWith(<String, Object?>{'n': _b64(_unsignedBytes(n))}),
          ),
          _fails(Rs256JwtFailure.key),
        );
      }
    });

    test('a modulus of more than 8192 bits is refused', () {
      final BigInt n = (BigInt.one << 8192) | BigInt.one;
      expect(
        () => verifyRs256Jwt(
          _valid,
          keyWith(<String, Object?>{'n': _b64(_unsignedBytes(n))}),
        ),
        _fails(Rs256JwtFailure.key),
      );
    });

    test('kty must be RSA', () {
      for (final Object? kty in <Object?>['EC', 'rsa', 'oct', null, 1]) {
        expect(
          () => verifyRs256Jwt(_valid, keyWith(<String, Object?>{'kty': kty})),
          _fails(Rs256JwtFailure.key),
          reason: '$kty',
        );
      }
    });

    test('use, when present, must be sig', () {
      for (final Object? use in <Object?>['enc', 'SIG', '', 1, null]) {
        final Map<String, Object?> jwk = _jwk(testKeyA, _kidA)..['use'] = use;
        expect(
          () => verifyRs256Jwt(_valid, <Map<String, Object?>>[jwk]),
          _fails(Rs256JwtFailure.key),
          reason: '$use',
        );
      }
    });

    test('alg, when present, must be RS256', () {
      for (final Object? alg in <Object?>['RS384', 'PS256', 'none', 1, null]) {
        final Map<String, Object?> jwk = _jwk(testKeyA, _kidA)..['alg'] = alg;
        expect(
          () => verifyRs256Jwt(_valid, <Map<String, Object?>>[jwk]),
          _fails(Rs256JwtFailure.key),
          reason: '$alg',
        );
      }
    });

    test('key_ops, when present, must have verify', () {
      for (final Object? ops in <Object?>[
        <String>['sign'],
        <String>[],
        'verify',
        null,
      ]) {
        final Map<String, Object?> jwk = _jwk(testKeyA, _kidA)
          ..['key_ops'] = ops;
        expect(
          () => verifyRs256Jwt(_valid, <Map<String, Object?>>[jwk]),
          _fails(Rs256JwtFailure.key),
          reason: '$ops',
        );
      }
    });

    test('n and e must be base64url without padding', () {
      final String n = _b64(_unsignedBytes(testKeyA.n));
      for (final Map<String, Object?> more in <Map<String, Object?>>[
        <String, Object?>{'n': '$n=='},
        <String, Object?>{'n': base64.encode(_unsignedBytes(testKeyA.n))},
        <String, Object?>{'n': ' $n'},
        <String, Object?>{'n': null},
        <String, Object?>{'n': 5},
        <String, Object?>{'n': ''},
        <String, Object?>{'e': 'AQAB=='},
        <String, Object?>{'e': null},
        <String, Object?>{'e': 65537},
      ]) {
        expect(
          () => verifyRs256Jwt(_valid, keyWith(more)),
          _fails(Rs256JwtFailure.key),
          reason: '${more.keys.single}: ${more.values.single}',
        );
      }
    });

    test('an unknown kid is its own failure', () {
      final String token = _signed(<String, Object?>{
        'alg': 'RS256',
        'kid': 'not-in-the-set',
      }, _claims);
      expect(
        () => verifyRs256Jwt(token, _googleKeys),
        _fails(Rs256JwtFailure.unknownKey),
      );
      expect(
        () => verifyRs256Jwt(_valid, const <Map<String, Object?>>[]),
        _fails(Rs256JwtFailure.unknownKey),
      );
    });

    test('a key without a kid is never chosen', () {
      final Map<String, Object?> jwk = _jwk(testKeyA, _kidA)..remove('kid');
      expect(
        () => verifyRs256Jwt(_valid, <Map<String, Object?>>[jwk]),
        _fails(Rs256JwtFailure.unknownKey),
      );
    });

    test('two keys with the kid of the token are refused', () {
      expect(
        () => verifyRs256Jwt(_valid, <Map<String, Object?>>[
          _jwk(testKeyA, _kidA),
          _jwk(testKeyB, _kidA),
        ]),
        _fails(Rs256JwtFailure.key),
      );
    });
  });

  group('the signature as a number', () {
    test('s + n is refused (s >= n), though it is s modulo n', () {
      // s + n has the length of the modulus only when it is below 2^2048: try payloads until one
      // gives such a signature.
      String? token;
      for (int i = 0; i < 200 && token == null; i++) {
        final String input =
            '${_part(_header)}.${_part(<String, Object?>{..._claims, 'i': i})}';
        final BigInt s = _int(_sign(testKeyA, input)) + testKeyA.n;
        if (s.bitLength <= testKeyA.length * 8) {
          token = '$input.${_b64(_bytes(s, testKeyA.length))}';
        }
      }
      expect(token, isNotNull);
      expect(
        () => verifyRs256Jwt(token!, _googleKeys),
        _fails(Rs256JwtFailure.signature),
      );
    });

    test('s = n, s = 0 and s = 1 are refused', () {
      for (final BigInt s in <BigInt>[testKeyA.n, BigInt.zero, BigInt.one]) {
        expect(
          () => verifyRs256Jwt(
            '$_input.${_b64(_bytes(s, testKeyA.length))}',
            _googleKeys,
          ),
          _fails(Rs256JwtFailure.signature),
        );
      }
    });

    test('a signature longer or shorter than the modulus is refused', () {
      final Uint8List signature = _sign(testKeyA, _input);
      // The same number with a zero byte in front: 257 bytes.
      expect(
        () => verifyRs256Jwt(
          '$_input.${_b64(<int>[0, ...signature])}',
          _googleKeys,
        ),
        _fails(Rs256JwtFailure.signature),
      );
      expect(
        () => verifyRs256Jwt(
          '$_input.${_b64(signature.sublist(1))}',
          _googleKeys,
        ),
        _fails(Rs256JwtFailure.signature),
      );
    });

    test(
      'the same number without its leading zero byte is refused',
      () {
        // A correct signature that begins with a zero byte, sent as 255 bytes.
        String? token;
        for (int i = 0; i < 4000 && token == null; i++) {
          final String input =
              '${_part(_header)}.${_part(<String, Object?>{..._claims, 'i': i})}';
          final Uint8List signature = _sign(testKeyA, input);
          if (signature[0] == 0) {
            expect(verifyRs256Jwt('$input.${_b64(signature)}', _googleKeys), {
              ..._claims,
              'i': i,
            });
            token = '$input.${_b64(signature.sublist(1))}';
          }
        }
        expect(token, isNotNull);
        expect(
          () => verifyRs256Jwt(token!, _googleKeys),
          _fails(Rs256JwtFailure.signature),
        );
      },
      timeout: const Timeout(Duration(minutes: 5)),
    );
  });

  group('the encoded block (every forgery is signed with the private key, so '
      'that the public-key operation gives exactly this block)', () {
    final int k = testKeyA.length;
    final List<int> hash = _sha256(_input);

    void refused(List<int> block) {
      expect(block, hasLength(k));
      expect(
        () => verifyRs256Jwt(_forged(block), _googleKeys),
        _fails(Rs256JwtFailure.signature),
      );
    }

    test('the expected block passes this way', () {
      expect(
        verifyRs256Jwt(_forged(_block(k, _sha256Prefix, hash)), _googleKeys),
        _claims,
      );
    });

    test('the DigestInfo of SHA-1', () {
      refused(
        _block(k, _sha1Prefix, crypto.sha1.convert(ascii.encode(_input)).bytes),
      );
      // SHA-1's prefix in front of the SHA-256 hash.
      refused(_block(k, _sha1Prefix, hash));
    });

    test(
      'the DigestInfo of SHA-512, and of SHA-256 without NULL parameters',
      () {
        refused(
          _block(
            k,
            _sha512Prefix,
            crypto.sha512.convert(ascii.encode(_input)).bytes,
          ),
        );
        refused(_block(k, _sha256PrefixWithoutNull, hash));
      },
    );

    test('no DigestInfo: the bare hash', () {
      refused(_block(k, const <int>[], hash));
    });

    test('no FF padding: 00 01 00 DigestInfo hash, then garbage', () {
      for (final int fill in <int>[0x00, 0xff, 0x5a]) {
        refused(<int>[
          0x00, 0x01, 0x00, ..._sha256Prefix, ...hash, //
          ...List<int>.filled(k - 3 - _sha256Prefix.length - hash.length, fill),
        ]);
      }
    });

    test('fewer than 8 FF bytes (and 8, and 100), the rest after the hash', () {
      for (final int ff in <int>[1, 7, 8, 100]) {
        refused(<int>[
          0x00, 0x01, ...List<int>.filled(ff, 0xff), 0x00, //
          ..._sha256Prefix, ...hash,
          ...List<int>.filled(
            k - 3 - ff - _sha256Prefix.length - hash.length,
            0x00,
          ),
        ]);
      }
    });

    test('trailing garbage after the hash', () {
      for (final int extra in <int>[1, 32]) {
        final Uint8List block = _block(k - extra, _sha256Prefix, hash);
        refused(<int>[...block, ...List<int>.filled(extra, 0x00)]);
        refused(<int>[...block, ...List<int>.filled(extra, 0xa5)]);
      }
    });

    test('garbage inside the padding', () {
      final Uint8List block = _block(k, _sha256Prefix, hash);
      refused(Uint8List.fromList(block)..[2] = 0xfe);
      refused(Uint8List.fromList(block)..[100] = 0x00);
      // A zero byte in the padding, as a parser that stops at the first 00 reads the end of it.
      refused(Uint8List.fromList(block)..[10] = 0x00);
    });

    test('another block type, another first byte, another separator', () {
      final Uint8List block = _block(k, _sha256Prefix, hash);
      refused(Uint8List.fromList(block)..[1] = 0x02);
      refused(Uint8List.fromList(block)..[1] = 0x00);
      refused(
        Uint8List.fromList(block)
          ..[k - hash.length - _sha256Prefix.length - 1] = 0xff,
      );
    });

    test('one changed bit of the hash or of the DigestInfo', () {
      final Uint8List block = _block(k, _sha256Prefix, hash);
      refused(Uint8List.fromList(block)..[k - 1] ^= 0x01);
      refused(Uint8List.fromList(block)..[k - hash.length] ^= 0x80);
      refused(Uint8List.fromList(block)..[k - hash.length - 1] ^= 0x01);
    });
  });

  group('the algorithm of the header', () {
    String withAlg(Object? alg, List<int> signature) {
      final String input =
          '${_part(<String, Object?>{'alg': alg, 'kid': _kidA})}.${_part(_claims)}';
      return '$input.${_b64(signature)}';
    }

    test('none, with and without a signature', () {
      final String input =
          '${_part(<String, Object?>{'alg': 'none', 'kid': _kidA})}.${_part(_claims)}';
      // The unsecured JWT that unverifiedJwtClaims reads.
      expect(unverifiedJwtClaims('$input.'), _claims);
      expect(
        () => verifyRs256Jwt('$input.', _googleKeys),
        throwsA(isA<Rs256JwtException>()),
      );
      expect(
        () => verifyRs256Jwt(
          '$input.${_b64(_sign(testKeyA, input))}',
          _googleKeys,
        ),
        _fails(Rs256JwtFailure.header),
      );
      for (final String alg in <String>['None', 'NONE', 'nOnE']) {
        expect(
          () => verifyRs256Jwt(
            withAlg(alg, _sign(testKeyA, _input)),
            _googleKeys,
          ),
          _fails(Rs256JwtFailure.header),
        );
      }
    });

    test('HS256, with the public key as the HMAC secret', () {
      final String input =
          '${_part(<String, Object?>{'alg': 'HS256', 'kid': _kidA})}.${_part(_claims)}';
      for (final List<int> secret in <List<int>>[
        _unsignedBytes(testKeyA.n),
        utf8.encode(jsonEncode(_googleKeys[1])),
        utf8.encode(_googleKeys[1]['n']! as String),
      ]) {
        final List<int> mac = crypto.Hmac(
          crypto.sha256,
          secret,
        ).convert(ascii.encode(input)).bytes;
        expect(
          () => verifyRs256Jwt('$input.${_b64(mac)}', _googleKeys),
          _fails(Rs256JwtFailure.header),
        );
      }
    });

    test('RS512, with a correct RS512 signature of the key', () {
      final String input =
          '${_part(<String, Object?>{'alg': 'RS512', 'kid': _kidA})}.${_part(_claims)}';
      final Uint8List signature = _signBlock(
        testKeyA,
        _block(
          testKeyA.length,
          _sha512Prefix,
          crypto.sha512.convert(ascii.encode(input)).bytes,
        ),
      );
      expect(
        () => verifyRs256Jwt('$input.${_b64(signature)}', _googleKeys),
        _fails(Rs256JwtFailure.header),
      );
    });

    test('RS256 is matched exactly', () {
      for (final Object? alg in <Object?>[
        'rs256',
        'RS256 ',
        'PS256',
        'RS384',
        'ES256',
        '',
        null,
        256,
        <String>['RS256'],
      ]) {
        final String input =
            '${_part(<String, Object?>{'alg': alg, 'kid': _kidA})}.${_part(_claims)}';
        expect(
          () => verifyRs256Jwt(
            '$input.${_b64(_sign(testKeyA, input))}',
            _googleKeys,
          ),
          _fails(Rs256JwtFailure.header),
          reason: '$alg',
        );
      }
    });

    test('a header without alg', () {
      expect(
        () => verifyRs256Jwt(
          _signed(<String, Object?>{'kid': _kidA}, _claims),
          _googleKeys,
        ),
        _fails(Rs256JwtFailure.header),
      );
    });

    test('a header without a kid, or with one that is not a string', () {
      for (final Map<String, Object?> header in <Map<String, Object?>>[
        <String, Object?>{'alg': 'RS256'},
        <String, Object?>{'alg': 'RS256', 'kid': null},
        <String, Object?>{'alg': 'RS256', 'kid': 1},
        <String, Object?>{'alg': 'RS256', 'kid': ''},
      ]) {
        expect(
          () => verifyRs256Jwt(_signed(header, _claims), <Map<String, Object?>>[
            _jwk(testKeyA, _kidA),
            _jwk(testKeyA, ''),
          ]),
          _fails(Rs256JwtFailure.header),
          reason: '$header',
        );
      }
    });

    test('a header with crit is refused: no extension is understood', () {
      expect(
        () => verifyRs256Jwt(
          _signed(<String, Object?>{
            'alg': 'RS256',
            'kid': _kidA,
            'crit': <String>['b64'],
            'b64': false,
          }, _claims),
          _googleKeys,
        ),
        _fails(Rs256JwtFailure.header),
      );
    });
  });

  group('the form of the token', () {
    final List<String> parts = _valid.split('.');

    void malformed(String token, [String? reason]) => expect(
      () => verifyRs256Jwt(token, _googleKeys),
      _fails(Rs256JwtFailure.malformed),
      reason: reason ?? token,
    );

    test('padded base64 in any segment', () {
      // Each with the padding its length asks for, as a lenient decoder accepts it.
      String padded(String s) => base64Url.normalize(s);
      // A member whose length makes the text need padding.
      String needsPadding(Map<String, Object?> json) => <String>['', 'y', 'yy']
          .map((String x) => _part(<String, Object?>{...json, 'x': x}))
          .firstWhere((String part) => part.length % 4 != 0);
      final String header = needsPadding(_header);
      final String claims = needsPadding(_claims);
      expect(padded(header), endsWith('='));
      expect(padded(claims), endsWith('='));
      expect(padded(parts[2]), endsWith('=='));
      String sign(String h, String c) => _b64(_sign(testKeyA, '$h.$c'));

      // Signed over the padded text, so that only the padding can be the reason.
      malformed(
        '${padded(header)}.${parts[1]}.${sign(padded(header), parts[1])}',
        'header',
      );
      malformed(
        '${parts[0]}.${padded(claims)}.${sign(parts[0], padded(claims))}',
        'payload',
      );
      malformed('${parts[0]}.${parts[1]}.${padded(parts[2])}', 'signature');
      malformed('${parts[0]}.${parts[1]}.${parts[2]}%3D%3D', 'escaped padding');
    });

    test('the standard alphabet (+ and /) and whitespace', () {
      final Uint8List signature = _sign(testKeyA, _input);
      final String standard = base64.encode(signature).replaceAll('=', '');
      expect(standard, anyOf(contains('+'), contains('/')));
      malformed('$_input.$standard');
      malformed('$_input.${parts[2]}\n');
      malformed(' $_valid');
      malformed('${parts[0]}.${parts[1]} .${parts[2]}');
    });

    test('a signature whose last character has stray bits', () {
      // 256 bytes are 342 characters, the last one carrying 4 bits of data and 2 that must be 0:
      // another last character would be a second spelling of the same bytes.
      final String last = parts[2][parts[2].length - 1];
      const String alphabet =
          'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
      final String other = alphabet[alphabet.indexOf(last) | 1];
      final String same = alphabet[alphabet.indexOf(last) & ~3];
      expect(same, last, reason: 'the valid token is canonical');
      malformed('$_input.${parts[2].substring(0, parts[2].length - 1)}$other');
    });

    test('an empty signature, and a length no base64 has', () {
      malformed('$_input.');
      malformed('$_input.A');
    });

    test('not three segments', () {
      malformed('');
      malformed('.');
      malformed('..');
      malformed(_input);
      malformed('$_valid.');
      malformed('.$_valid');
      malformed('$_valid.${parts[2]}');
      malformed('${parts[0]}.${parts[1]}.${parts[2]}.${parts[1]}.${parts[2]}');
    });

    test('a header that is not a JSON object', () {
      for (final Object? header in <Object?>[
        <Object?>['RS256'],
        'RS256',
        1,
        null,
        true,
      ]) {
        malformed(_signed(header, _claims), '$header');
      }
      final String notJson = _b64(utf8.encode('{"alg":"RS256","kid":"$_kidA"'));
      malformed(
        '$notJson.${parts[1]}.${_b64(_sign(testKeyA, '$notJson.${parts[1]}'))}',
      );
      final String notUtf8 = _b64(<int>[0xff, 0xfe]);
      malformed(
        '$notUtf8.${parts[1]}.${_b64(_sign(testKeyA, '$notUtf8.${parts[1]}'))}',
      );
      malformed('.${parts[1]}.${_b64(_sign(testKeyA, '.${parts[1]}'))}');
    });

    test('a payload that is not a JSON object, though correctly signed', () {
      for (final Object? claims in <Object?>[
        <Object?>[1],
        'claims',
        1,
        null,
      ]) {
        malformed(_signed(_header, claims), '$claims');
      }
      final String notJson = _b64(utf8.encode('not json'));
      malformed(
        '${parts[0]}.$notJson.${_b64(_sign(testKeyA, '${parts[0]}.$notJson'))}',
      );
      malformed('${parts[0]}..${_b64(_sign(testKeyA, '${parts[0]}.'))}');
    });
  });

  group('keys of other sizes', () {
    test('a 4096-bit key', () {
      expect(testKey4096.n.bitLength, 4096);
      final String token = _signed(_header, _claims, key: testKey4096);
      expect(token.split('.')[2], hasLength(683));
      expect(
        verifyRs256Jwt(token, <Map<String, Object?>>[_jwk(testKey4096, _kidA)]),
        _claims,
      );
    });

    test('an 8192-bit key, the largest, with and without a zero byte in '
        'front of n', () {
      expect(testKey8192.n.bitLength, 8192);
      final String token = _signed(_header, _claims, key: testKey8192);
      final List<int> n = _unsignedBytes(testKey8192.n);
      for (final List<int> bytes in <List<int>>[
        n,
        <int>[0, ...n],
      ]) {
        expect(
          verifyRs256Jwt(token, <Map<String, Object?>>[
            _jwk(testKey8192, _kidA)..['n'] = _b64(bytes),
          ]),
          _claims,
        );
      }
    });

    test('a 2050-bit key: the signature has 257 bytes, the bits rounded up', () {
      expect(testKey2050.n.bitLength, 2050);
      expect(testKey2050.length, 257);
      final String input = '${_part(_header)}.${_part(_claims)}';
      final Uint8List signature = _sign(testKey2050, input);
      expect(signature, hasLength(257));
      final List<Map<String, Object?>> keys = <Map<String, Object?>>[
        _jwk(testKey2050, _kidA),
      ];
      expect(verifyRs256Jwt('$input.${_b64(signature)}', keys), _claims);
      // 256 bytes, as rounding down would ask for: a signature that begins with a zero byte, with
      // that byte cut off.
      String? cut;
      for (int i = 0; i < 4000 && cut == null; i++) {
        final String other =
            '${_part(_header)}.${_part(<String, Object?>{..._claims, 'i': i})}';
        final Uint8List s = _sign(testKey2050, other);
        if (s[0] == 0) {
          cut = '$other.${_b64(s.sublist(1))}';
        }
      }
      expect(cut, isNotNull);
      expect(
        () => verifyRs256Jwt(cut!, keys),
        _fails(Rs256JwtFailure.signature),
      );
    });

    test('n with one zero byte in front is the same key', () {
      final List<int> n = _unsignedBytes(testKeyA.n);
      expect(n, hasLength(256));
      expect(
        verifyRs256Jwt(_valid, <Map<String, Object?>>[
          _jwk(testKeyA, _kidA)..['n'] = _b64(<int>[0, ...n]),
        ]),
        _claims,
      );
    });

    test('n or e with more zero bytes in front is refused', () {
      final List<int> n = _unsignedBytes(testKeyA.n);
      for (final Map<String, Object?> more in <Map<String, Object?>>[
        <String, Object?>{
          'n': _b64(<int>[0, 0, ...n]),
        },
        <String, Object?>{
          'n': _b64(<int>[...List<int>.filled(64, 0), ...n]),
        },
        // 00 00 01 00 01
        <String, Object?>{'e': 'AAABAAE'},
        <String, Object?>{
          'e': _b64(<int>[0, 0, 0, 0, 0, 1, 0, 1]),
        },
      ]) {
        expect(
          () => verifyRs256Jwt(_valid, <Map<String, Object?>>[
            _jwk(testKeyA, _kidA, more: more),
          ]),
          _fails(Rs256JwtFailure.key),
          reason: '$more',
        );
      }
    });

    test('e with one zero byte in front is 65537', () {
      // 00 01 00 01
      expect(
        verifyRs256Jwt(_valid, <Map<String, Object?>>[
          _jwk(testKeyA, _kidA)..['e'] = 'AAEAAQ',
        ]),
        _claims,
      );
    });

    test('an e that only ends in 01 00 01 is refused', () {
      for (final List<int> e in <List<int>>[
        <int>[0x01, 0x01, 0x00, 0x01],
        <int>[0x01, 0x00, 0x01, 0x00, 0x01],
        <int>[0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01],
      ]) {
        expect(
          () => verifyRs256Jwt(_valid, <Map<String, Object?>>[
            _jwk(testKeyA, _kidA)..['e'] = _b64(e),
          ]),
          _fails(Rs256JwtFailure.key),
          reason: '$e',
        );
      }
    });
  });

  group('what the first review found untested', () {
    test('byte 0 of the block must be 00', () {
      // 01 01 FF .. is still below the modulus, so that only the comparison can refuse it.
      final Uint8List block = _block(
        testKeyA.length,
        _sha256Prefix,
        _sha256(_input),
      )..[0] = 0x01;
      expect(_int(block) < testKeyA.n, isTrue);
      expect(
        () => verifyRs256Jwt(_forged(block), _googleKeys),
        _fails(Rs256JwtFailure.signature),
      );
    });

    test('a payload that is not JSON, with a wrong signature, fails for its '
        'signature: nothing of it is parsed first', () {
      for (final List<int> payload in <List<int>>[
        utf8.encode('not json'),
        utf8.encode('[1]'),
        <int>[0xff, 0xfe],
      ]) {
        final String input = '${_part(_header)}.${_b64(payload)}';
        final Uint8List signature = _sign(testKeyA, input)..[17] ^= 0x04;
        expect(
          () => verifyRs256Jwt('$input.${_b64(signature)}', _googleKeys),
          _fails(Rs256JwtFailure.signature),
        );
        // Correctly signed, it is the payload that is refused.
        expect(
          () => verifyRs256Jwt(
            '$input.${_b64(_sign(testKeyA, input))}',
            _googleKeys,
          ),
          _fails(Rs256JwtFailure.malformed),
        );
      }
    });

    test('crit is refused whatever its value', () {
      for (final Object? crit in <Object?>[null, <String>[], false, '']) {
        expect(
          () => verifyRs256Jwt(
            _signed(<String, Object?>{
              'alg': 'RS256',
              'kid': _kidA,
              'crit': crit,
            }, _claims),
            _googleKeys,
          ),
          _fails(Rs256JwtFailure.header),
          reason: '$crit',
        );
      }
    });

    test('the kid is matched exactly: another case is another key', () {
      final List<Map<String, Object?>> keys = <Map<String, Object?>>[
        _jwk(testKeyA, 'Key-A'),
      ];
      expect(
        verifyRs256Jwt(
          _signed(<String, Object?>{'alg': 'RS256', 'kid': 'Key-A'}, _claims),
          keys,
        ),
        _claims,
      );
      for (final String kid in <String>['key-a', 'KEY-A', 'Key-A ', 'Key-a']) {
        expect(
          () => verifyRs256Jwt(
            _signed(<String, Object?>{'alg': 'RS256', 'kid': kid}, _claims),
            keys,
          ),
          _fails(Rs256JwtFailure.unknownKey),
          reason: kid,
        );
      }
      // Both spellings in the set are two keys, not a duplicate.
      expect(
        verifyRs256Jwt(
          _signed(<String, Object?>{'alg': 'RS256', 'kid': 'Key-A'}, _claims),
          <Map<String, Object?>>[_jwk(testKeyB, 'key-a'), ...keys],
        ),
        _claims,
      );
    });
  });

  group('sizes and the byte order mark', () {
    String headerOf(int characters) {
      // 3 bytes are 4 characters: a header of exactly [characters] characters.
      const String start = '{"alg":"RS256","kid":"$_kidA","x":"';
      final String text =
          '$start${'x' * (characters ~/ 4 * 3 - start.length - 2)}"}';
      final String part = _b64(utf8.encode(text));
      expect(part, hasLength(characters));
      return part;
    }

    String signedParts(String header, String payload) =>
        '$header.$payload.${_b64(_sign(testKeyA, '$header.$payload'))}';

    test('a header of 4096 characters is read, one of 4100 is not', () {
      expect(
        verifyRs256Jwt(
          signedParts(headerOf(4096), _part(_claims)),
          _googleKeys,
        ),
        _claims,
      );
      expect(
        () => verifyRs256Jwt(
          signedParts(headerOf(4100), _part(_claims)),
          _googleKeys,
        ),
        _fails(Rs256JwtFailure.malformed),
      );
    });

    test('a deeply nested header is refused before it is parsed', () {
      final String header = _b64(
        utf8.encode(
          '{"alg":"RS256","kid":"$_kidA","x":${'[' * 20000}${']' * 20000}}',
        ),
      );
      expect(
        () => verifyRs256Jwt(signedParts(header, _part(_claims)), _googleKeys),
        _fails(Rs256JwtFailure.malformed),
      );
    });

    test('a token of 32 KiB is read, a longer one is not', () {
      String tokenOf(int length) {
        final String header = _part(_header);
        // The signature has 342 characters.
        final int payload = length - header.length - 2 - 342;
        const String start = '{"sub":"';
        final List<int> bytes = utf8.encode(
          '$start${'x' * (payload ~/ 4 * 3 - start.length - 2)}"}',
        );
        final String token = signedParts(header, _b64(bytes));
        expect(token.length, inInclusiveRange(length - 3, length));
        return token;
      }

      expect(
        verifyRs256Jwt(tokenOf(32 * 1024), _googleKeys)['sub'],
        hasLength(greaterThan(20000)),
      );
      final String long = tokenOf(32 * 1024 + 8);
      expect(long.length, greaterThan(32 * 1024));
      expect(
        () => verifyRs256Jwt(long, _googleKeys),
        _fails(Rs256JwtFailure.malformed),
      );
    });

    test('a byte order mark in front of the header or of the payload', () {
      const List<int> bom = <int>[0xef, 0xbb, 0xbf];
      final String header = _b64(<int>[
        ...bom,
        ...utf8.encode(jsonEncode(_header)),
      ]);
      final String payload = _b64(<int>[
        ...bom,
        ...utf8.encode(jsonEncode(_claims)),
      ]);
      // utf8.decode drops the mark: without the check both would be read.
      expect(
        jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(header)))),
        _header,
      );
      expect(
        () => verifyRs256Jwt(signedParts(header, _part(_claims)), _googleKeys),
        _fails(Rs256JwtFailure.malformed),
      );
      expect(
        () => verifyRs256Jwt(signedParts(_part(_header), payload), _googleKeys),
        _fails(Rs256JwtFailure.malformed),
      );
      expect(unverifiedJwtClaims(signedParts(header, _part(_claims))), isNull);
      expect(unverifiedJwtClaims(signedParts(_part(_header), payload)), isNull);
    });
  });

  group('the failure', () {
    test('says nothing of the token or of the keys', () {
      for (final String token in <String>[
        '${_valid}A',
        _signed(<String, Object?>{'alg': 'HS256', 'kid': _kidA}, _claims),
        _signed(<String, Object?>{
          'alg': 'RS256',
          'kid': 'secret-kid',
        }, _claims),
        '$_input.${_b64(_sign(testKeyB, _input))}',
      ]) {
        try {
          verifyRs256Jwt(token, _googleKeys);
          fail('verified');
        } on Rs256JwtException catch (e) {
          final String text = '$e ${e.message}';
          expect(text, startsWith('Rs256JwtException'));
          expect(text, contains(e.failure.name));
          for (final String part in <String>[
            ...token.split('.'),
            'secret-kid',
            'HS256',
            'jsmith',
          ]) {
            if (part.isNotEmpty) {
              expect(text, isNot(contains(part)));
            }
          }
        }
      }
    });

    test('is an Exception, not an Error', () {
      expect(() => verifyRs256Jwt('x', _googleKeys), throwsA(isA<Exception>()));
    });
  });

  group('rs256EncodedMessage', () {
    test('is 00 01, FF to fill, 00, the DigestInfo of SHA-256, the hash', () {
      final List<int> hash = List<int>.generate(32, (int i) => i + 1);
      final Uint8List block = rs256EncodedMessage(hash, 256)!;
      expect(block, hasLength(256));
      expect(block.sublist(0, 2), <int>[0x00, 0x01]);
      expect(block.sublist(2, 204), everyElement(0xff));
      expect(block[204], 0x00);
      expect(block.sublist(205, 224), _sha256Prefix);
      expect(block.sublist(224), hash);
      expect(block, _block(256, _sha256Prefix, hash));
    });

    test('needs room for 8 FF bytes: 62 bytes at least', () {
      final List<int> hash = List<int>.filled(32, 7);
      final Uint8List smallest = rs256EncodedMessage(hash, 62)!;
      expect(smallest.sublist(2, 10), everyElement(0xff));
      expect(smallest[10], 0x00);
      expect(rs256EncodedMessage(hash, 61), isNull);
      expect(rs256EncodedMessage(hash, 51), isNull);
      expect(rs256EncodedMessage(hash, 0), isNull);
    });

    test('takes a hash of 32 bytes only', () {
      expect(rs256EncodedMessage(List<int>.filled(20, 7), 256), isNull);
      expect(rs256EncodedMessage(List<int>.filled(64, 7), 256), isNull);
    });
  });

  group('rs256SignatureMatches', () {
    test('verifies the RS256 example of RFC 7515, appendix A.2', () {
      // Signed by the RFC's authors, not by this test: the header has no kid, so the whole
      // verifier does not take it.
      const String input =
          'eyJhbGciOiJSUzI1NiJ9'
          '.'
          'eyJpc3MiOiJqb2UiLA0KICJleHAiOjEzMDA4MTkzODAsDQogImh0dHA6Ly9leGFt'
          'cGxlLmNvbS9pc19yb290Ijp0cnVlfQ';
      const String signature =
          'cC4hiUPoj9Eetdgtv3hF80EGrhuB__dzERat0XF9g2VtQgr9PJbu3XOiZj5RZmh7'
          'AAuHIm4Bh-0Qc_lF5YKt_O8W2Fp5jujGbds9uJdbF9CUAr7t1dnZcAcQjbKBYNX4'
          'BAynRFdiuB--f_nZLgrnbyTyWzO75vRK5h6xBArLIARNPvkSjtQBMHlb1L07Qe7K'
          '0GarZRmB_eSN9383LcOLn6_dO--xi12jzDwusC-eOkHWEsqtFZESc6BfI7noOPqv'
          'hJ1phCnvWh6IeYI2w9QOYEUipUTI8np6LbgGY9Fs98rqVt5AXLIhWkWywlVmtVrB'
          'p0igcN_IoypGlUPQGe77Rw';
      const String n =
          'ofgWCuLjybRlzo0tZWJjNiuSfb4p4fAkd_wWJcyQoTbji9k0l8W26mPddxHmfHQp'
          '-Vaw-4qPCJrcS2mJPMEzP1Pt0Bm4d4QlL-yRT-SFd2lZS-pCgNMsD1W_YpRPEwOW'
          'vG6b32690r2jZ47soMZo9wGzjb_7OMg0LOL-bSf63kpaSHSXndS5z5rexMdbBYUs'
          'LA9e-KXBdQOS-UTo7WTBEMa2R2CapHg665xsmtdVMTBQY4uDZlxvb3qCo5ZwKh9k'
          'G4LT6_I5IhlJH7aGhyxXFvUK-DWNmoudF8NAco9_h9iaGNj8q2ethFkMLs91kzk2'
          'PAcDTW9gb54h4FRWyuXpoQ';
      List<int> decode(String s) => base64Url.decode(base64Url.normalize(s));
      final BigInt modulus = _int(decode(n));
      expect(modulus.bitLength, 2048);
      expect(
        rs256SignatureMatches(
          modulus: modulus,
          exponent: BigInt.from(65537),
          data: ascii.encode(input),
          signature: decode(signature),
        ),
        isTrue,
      );
      expect(
        rs256SignatureMatches(
          modulus: modulus,
          exponent: BigInt.from(65537),
          data: ascii.encode('${input}Q'),
          signature: decode(signature),
        ),
        isFalse,
      );
    });
  });
}
