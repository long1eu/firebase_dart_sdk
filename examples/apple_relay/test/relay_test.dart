// The relay against a fake Apple: keys of a throwaway RSA key made at run time (nothing secret is
// committed), served by a MockClient as Apple's JWKS.

import 'dart:async';
import 'dart:convert';
import 'dart:io' show File;
import 'dart:math';
import 'dart:typed_data';

import 'package:apple_relay/apple_relay.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

const String servicesId = 'com.example.app.web';

final Random _random = Random(20261129);

BigInt _randomBits(int bits) {
  BigInt value = BigInt.zero;
  for (int i = 0; i < bits ~/ 8; i++) {
    value = (value << 8) | BigInt.from(_random.nextInt(256));
  }
  // The two highest bits set: the product of two such primes has twice their bits, never one less.
  return value | (BigInt.from(3) << (bits - 2)) | BigInt.one;
}

bool _isProbablePrime(BigInt n) {
  const List<int> small = <int>[2, 3, 5, 7, 11, 13, 17, 19, 23, 29, 31, 37];
  for (final int p in small) {
    if (n % BigInt.from(p) == BigInt.zero) {
      return n == BigInt.from(p);
    }
  }
  BigInt d = n - BigInt.one;
  int s = 0;
  while (d.isEven) {
    d >>= 1;
    s++;
  }
  for (final int a in small) {
    BigInt x = BigInt.from(a).modPow(d, n);
    if (x == BigInt.one || x == n - BigInt.one) {
      continue;
    }
    bool composite = true;
    for (int i = 1; i < s; i++) {
      x = x.modPow(BigInt.two, n);
      if (x == n - BigInt.one) {
        composite = false;
        break;
      }
    }
    if (composite) {
      return false;
    }
  }
  return true;
}

/// A throwaway RSA key pair.
final class TestKey {
  TestKey(this.kid, [int bits = 2048]) {
    BigInt prime() {
      while (true) {
        final BigInt c = _randomBits(bits ~/ 2);
        if (_isProbablePrime(c) && (c - BigInt.one).gcd(e) == BigInt.one) {
          return c;
        }
      }
    }

    final BigInt p = prime();
    BigInt q;
    do {
      q = prime();
    } while (q == p);
    n = p * q;
    d = e.modInverse((p - BigInt.one) * (q - BigInt.one));
  }

  final String kid;
  final BigInt e = BigInt.from(65537);
  late final BigInt n;
  late final BigInt d;

  int get length => (n.bitLength + 7) ~/ 8;

  Uint8List sign(List<int> data) {
    const List<int> prefix = <int>[
      0x30, 0x31, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, //
      0x04, 0x02, 0x01, 0x05, 0x00, 0x04, 0x20,
    ];
    final List<int> digest = sha256.convert(data).bytes;
    final int padding = length - prefix.length - digest.length - 3;
    final List<int> encoded = <int>[
      0, 1, ...List<int>.filled(padding, 0xff), 0, ...prefix, ...digest, //
    ];
    return _bytes(_int(encoded).modPow(d, n), length);
  }

  Map<String, String> get jwk => <String, String>{
    'kty': 'RSA',
    'kid': kid,
    'use': 'sig',
    'alg': 'RS256',
    'n': _b64(_bytes(n, length)),
    'e': _b64(_bytes(e, 3)),
  };
}

BigInt _int(List<int> bytes) =>
    bytes.fold(BigInt.zero, (BigInt v, int b) => (v << 8) | BigInt.from(b));

Uint8List _bytes(BigInt value, int length) {
  final Uint8List out = Uint8List(length);
  for (int i = length - 1; i >= 0; i--) {
    out[i] = (value & BigInt.from(0xff)).toInt();
    value >>= 8;
  }
  return out;
}

