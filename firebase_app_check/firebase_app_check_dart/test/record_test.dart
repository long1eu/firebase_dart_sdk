import 'dart:convert';

import 'package:firebase_app_check_dart/src/app_check_token.dart';
import 'package:firebase_app_check_dart/src/clocks.dart';
import 'package:firebase_app_check_dart/src/token_record.dart';
import 'package:test/test.dart';

const int _now = 1700000000000;
const int _hour = 3600000;
const String _fakeToken = 'FAKE-APP-CHECK-TOKEN';

Clocks _clocks({int wall = _now, Duration mono = const Duration(minutes: 5)}) =>
    Clocks(
      wall: () => DateTime.fromMillisecondsSinceEpoch(wall, isUtc: true),
      elapsed: () => mono,
    );

String _record({
  Object? v = 1,
  Object? token = _fakeToken,
  Object? issuedAt = _now - 1000,
  Object? ttl = _hour,
}) => jsonEncode(<String, Object?>{
  'v': v,
  'token': token,
  'issuedAt': issuedAt,
  'ttl': ttl,
});

void _expectRejected(String value, String reason, {Clocks? clocks}) {
  final RecordParse parse = parseRecord(value, clocks ?? _clocks());
  expect(parse.token, isNull);
  expect(parse.reason, reason);
}

