// package:secure_flow/crypto.dart: the random string, the comparison without an early exit and the
// unverified claims of a JWT.

import 'dart:collection';
import 'dart:convert';
import 'dart:math';

import 'package:secure_flow/crypto.dart';
import 'package:secure_flow/src/secrets.dart'
    show constantTimeCodeUnitsEqual, unreservedStringFrom;
import 'package:test/test.dart';

const String _alphabet =
    'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~';

/// The code units of a string, counting each read of one.
final class _CountingCodeUnits extends ListBase<int> {
  _CountingCodeUnits(String value) : _units = value.codeUnits;

  final List<int> _units;
  int reads = 0;

  @override
  int get length => _units.length;

  @override
  set length(int _) => throw UnsupportedError('fixed');

  @override
  int operator [](int index) {
    reads++;
    return _units[index];
  }

  @override
  void operator []=(int index, int value) => throw UnsupportedError('fixed');
}

/// A source whose bytes are 0, 1, ... 255, 0, 1, ...: every byte value equally often.
final class _EveryByte implements Random {
  int _next = 0;
  int draws = 0;

  @override
  int nextInt(int max) {
    expect(max, 256, reason: 'only whole bytes are drawn');
    draws++;
    final int value = _next;
    _next = (_next + 1) % 256;
    return value;
  }

  @override
  bool nextBool() => throw UnsupportedError('nextBool');

  @override
  double nextDouble() => throw UnsupportedError('nextDouble');
}

String _part(Object? json) =>
    base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');

String _raw(String text) =>
    base64Url.encode(utf8.encode(text)).replaceAll('=', '');

final String _header = _part(<String, Object?>{'alg': 'RS256', 'kid': 'k'});

