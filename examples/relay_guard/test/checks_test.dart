// The checks without a server. What the middleware does with them is in relay_guard_test.dart.
@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:relay_guard/relay_guard.dart';
import 'package:test/test.dart';

void main() {
  final DateTime now = DateTime.utc(2026, 12);
  const Map<String, List<String>> json = <String, List<String>>{
    'content-type': <String>['application/json; charset=utf-8'],
  };

  Object? head(
    GuardChecks checks, {
    String method = 'POST',
    String path = 'errors',
    Map<String, List<String>> headers = json,
    int? length,
  }) {
    final (:Tokens? tokens, :Refusal? refusal) = checks.head(
      method: method,
      path: path,
      headers: headers,
      contentLength: length,
    );
    expect(tokens == null, refusal != null);
    return refusal?.status ?? tokens;
  }

  Map<String, List<String>> tokens({List<String>? app, List<String>? user}) =>
      <String, List<String>>{
        ...json,
        'x-firebase-appcheck': ?app,
        'authorization': ?user,
      };

  test('the head: the path, the method, the type, the length', () {
    final GuardChecks checks = GuardChecks(
      path: 'errors',
      requireAppCheck: false,
      maxBodyBytes: 10,
    );
    expect(head(checks, path: 'other', method: 'GET'), 404);
    expect(head(checks, method: 'GET', headers: const {}), 405);
    for (final List<String>? type in <List<String>?>[
      null,
      <String>[],
      <String>[''],
      <String>['text/plain'],
      <String>['nonsense'],
      <String>['application/json', 'text/plain'],
    ]) {
      expect(
        head(checks, headers: <String, List<String>>{'content-type': ?type}),
        415,
        reason: '$type',
      );
    }
    expect(head(checks, length: 11), 413);
    expect(head(checks, length: 10), (appCheck: null, idToken: null));
    expect(head(GuardChecks(requireAppCheck: false), path: 'any'), (
      appCheck: null,
      idToken: null,
    ));
  });

  test('the tokens: what is required, and twice is not never', () {
    final GuardChecks both = GuardChecks(requireUser: true);
    expect(head(both), 401);
    expect(head(both, headers: tokens(app: <String>['a'])), 401);
    expect(head(both, headers: tokens(user: <String>['Bearer u'])), 401);
    expect(
      head(
        both,
        headers: tokens(app: <String>[''], user: <String>['Bearer u']),
      ),
      401,
    );
    expect(
      head(
        both,
        headers: tokens(app: <String>['a'], user: <String>['Basic u']),
      ),
      401,
    );
    expect(
      head(
        both,
        headers: tokens(app: <String>['a'], user: <String>['Bearer u']),
      ),
      (appCheck: 'a', idToken: 'u'),
    );
    final GuardChecks none = GuardChecks(requireAppCheck: false);
    expect(
      head(
        none,
        headers: tokens(
          app: <String>['a', 'b'],
          user: <String>['Bearer u', 'Bearer v'],
        ),
      ),
      (appCheck: 'a, b', idToken: 'u, Bearer v'),
    );
  });

  test('what the verifier throws', () {
    final GuardChecks checks = GuardChecks();
    final Refusal no = checks.notVerified(const CallerRejected('x'));
    expect((no.status, no.retryAfterSeconds), (401, null));
    final Refusal broken = checks.notVerified(StateError('SECRETMARKER'));
    expect((broken.status, broken.retryAfterSeconds), (503, 30));
    expect(broken.reason, 'could not check the tokens (StateError)');
  });

  for (final (
        String name,
        GuardChecks checks,
        Caller caller,
        Tokens other,
        int most,
      )
      in <(String, GuardChecks, Caller, Tokens, int)>[
        (
          'in all',
          GuardChecks(maxPerMinute: 2),
          const Caller(),
          (appCheck: 'b', idToken: null),
          2,
        ),
        (
          'per app',
          GuardChecks(maxPerAppPerMinute: 3),
          const Caller(appId: '1'),
          (appCheck: 'b', idToken: null),
          3,
        ),
        (
          'per user',
          GuardChecks(maxPerCallerPerMinute: 4),
          const Caller(uid: 'u'),
          (appCheck: 'b', idToken: 'u'),
          4,
        ),
        (
          'per token',
          GuardChecks(maxPerCallerPerMinute: 5),
          const Caller(),
          (appCheck: 'a', idToken: null),
          5,
        ),
        (
          'per address',
          GuardChecks(maxPerCallerPerMinute: 6),
          const Caller(),
          (appCheck: null, idToken: null),
          6,
        ),
      ]) {
    test('the limit $name: so many, and again after a minute', () {
      int admitted(DateTime at) {
        int n = 0;
        for (int i = 0; i < 10; i++) {
          final Tokens t = name == 'per token' || name == 'per address'
              ? other
              : (appCheck: 'a$i', idToken: null);
          final Refusal? full = checks.admit(
            caller,
            t,
            now: at,
            address: InternetAddress('2001:db8::$i'),
          );
          n += full == null ? 1 : 0;
          if (full != null) {
            expect((full.status, full.retryAfterSeconds), (429, 60));
          }
        }
        return n;
      }

      expect(admitted(now), most);
      expect(admitted(now.add(const Duration(seconds: 59))), 0);
      expect(admitted(now.add(const Duration(seconds: 60))), most);
    });
  }

  test('the body', () {
    final GuardChecks checks = GuardChecks(maxBodyBytes: 10);
    expect(checks.body(Uint8List(10)), isNull);
    expect(checks.body(Uint8List(11))?.status, 413);
  });

  test('nothing of a server, a stream, a timer or a clock is in them', () {
    final String source = File('lib/src/checks.dart').readAsStringSync();
    expect(
      RegExp(
        "^import '([^']*)'( show [^;]*)?;",
        multiLine: true,
      ).allMatches(source).map((RegExpMatch m) => '${m[1]}${m[2] ?? ''}'),
      <String>[
        'dart:convert',
        'dart:io show InternetAddress, InternetAddressType',
        'dart:typed_data',
        'package:crypto/crypto.dart',
        'package:http_parser/http_parser.dart',
        'caller.dart',
      ],
    );
    expect(
      source,
      isNot(matches(RegExp(r'Timer|Stream|Future|await|async|DateTime\.now'))),
    );
  });
}