void main() {
  test('encodeRecord then parseRecord gives the same token', () {
    final Clocks clocks = _clocks();
    final SessionToken token = SessionToken(
      token: _fakeToken,
      issuedWall: DateTime.fromMillisecondsSinceEpoch(
        _now - 60000,
        isUtc: true,
      ),
      issuedMono: const Duration(minutes: 4),
      ttl: const Duration(hours: 1),
    );

    final RecordParse parse = parseRecord(encodeRecord(token), clocks);

    expect(parse.reason, isNull);
    expect(parse.token!.token, token.token);
    expect(parse.token!.issuedWall, token.issuedWall);
    expect(parse.token!.ttl, token.ttl);
  });

  test('the record has exactly the four fields of the format', () {
    final SessionToken token = SessionToken(
      token: _fakeToken,
      issuedWall: DateTime.fromMillisecondsSinceEpoch(_now, isUtc: true),
      issuedMono: Duration.zero,
      ttl: const Duration(hours: 1),
    );

    expect(jsonDecode(encodeRecord(token)), <String, Object?>{
      'v': 1,
      'token': _fakeToken,
      'issuedAt': _now,
      'ttl': _hour,
    });
  });

  group('rejected values', () {
    test('too long', () {
      _expectRejected('x' * 16385, 'too long');
      _expectRejected(_record(token: 'a' * 16384), 'too long');
    });

    test('a value of 16384 characters is looked at', () {
      final String padded = '${_record()}${' ' * (16384 - _record().length)}';
      expect(padded.length, 16384);
      expect(parseRecord(padded, _clocks()).token, isNotNull);
    });

    test('not JSON', () {
      _expectRejected('{not json', 'not JSON');
      _expectRejected('', 'not JSON');
      _expectRejected('[1, 2]', 'not JSON');
      _expectRejected('"text"', 'not JSON');
      _expectRejected('null', 'not JSON');
    });

    test('unknown version', () {
      _expectRejected(_record(v: 2), 'unknown version');
      _expectRejected(_record(v: '1'), 'unknown version');
      _expectRejected(_record(v: null), 'unknown version');
      _expectRejected(_record(v: true), 'unknown version');
      _expectRejected('{"token":"$_fakeToken"}', 'unknown version');
    });

    test(
      'a version of 1.0 is not the integer 1',
      () {
        final String value = _record().replaceFirst('"v":1', '"v":1.0');
        expect(value, contains('"v":1.0'));
        _expectRejected(value, 'unknown version');
      },
      skip: identical(1, 1.0)
          ? 'dart2js and dart2wasm cannot tell 1.0 from 1'
          : false,
    );

    test('invalid token', () {
      _expectRejected(_record(token: ''), 'invalid token');
      _expectRejected(_record(token: 'has space'), 'invalid token');
      _expectRejected(_record(token: 'tab\there'), 'invalid token');
      _expectRejected(_record(token: 'café'), 'invalid token');
      _expectRejected(_record(token: 'a' * 8193), 'invalid token');
      _expectRejected(_record(token: 5), 'invalid token');
      _expectRejected(_record(token: null), 'invalid token');
    });

    test('invalid times', () {
      _expectRejected(_record(issuedAt: -1), 'invalid times');
      _expectRejected(_record(issuedAt: 1.5), 'invalid times');
      _expectRejected(_record(issuedAt: null), 'invalid times');
      _expectRejected(_record(issuedAt: 9007199254740992), 'invalid times');
      _expectRejected(_record(ttl: 59999), 'invalid times');
      _expectRejected(_record(ttl: 604800001), 'invalid times');
      _expectRejected(_record(ttl: 0), 'invalid times');
      _expectRejected(_record(ttl: -_hour), 'invalid times');
      _expectRejected(_record(ttl: 90000.5), 'invalid times');
      _expectRejected(_record(ttl: null), 'invalid times');
      _expectRejected(_record(ttl: <int>[_hour]), 'invalid times');
    });

    test('issued in the future', () {
      _expectRejected(_record(issuedAt: _now + 1), 'issued in the future');
      _expectRejected(_record(issuedAt: _now + _hour), 'issued in the future');
    });

    test('expired', () {
      _expectRejected(
        _record(issuedAt: _now - _hour, ttl: _hour),
        recordExpired,
      );
      _expectRejected(_record(issuedAt: _now - 2 * _hour), 'expired');
      expect(recordExpired, 'expired');
    });

    test('the reasons are checked in order', () {
      _expectRejected(
        _record(v: 2, token: '', issuedAt: -1),
        'unknown version',
      );
      _expectRejected(_record(token: '', issuedAt: -1), 'invalid token');
      _expectRejected(_record(issuedAt: _now + _hour, ttl: 1), 'invalid times');
      _expectRejected(
        _record(issuedAt: _now + _hour, ttl: _hour),
        'issued in the future',
      );
    });

    test('no reason carries a part of the value', () {
      const String secret = 'SENTINEL-NEVER-IN-A-REASON';
      final List<String> values = <String>[
        '{"v":1,"token":"$secret","issuedAt":-1,"ttl":$_hour}',
        '{"v":2,"token":"$secret"}',
        '$secret{',
        _record(token: secret, issuedAt: _now + _hour),
        _record(token: secret, issuedAt: _now - 2 * _hour),
      ];
      for (final String value in values) {
        expect(parseRecord(value, _clocks()).reason, isNot(contains(secret)));
      }
    });
  });

  group('bounds', () {
    test('a ttl of 60 000 ms is valid', () {
      final RecordParse parse = parseRecord(
        _record(ttl: 60000, issuedAt: _now - 1000),
        _clocks(),
      );
      expect(parse.token!.ttl, const Duration(milliseconds: 60000));
    });

    test('a ttl of 604 800 000 ms is valid', () {
      final RecordParse parse = parseRecord(
        _record(ttl: 604800000, issuedAt: _now - 1000),
        _clocks(),
      );
      expect(parse.token!.ttl, const Duration(days: 7));
    });

    test('an issuedAt of now is valid', () {
      expect(parseRecord(_record(issuedAt: _now), _clocks()).token, isNotNull);
    });

    test('a record that expires in one millisecond is valid', () {
      expect(
        parseRecord(_record(issuedAt: _now - _hour + 1), _clocks()).token,
        isNotNull,
      );
    });

    test('an issuedAt of 0 is read, and expired', () {
      _expectRejected(_record(issuedAt: 0), 'expired');
    });
  });

  test('the monotonic issue reading makes both clocks agree on the age', () {
    const int ageMs = 90000;
    final Clocks clocks = _clocks(mono: const Duration(minutes: 10));
    final SessionToken token = parseRecord(
      _record(issuedAt: _now - ageMs),
      clocks,
    ).token!;

    expect(token.issuedWall.millisecondsSinceEpoch, _now - ageMs);
    expect(
      clocks.monoNow() - token.issuedMono,
      const Duration(milliseconds: ageMs),
    );
    expect(token.age(clocks), const Duration(milliseconds: ageMs));

    final Clocks later = _clocks(
      wall: _now + 30000,
      mono: const Duration(minutes: 10, seconds: 30),
    );
    expect(token.age(later), const Duration(milliseconds: ageMs + 30000));
  });
}