String _b64(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

String _segment(Object json) => _b64(utf8.encode(jsonEncode(json)));

final TestKey appleKey = TestKey('apple-1');
final TestKey otherKey = TestKey('apple-1');
final TestKey rotatedKey = TestKey('apple-2');

/// Stands for "no override" in [token], whose `rawExp: null` leaves `exp` out.
const Object _defaultExp = Object();

/// An ID token signed by [key] with these claims.
String token({
  TestKey? key,
  String? kid,
  String alg = 'RS256',
  Object? iss = appleIssuer,
  Object? aud = servicesId,
  Duration expiresIn = const Duration(minutes: 10),
  DateTime? now,
  int? exp,
  Object? rawExp = _defaultExp,
}) {
  final TestKey signer = key ?? appleKey;
  final int t = (now ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000;
  final String signed =
      '${_segment(<String, String>{'alg': alg, 'kid': kid ?? signer.kid})}.'
      '${_segment(<String, Object?>{'iss': iss, 'aud': aud, 'sub': '001.abc', if (rawExp != null) 'exp': identical(rawExp, _defaultExp) ? exp ?? t + expiresIn.inSeconds : rawExp, 'nonce': 'ab' * 32})}';
  return '$signed.${_b64(signer.sign(ascii.encode(signed)))}';
}

final String path = 'A' * 43;
final String secret = 'b-_' * 14 + 'c';

String get state => '54321.$path.$secret';

/// The fake Apple JWKS endpoint, counting its requests.
final class FakeApple {
  FakeApple(this.keys);

  List<TestKey> keys;
  int fetches = 0;
  String cacheControl = 'max-age=3600';

  http.Client get client => MockClient((http.Request request) async {
    expect(request.url, appleKeysUrl);
    fetches++;
    return http.Response(
      jsonEncode(<String, Object?>{
        'keys': <Object?>[for (final TestKey k in keys) k.jwk],
      }),
      200,
      headers: <String, String>{'cache-control': cacheControl},
    );
  });
}

Request post(
  Map<String, String> fields, {
  String target = '/apple',
  String contentType = 'application/x-www-form-urlencoded',
  String? rawBody,
}) => Request(
  'POST',
  Uri.parse('https://apple-relay.example.com$target'),
  headers: <String, String>{'content-type': contentType},
  body: rawBody ?? Uri(queryParameters: fields).query,
);

/// The hidden fields of the form of [html].
Map<String, String> hiddenFields(String html) => <String, String>{
  for (final Match m in RegExp(
    r'<input type="hidden" name="([^"]*)" value="([^"]*)">',
  ).allMatches(html))
    m[1]!: m[2]!
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&amp;', '&'),
};

/// The relay without a server: `answerApple` with the parts of a request, for whoever has a server of his own.
Handler pure(
  RelayConfig config, {
  AppleKeys? keys,
  http.Client? client,
  DateTime Function()? now,
}) {
  final AppleKeys appleKeys = keys ?? AppleKeys(client!);
  return (Request request) async {
    final RelayPage page = await answerApple(
      config,
      keys: appleKeys,
      now: now ?? DateTime.now,
      method: request.method,
      path: '/${request.url.path}',
      headers: request.headersAll,
      query: request.url.query,
      body: Uint8List.fromList(
        await request.read().expand((List<int> c) => c).toList(),
      ),
    );
    return Response(
      page.status,
      body: page.html,
      headers: <String, String>{
        ...RelayPage.constantHeaders,
        'content-security-policy': page.contentSecurityPolicy,
        'referrer-policy': page.referrerPolicy,
      },
    );
  };
}

typedef Make =
    Handler Function(
      RelayConfig config, {
      AppleKeys? keys,
      http.Client? client,
      DateTime Function()? now,
    });

void main() {
  group('the handler:', () => cases(relayHandler));
  group('the function:', () => cases(pure));
  group('the function alone:', alone);
}

/// What only a caller with a server of its own can get wrong.
void alone() {
  final RelayConfig config = RelayConfig(servicesId: servicesId);
  final Uint8List form = utf8.encode('state=$state&error=e');
  Future<RelayPage> ask({
    String method = 'POST',
    String path = '/apple',
    List<String> type = const <String>['application/x-www-form-urlencoded'],
    List<String> length = const <String>[],
    String query = '',
    Uint8List? body,
  }) => answerApple(
    config,
    keys: AppleKeys(MockClient((_) async => fail('a fetch'))),
    now: DateTime.now,
    method: method,
    path: path,
    headers: <String, List<String>>{
      'content-type': type,
      'content-length': length,
    },
    query: query,
    body: body ?? form,
  );

  test('the media type', () async {
    for (final String type in <String>[
      'application/x-www-form-urlencoded',
      'Application/X-WWW-Form-URLEncoded',
      ' application/x-www-form-urlencoded ; charset=utf-8',
    ]) {
      expect((await ask(type: <String>[type])).status, 200, reason: type);
    }
    for (final List<String> type in <List<String>>[
      <String>[],
      <String>['', 'application/x-www-form-urlencoded'],
      <String>[
        'application/x-www-form-urlencoded',
        'application/x-www-form-urlencoded',
      ],
      <String>['application/x-www-form-urlencoded, text/plain'],
      <String>['application/x-www-form-urlencodedx'],
      <String>['text/plain; application/x-www-form-urlencoded'],
      <String>['application/x-www-form-urlencoded;\r\nx'],
      <String>[';;;'],
    ]) {
      expect((await ask(type: type)).status, 400, reason: '$type');
    }
  });

  test(
    'path, method and length; a body over the limit even when nothing was declared',
    () async {
      for (final String path in <String>[
        '',
        '/',
        'apple',
        '/apple/',
        '/Apple',
      ]) {
        expect((await ask(path: path)).status, 404, reason: path);
      }
      for (final String method in <String>['GET', 'post', 'HEAD', '']) {
        expect((await ask(method: method)).status, 405, reason: method);
      }
      expect((await ask(length: <String>['65536'])).status, 200);
      for (final List<String> l in <List<String>>[
        <String>['65537'],
        <String>['1', '65537'],
      ]) {
        expect((await ask(length: l)).status, 413);
      }
      expect((await ask(body: Uint8List(maxBodyBytes + 1))).status, 413);
      expect(
        (await ask(
          body: utf8.encode('state=$state&error='.padRight(maxBodyBytes, 'e')),
        )).status,
        200,
      );
    },
  );

  test('the query changes nothing, and is nowhere on the page', () async {
    final RelayPage page = await ask(
      query: 'state=1.a.b&code=MARK&error=MARK&id_token=MARK',
    );
    expect(page.status, 200);
    expect(page.html, (await ask()).html);
    expect(
      (await ask(query: 'state=$state&error=e', body: Uint8List(0))).status,
      400,
    );
  });

  test(
    'nothing is kept between requests: the same request, the same page',
    () async {
      final RelayPage first = await ask();
      for (int i = 0; i < 3; i++) {
        await ask(body: utf8.encode('state=$state&error=other&code=c'));
        expect((await ask()).html, first.html);
      }
    },
  );

  test('every problem is a page that allows nothing', () {
    for (final int status in <int>[400, 404, 405, 408, 413, 500, 504]) {
      final RelayPage page = relayProblem(status);
      expect(page.status, status);
      expect(page.html, startsWith('<!doctype html>'));
      expect(page.html, endsWith('</html>'));
      expect(page.referrerPolicy, 'no-referrer');
      expect(
        page.contentSecurityPolicy,
        "default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
      );
    }
    expect(RelayPage.constantHeaders, <String, String>{
      'content-type': 'text/html; charset=utf-8',
      'cache-control': 'no-store',
      'x-content-type-options': 'nosniff',
      'x-frame-options': 'DENY',
    });
  });

  test('what it decides needs no server: no shelf, no dart:io', () {
    final String source = File('lib/src/relay.dart').readAsStringSync();
    expect(
      RegExp(
        r"^(?:import|export) '([^']+)'",
        multiLine: true,
      ).allMatches(source).map((Match m) => m[1]).toSet(),
      <String>{
        'dart:async',
        'dart:convert',
        'dart:typed_data',
        'package:crypto/crypto.dart',
        'package:http/http.dart',
        'package:secure_flow/crypto.dart',
      },
    );
    expect(source, isNot(contains('Timer')));
    expect(RegExp(r'\.timeout\(').allMatches(source), hasLength(1));
  });
}

void cases(Make relayHandler) {
  late FakeApple apple;
  late Handler handler;
  late DateTime keysClock;

  setUp(() {
    apple = FakeApple(<TestKey>[appleKey]);
    keysClock = DateTime.now();
    handler = relayHandler(
      RelayConfig(servicesId: servicesId),
      keys: AppleKeys(apple.client, now: () => keysClock),
    );
  });

  Future<Response> call(Request request) async => handler(request);

  test(
    'a good answer: a form to 127.0.0.1:<port>/<path> with the secret as state',
    () async {
      final String idToken = token();
      final Response response = await call(
        post(<String, String>{
          'state': state,
          'id_token': idToken,
          'code': 'c.1',
          'user': '{"name":{"firstName":"Ada"}}',
          'extra': 'dropped',
        }),
      );
      expect(response.statusCode, 200);
      final String html = await response.readAsString();
      expect(
        html,
        contains('<form method="post" action="http://127.0.0.1:54321/$path">'),
      );
      expect(hiddenFields(html), <String, String>{
        'state': secret,
        'id_token': idToken,
        'code': 'c.1',
        'user': '{"name":{"firstName":"Ada"}}',
      });
      expect(html, contains('Return to the app'));
      expect(response.headers['cache-control'], 'no-store');
      // The form must reach the app with the relay's Origin. Measured in Chrome (https page ->
      // http://127.0.0.1 form, top-level): no-referrer and the strict-* policies send
      // `Origin: null`, which the listener refuses; `origin` sends the origin and nothing more;
      // unsafe-url would put the full URL in the Referer.
      expect(response.headers['referrer-policy'], 'origin');
      expect(
        response.headers['referrer-policy'],
        isNot(
          anyOf(<String>[
            'no-referrer',
            'strict-origin',
            'strict-origin-when-cross-origin',
            'no-referrer-when-downgrade',
            'unsafe-url',
          ]),
        ),
      );
      expect(response.headers['x-content-type-options'], 'nosniff');
      final String csp = response.headers['content-security-policy']!;
      expect(csp, startsWith("default-src 'none'; script-src 'sha256-"));
      expect(csp, contains('form-action http://127.0.0.1:54321;'));
      expect(csp, contains("frame-ancestors 'none'"));
      // The hash allows exactly the page's script.
      final String script = RegExp(
        r'<script>(.*)</script>',
      ).firstMatch(html)![1]!;
      expect(
        csp,
        contains(
          "'sha256-${base64.encode(sha256.convert(utf8.encode(script)).bytes)}'",
        ),
      );
      expect(html, isNot(contains('extra')));
    },
  );

  test('values are escaped for attributes', () async {
    const String user = '"><script>alert(1)</script>\'&';
    final Response response = await call(
      post(<String, String>{'state': state, 'id_token': token(), 'user': user}),
    );
    final String html = await response.readAsString();
    expect(html, isNot(contains('<script>alert')));
    expect(
      html,
      contains('&quot;&gt;&lt;script&gt;alert(1)&lt;/script&gt;&#39;&amp;'),
    );
    expect(hiddenFields(html)['user'], user);
    expect(RegExp('<script>').allMatches(html), hasLength(1));
  });

  test('the person\'s cancel is forwarded without a token', () async {
    final Response response = await call(
      post(<String, String>{
        'state': state,
        'error': 'user_cancelled_authorize',
      }),
    );
    expect(response.statusCode, 200);
    expect(hiddenFields(await response.readAsString()), <String, String>{
      'state': secret,
      'error': 'user_cancelled_authorize',
    });
    expect(apple.fetches, 0);
  });

  test(
    'a GET (or any other method) is a 405 with the same headers and no echo',
    () async {
      for (final String method in <String>['GET', 'HEAD', 'PUT']) {
        final Response response = await call(
          Request(
            method,
            Uri.parse(
              'https://apple-relay.example.com/apple?state=$state&id_token=t',
            ),
          ),
        );
        expect(response.statusCode, 405, reason: method);
        final String body = await response.readAsString();
        expect(body, isNot(contains(state)));
        expect(body, isNot(contains('id_token')));
        expect(response.headers['cache-control'], 'no-store');
        expect(response.headers['referrer-policy'], 'no-referrer');
        expect(response.headers['x-content-type-options'], 'nosniff');
        expect(response.headers['x-frame-options'], 'DENY');
        final String csp = response.headers['content-security-policy']!;
        expect(csp, startsWith("default-src 'none'"));
        expect(csp, contains("base-uri 'none'"));
        expect(csp, contains("form-action 'none'"));
        expect(csp, contains("frame-ancestors 'none'"));
      }
    },
  );

  test('the form page denies framing and base changes too', () async {
    final Response response = await call(
      post(<String, String>{'state': state, 'id_token': token()}),
    );
    expect(response.headers['x-frame-options'], 'DENY');
    expect(
      response.headers['content-security-policy'],
      contains("base-uri 'none'"),
    );
  });

  group('refused, with no echo of the input', () {
    for (final String bad in <String>[
      '',
      '54321.$path',
      '54321.$path.$secret.x',
      '54321.${'A' * 42}.$secret',
      '54321.$path.${'b' * 44}',
      '54321.$path.${'b' * 42}~',
      '54321.${'A' * 42}..$secret',
      '123.$path.$secret',
      '123456.$path.$secret',
      '1023.$path.$secret',
      '65536.$path.$secret',
      '99999.$path.$secret',
      'abcde.$path.$secret',
      '54321.$path.$secret\n',
      '54321.${'A' * 40}%2F.$secret',
    ]) {
      test('state "$bad"', () async {
        final Response response = await call(
          post(<String, String>{'state': bad, 'id_token': token()}),
        );
        expect(response.statusCode, 400);
        final String html = await response.readAsString();
        expect(html, isNot(contains('127.0.0.1')));
        if (bad.isNotEmpty) {
          expect(html, isNot(contains(bad)));
        }
      });
    }

    test(
      'another path, another method, not a form, too large, not decodable',
      () async {
        expect(
          (await call(
            post(<String, String>{'state': state}, target: '/other'),
          )).statusCode,
          404,
        );
        expect(
          (await call(
            Request('PUT', Uri.parse('https://apple-relay.example.com/apple')),
          )).statusCode,
          405,
        );
        expect(
          (await call(
            post(<String, String>{
              'state': state,
              'id_token': token(),
            }, contentType: 'text/plain'),
          )).statusCode,
          400,
        );
        expect(
          (await call(
            post(
              const <String, String>{},
              rawBody: 'state=$state&id_token=${'a' * (70 * 1024)}',
            ),
          )).statusCode,
          413,
        );
        expect(
          (await call(
            post(
              const <String, String>{},
              rawBody: 'state=$state&id_token=%FF%',
            ),
          )).statusCode,
          400,
        );
        expect(
          (await call(post(<String, String>{'state': state}))).statusCode,
          400,
        );
      },
    );
  });

  test('a streamed body without a Content-Length is capped too', () async {
    final Response response = await call(
      Request(
        'POST',
        Uri.parse('https://apple-relay.example.com/apple'),
        headers: <String, String>{
          'content-type': 'application/x-www-form-urlencoded',
        },
        body: Stream<List<int>>.fromIterable(<List<int>>[
          utf8.encode('state=$state&error=x&pad='),
          List<int>.filled(maxBodyBytes, 0x61),
        ]),
      ),
    );
    expect(response.statusCode, 413);
  });

  group('the ID token is checked against Apple\'s keys', () {
    for (final ({String name, String Function() make}) c
        in <({String name, String Function() make})>[
          (
            name: 'signed by another key with the same kid',
            make: () => token(key: otherKey),
          ),
          (name: 'an unknown kid', make: () => token(key: rotatedKey)),
          (
            name: 'Apple\'s key under an unknown kid',
            make: () => token(kid: 'not-a-key-of-apple'),
          ),
          (name: 'alg none', make: () => token(alg: 'none')),
          (name: 'HS256', make: () => token(alg: 'HS256')),
          (
            name: 'another issuer',
            make: () => token(iss: 'https://evil.example'),
          ),
          (
            name: 'another audience',
            make: () => token(aud: 'com.example.other'),
          ),
          (
            name: 'an audience list',
            make: () => token(aud: <String>[servicesId]),
          ),
          (
            name: 'expired beyond the skew',
            make: () => token(expiresIn: const Duration(seconds: -90)),
          ),
          (
            name: 'a changed payload',
            make: () {
              final List<String> parts = token().split('.');
              return '${parts[0]}.${_segment(<String, Object?>{'iss': appleIssuer, 'aud': servicesId, 'exp': 9999999999, 'nonce': 'x'})}.${parts[2]}';
            },
          ),
          (name: 'not a JWT', make: () => 'abc'),
          (
            name: 'a truncated signature',
            make: () {
              final String t = token();
              return t.substring(0, t.length - 4);
            },
          ),
        ]) {
      test('${c.name}: 400, nothing forwarded', () async {
        final Response response = await call(
          post(<String, String>{'state': state, 'id_token': c.make()}),
        );
        expect(response.statusCode, 400);
        expect(await response.readAsString(), isNot(contains('127.0.0.1')));
      });
    }

    test('a token without exp, or with one that is no number: 400', () async {
      for (final Object? exp in <Object?>[null, '9999999999', true]) {
        final Response response = await call(
          post(<String, String>{
            'state': state,
            'id_token': token(rawExp: exp),
          }),
        );
        expect(response.statusCode, 400, reason: '$exp');
      }
    });

    test('a bad token is refused even when it comes with an error', () async {
      final Response response = await call(
        post(<String, String>{
          'state': state,
          'error': 'user_cancelled_authorize',
          'id_token': token(key: otherKey),
        }),
      );
      expect(response.statusCode, 400);
    });

    test('a huge exp does not overflow into the past', () async {
      final Response response = await call(
        post(<String, String>{
          'state': state,
          'id_token': token(exp: 4611686018427387904),
        }),
      );
      expect(response.statusCode, 200);
    });

    test('a correct signature of a 1024-bit key: 400', () async {
      final TestKey weak = TestKey('apple-weak', 1024);
      apple.keys = <TestKey>[appleKey, weak];
      expect(
        (await call(
          post(<String, String>{'state': state, 'id_token': token()}),
        )).statusCode,
        200,
      );
      final Response response = await call(
        post(<String, String>{'state': state, 'id_token': token(key: weak)}),
      );
      expect(response.statusCode, 400);
      expect(await response.readAsString(), isNot(contains('127.0.0.1')));
    });

    test('a token with padded base64: 400', () async {
      final List<String> parts = token().split('.');
      expect(parts[2].length % 4, isNot(0));
      final Response response = await call(
        post(<String, String>{
          'state': state,
          'id_token':
              '${parts[0]}.${parts[1]}.${base64Url.normalize(parts[2])}',
        }),
      );
      expect(response.statusCode, 400);
    });

    test('after a failed key fetch, no refetch for a while', () async {
      int fetches = 0;
      DateTime clock = DateTime.now();
      final Handler failing = relayHandler(
        RelayConfig(servicesId: servicesId),
        keys: AppleKeys(
          MockClient((_) async {
            fetches++;
            return http.Response('down', 503);
          }),
          now: () => clock,
        ),
      );
      Future<int> attempt() async => (await failing(
        post(<String, String>{'state': state, 'id_token': token()}),
      )).statusCode;
      expect(
        <int>[await attempt(), await attempt(), await attempt()],
        <int>[502, 502, 502],
      );
      expect(fetches, 1);
      clock = clock.add(const Duration(seconds: 11));
      expect(await attempt(), 502);
      expect(fetches, 2);
    });

    test('expired within the skew: forwarded', () async {
      final Response response = await call(
        post(<String, String>{
          'state': state,
          'id_token': token(expiresIn: const Duration(seconds: -30)),
        }),
      );
      expect(response.statusCode, 200);
    });

    test('the keys are cached; an unknown kid refetches them once', () async {
      await call(post(<String, String>{'state': state, 'id_token': token()}));
      await call(post(<String, String>{'state': state, 'id_token': token()}));
      expect(apple.fetches, 1);
      apple.keys = <TestKey>[appleKey, rotatedKey];
      // Within a minute of the fetch an unknown kid does not refetch.
      expect(
        (await call(
          post(<String, String>{
            'state': state,
            'id_token': token(key: rotatedKey),
          }),
        )).statusCode,
        400,
      );
      expect(apple.fetches, 1);
      keysClock = keysClock.add(const Duration(minutes: 2));
      final Response rotated = await call(
        post(<String, String>{
          'state': state,
          'id_token': token(key: rotatedKey),
        }),
      );
      expect(rotated.statusCode, 200);
      expect(apple.fetches, 2);
      // Unknown kids again within the minute: no more fetches.
      await call(
        post(<String, String>{'state': state, 'id_token': token(kid: 'nope')}),
      );
      await call(
        post(<String, String>{'state': state, 'id_token': token(kid: 'nope2')}),
      );
      expect(apple.fetches, 2);
    });

    test('max-age=0 keeps the keys for 5 minutes all the same', () async {
      apple.cacheControl = 'max-age=0';
      Future<int> signIn() async => (await call(
        post(<String, String>{'state': state, 'id_token': token()}),
      )).statusCode;
      expect(<int>[await signIn(), await signIn()], <int>[200, 200]);
      expect(apple.fetches, 1);
      keysClock = keysClock.add(const Duration(minutes: 4, seconds: 59));
      expect(await signIn(), 200);
      expect(apple.fetches, 1);
      keysClock = keysClock.add(const Duration(seconds: 2));
      expect(await signIn(), 200);
      expect(apple.fetches, 2);
    });

    test('a key set larger than 64 KiB: 502, nothing forwarded', () async {
      final Handler flooded = relayHandler(
        RelayConfig(servicesId: servicesId),
        keys: AppleKeys(
          MockClient(
            (_) async => http.Response(
              jsonEncode(<String, Object?>{
                'keys': <Object?>[appleKey.jwk],
                'filler': 'x' * maxKeysBytes,
              }),
              200,
            ),
          ),
        ),
      );
      final Response response = await flooded(
        post(<String, String>{'state': state, 'id_token': token()}),
      );
      expect(response.statusCode, 502);
      expect(await response.readAsString(), isNot(contains('127.0.0.1')));
    });

    test('Apple\'s keys unreachable: 502, nothing forwarded', () async {
      final Handler failing = relayHandler(
        RelayConfig(servicesId: servicesId),
        keys: AppleKeys(MockClient((_) async => http.Response('down', 503))),
      );
      final Response response = await failing(
        post(<String, String>{'state': state, 'id_token': token()}),
      );
      expect(response.statusCode, 502);
      expect(await response.readAsString(), isNot(contains('127.0.0.1')));
    });

    test(
      'with the check turned off (debugging only), any token is forwarded',
      () async {
        final Handler off = relayHandler(
          RelayConfig(servicesId: servicesId, verifyTokens: false),
          keys: AppleKeys(apple.client),
        );
        final Response response = await off(
          post(<String, String>{'state': state, 'id_token': 'not-checked'}),
        );
        expect(response.statusCode, 200);
        expect(apple.fetches, 0);
      },
    );
  });

  test('nothing is printed', () async {
    final List<String> printed = <String>[];
    await runZoned(
      () async {
        final String idToken = token();
        await call(
          post(<String, String>{
            'state': state,
            'id_token': idToken,
            'code': 'c',
          }),
        );
        await call(post(<String, String>{'state': 'bad', 'id_token': idToken}));
        await call(
          post(<String, String>{
            'state': state,
            'id_token': token(key: otherKey),
          }),
        );
      },
      zoneSpecification: ZoneSpecification(
        print: (Zone self, ZoneDelegate parent, Zone zone, String line) =>
            printed.add(line),
      ),
    );
    expect(printed, isEmpty);
  });

  test('the configuration', () {
    final RelayConfig config = RelayConfig.fromEnvironment(<String, String>{
      'APPLE_SERVICES_ID': servicesId,
    });
    expect(config.path, '/apple');
    expect(config.verifyTokens, isTrue);
    final RelayConfig other = RelayConfig.fromEnvironment(<String, String>{
      'APPLE_SERVICES_ID': servicesId,
      'APPLE_RELAY_PATH': '/sign-in/apple',
      'APPLE_RELAY_VERIFY_TOKENS': 'false',
    });
    expect(other.path, '/sign-in/apple');
    expect(other.verifyTokens, isFalse);
    expect(
      () => RelayConfig.fromEnvironment(const <String, String>{}),
      throwsStateError,
    );
    expect(
      () => RelayConfig(servicesId: servicesId, path: 'apple'),
      throwsArgumentError,
    );
  });

  test('a configured path', () async {
    final Handler custom = relayHandler(
      RelayConfig(servicesId: servicesId, path: '/sign-in/apple'),
      keys: AppleKeys(apple.client),
    );
    expect(
      (await custom(
        post(<String, String>{
          'state': state,
          'id_token': token(),
        }, target: '/sign-in/apple'),
      )).statusCode,
      200,
    );
    expect(
      (await custom(
        post(<String, String>{'state': state, 'id_token': token()}),
      )).statusCode,
      404,
    );
  });
}