void main() {
  group('randomUnreservedString', () {
    test('has the length asked for, 43 by default, of unreserved characters '
        'only', () {
      expect(randomUnreservedString(), hasLength(43));
      for (final int length in <int>[0, 1, 12, 22, 43, 64, 128, 1000]) {
        final String value = randomUnreservedString(length);
        expect(value, hasLength(length));
        expect(RegExp(r'^[A-Za-z0-9._~-]*$').hasMatch(value), isTrue);
      }
    });

    test('a negative length is a RangeError', () {
      expect(() => randomUnreservedString(-1), throwsRangeError);
    });

    test('two values differ, and every character of the alphabet turns up', () {
      expect(randomUnreservedString(), isNot(randomUnreservedString()));
      final Set<int> seen = randomUnreservedString(20000).codeUnits.toSet();
      expect(seen, _alphabet.codeUnits.toSet());
    });

    test('no modulo bias: when every byte value comes equally often, so does '
        'every character', () {
      // 256 byte values give 198 characters (3 of each of the 66); the 58 values from 198 up are
      // drawn again and not mapped onto the first 58 characters.
      final _EveryByte source = _EveryByte();
      final String value = unreservedStringFrom(source, 198 * 10);
      expect(source.draws, 256 * 10 - 58);
      final Map<int, int> counts = <int, int>{};
      for (final int unit in value.codeUnits) {
        counts[unit] = (counts[unit] ?? 0) + 1;
      }
      expect(counts.keys.toSet(), _alphabet.codeUnits.toSet());
      expect(counts.values.toSet(), <int>{30});
    });

    test('the characters of a real draw are spread evenly', () {
      // 66,000 draws: 1,000 expected of each, standard deviation 31. A source that mapped 256
      // values onto 66 with a modulo would give the first 58 characters 1,031 and the last 8 773.
      final Map<int, int> counts = <int, int>{};
      for (final int unit in randomUnreservedString(66000).codeUnits) {
        counts[unit] = (counts[unit] ?? 0) + 1;
      }
      for (final int unit in _alphabet.codeUnits) {
        expect(
          counts[unit],
          inInclusiveRange(800, 1200),
          reason: String.fromCharCode(unit),
        );
      }
    });
  });

  group('constantTimeEquals', () {
    test('equal values are equal, the empty ones too', () {
      expect(constantTimeEquals('', ''), isTrue);
      expect(constantTimeEquals('a', 'a'), isTrue);
      expect(constantTimeEquals('ab' * 32, 'ab' * 32), isTrue);
      expect(constantTimeEquals('é\u{1F600}~', 'é\u{1F600}~'), isTrue);
    });

    test('a difference anywhere is a difference', () {
      final String secret = 'ab' * 32;
      for (int i = 0; i < secret.length; i++) {
        final String other = secret.replaceRange(i, i + 1, 'x');
        expect(constantTimeEquals(other, secret), isFalse, reason: '$i');
        expect(constantTimeEquals(secret, other), isFalse, reason: '$i');
      }
      expect(constantTimeEquals('A', 'a'), isFalse);
      // Code units that differ in the high byte only.
      expect(constantTimeEquals('Ł', 'A'), isFalse);
    });

    test('values of different lengths are never equal: a prefix, a '
        'repetition, the empty value', () {
      for (final (String a, String b) in <(String, String)>[
        ('', 'a'),
        ('', '\u0000'),
        ('abc', 'abcd'),
        // What the wrapped index would compare equal if the lengths were not part of the result.
        ('abab', 'ab'),
        ('aaaa', 'a'),
        ('\u0000', ''),
        ('\u0000\u0000', ''),
        ('abc', ''),
      ]) {
        expect(constantTimeEquals(a, b), isFalse, reason: '"$a" "$b"');
        expect(constantTimeEquals(b, a), isFalse, reason: '"$b" "$a"');
      }
    });

    test('no early exit: every code unit of the received value is read once, '
        'wherever the first difference is and whatever the lengths', () {
      const String secret = 'abcdefghijklmnopqrstuvwxyz012345';
      for (final String received in <String>[
        secret,
        // The first, a middle and the last character differ.
        'Xbcdefghijklmnopqrstuvwxyz012345',
        'abcdefghijklmnopXrstuvwxyz012345',
        'abcdefghijklmnopqrstuvwxyz01234X',
        // All of them differ.
        'X' * 32,
        // Shorter and longer than the secret, with and without a matching start.
        'abc',
        'Xbc',
        '${secret}tail',
        'X${secret}tail',
        secret * 3,
      ]) {
        final _CountingCodeUnits counted = _CountingCodeUnits(received);
        final bool result = constantTimeCodeUnitsEqual(
          counted,
          secret.codeUnits,
        );
        expect(result, received == secret, reason: received);
        expect(counted.reads, received.length, reason: received);
      }
    });

    test('the secret is read once for each code unit of the received value, '
        'so the time does not follow where the values differ', () {
      const String secret = 'abcdefghijklmnopqrstuvwxyz012345';
      for (final String received in <String>[
        secret,
        'X${secret.substring(1)}',
        '${secret.substring(0, 31)}X',
        'abc',
        '${secret}tail',
      ]) {
        final _CountingCodeUnits counted = _CountingCodeUnits(secret);
        constantTimeCodeUnitsEqual(received.codeUnits, counted);
        expect(counted.reads, received.length, reason: received);
      }
    });

    test('an empty secret is not read and equals only the empty value', () {
      final _CountingCodeUnits received = _CountingCodeUnits('abc');
      expect(constantTimeCodeUnitsEqual(received, const <int>[]), isFalse);
      expect(received.reads, 3);
      expect(constantTimeCodeUnitsEqual(const <int>[], const <int>[]), isTrue);
    });
  });

  group('unverifiedJwtClaims', () {
    test('returns the claims of a JWT, whatever its signature says', () {
      final Map<String, Object?> claims = <String, Object?>{
        'iss': 'https://issuer.example',
        'nonce': 'n',
        'exp': 1,
        'nested': <String, Object?>{
          'list': <Object?>[1, 'two', null],
        },
        'name': 'Zoë \u{1F600}',
      };
      expect(unverifiedJwtClaims('$_header.${_part(claims)}.c2ln'), claims);
      // Not verified: a signature of anything, or none (an unsecured JWT), reads the same.
      expect(
        unverifiedJwtClaims('$_header.${_part(claims)}.not-the-signature'),
        claims,
      );
      expect(
        unverifiedJwtClaims(
          '${_part(<String, Object?>{'alg': 'none'})}.${_part(claims)}.',
        ),
        claims,
      );
      expect(
        unverifiedJwtClaims('$_header.${_part(<String, Object?>{})}.s'),
        <String, Object?>{},
      );
    });

    test('every payload length decodes without padding', () {
      for (int length = 0; length < 9; length++) {
        final Map<String, Object?> claims = <String, Object?>{
          'a': 'x' * length,
        };
        expect(
          unverifiedJwtClaims('$_header.${_part(claims)}.s'),
          claims,
          reason: '$length',
        );
      }
    });

    test('not three segments is not a JWT', () {
      final String payload = _part(<String, Object?>{'nonce': 'n'});
      for (final String token in <String>[
        '',
        'abc',
        '.',
        '..',
        payload,
        '$_header.$payload',
        '$payload.sig',
        '$_header.$payload.sig.more',
        // A JWE has five segments.
        '$_header.$payload.a.b.c',
        '$_header..sig',
        '.$payload.sig',
      ]) {
        expect(unverifiedJwtClaims(token), isNull, reason: token);
      }
    });

    test('bad base64url is not a JWT', () {
      final String payload = _part(<String, Object?>{'nonce': 'n'});
      // A payload whose encoding uses both - and _, to make the standard alphabet's variant.
      final String urlOnly = _part(<String, Object?>{'a': 'ûÿþ>>>???'});
      expect(urlOnly, allOf(contains('-'), contains('_')));
      expect(unverifiedJwtClaims('$_header.$urlOnly.s'), isNotNull);
      final String padded = base64Url.encode(
        utf8.encode(jsonEncode(<String, Object?>{'nonce': 'ab'})),
      );
      expect(padded, endsWith('='));
      for (final String bad in <String>[
        '!!!!',
        'a',
        // One character more than a whole group: no padding completes it.
        '${payload}A',
        padded,
        padded.replaceAll('=', '%3D'),
        padded.replaceAll('=', '%3d'),
        urlOnly.replaceAll('-', '+').replaceAll('_', '/'),
        ' $payload',
        '$payload ',
        '$payload\n',
        '${payload.substring(0, 4)}\n${payload.substring(4)}',
      ]) {
        expect(unverifiedJwtClaims('$_header.$bad.s'), isNull, reason: bad);
        expect(unverifiedJwtClaims('$bad.$payload.s'), isNull, reason: bad);
      }
      // The signature is not decoded, but it has to look like one.
      for (final String signature in <String>[
        's=',
        's g',
        '+/',
        's\n',
        '%3D',
      ]) {
        expect(
          unverifiedJwtClaims('$_header.$payload.$signature'),
          isNull,
          reason: signature,
        );
      }
    });

    test('a payload that is not JSON is not a JWT', () {
      for (final String text in <String>[
        'not json',
        '{',
        '{"nonce": "n"',
        '{"nonce": "n"} trailing',
        "{'nonce': 'n'}",
        '',
      ]) {
        expect(
          unverifiedJwtClaims('$_header.${_raw(text)}.s'),
          isNull,
          reason: text,
        );
      }
      // Bytes that are not UTF-8.
      final String latin1 = base64Url
          .encode(<int>[0x7b, 0x22, 0xe9, 0x22, 0x3a, 0x31, 0x7d])
          .replaceAll('=', '');
      expect(unverifiedJwtClaims('$_header.$latin1.s'), isNull);
    });

    test('a payload that is JSON but not an object is not a JWT', () {
      for (final Object? json in <Object?>[
        null,
        true,
        1,
        1.5,
        'nonce',
        <Object?>[],
        <Object?>[
          <String, Object?>{'nonce': 'n'},
        ],
      ]) {
        expect(
          unverifiedJwtClaims('$_header.${_part(json)}.s'),
          isNull,
          reason: '$json',
        );
      }
    });

    test('a header that is not a JSON object is not a JWT', () {
      final String payload = _part(<String, Object?>{'nonce': 'n'});
      for (final String header in <String>[
        'header',
        _raw('not json'),
        _part(<Object?>[]),
        _part('RS256'),
        _part(null),
      ]) {
        expect(
          unverifiedJwtClaims('$header.$payload.s'),
          isNull,
          reason: header,
        );
      }
    });

    test('a repeated claim reads as its last value', () {
      expect(
        unverifiedJwtClaims('$_header.${_raw('{"nonce":"a","nonce":"b"}')}.s'),
        <String, Object?>{'nonce': 'b'},
      );
    });
  });
}
