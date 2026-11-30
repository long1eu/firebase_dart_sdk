// The compiled function over real sockets: every way to hold a connection, the pages and their headers, the end of
// the process, and what it writes.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

import '../../../secure_flow/secure_flow/test/support/rsa_test_keys.dart';
import 'harness.dart';

/// Claims that fit, and no valid signature: the relay asks for Apple's keys.
String get unsigned {
  String part(Object json) =>
      base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
  return '${part(<String, String>{'alg': 'RS256', 'kid': 'k'})}.'
      '${part(<String, Object>{'iss': 'https://appleid.apple.com', 'aud': 'com.example.web', 'exp': 9999999999})}.AA';
}

String _b64(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

List<int> _bytes(BigInt value, int length) => <int>[
  for (int i = length - 1; i >= 0; i--) ((value >> (8 * i)).toInt()) & 255,
];

/// [unsigned]'s head and claims, signed with RS256.
String signed(TestRsaKey key) {
  final String text = unsigned.substring(0, unsigned.lastIndexOf('.'));
  final List<int> info = <int>[
    ...<int>[0x30, 0x31, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01],
    ...<int>[0x65, 0x03, 0x04, 0x02, 0x01, 0x05, 0x00, 0x04, 0x20],
    ...sha256.convert(ascii.encode(text)).bytes,
  ];
  final List<int> block = <int>[
    0,
    1,
    ...List<int>.filled(key.length - info.length - 3, 255),
    0,
    ...info,
  ];
  final BigInt m = BigInt.parse(
    block.map((int b) => b.toRadixString(16).padLeft(2, '0')).join(),
    radix: 16,
  );
  return '$text.${_b64(_bytes(m.modPow(key.d, key.n), key.length))}';
}

const Map<String, String> constant = <String, String>{
  'cache-control': 'no-store',
  'pragma': 'no-cache',
  'x-content-type-options': 'nosniff',
  'x-frame-options': 'DENY',
  'content-type': 'text/html; charset=utf-8',
  'connection': 'close',
};

/// A page of ours: its headers, and no other.
Matcher page(int status, {String referrer = 'no-referrer'}) => isA<Seen>()
    .having((Seen s) => s.status, 'status', status)
    .having((Seen s) => s.body, 'body', endsWith('</html>'))
    .having(
      (Seen s) =>
          <String, String>{...s.headers}..remove('content-security-policy'),
      'headers',
      <String, String>{
        ...constant,
        'referrer-policy': referrer,
        'x-build': buildId,
      },
    )
    .having(
      (Seen s) => s.headers['content-security-policy'],
      'policy',
      referrer == 'origin'
          ? allOf(
              contains("default-src 'none'"),
              contains('form-action http://127.0.0.1:54321;'),
              contains("frame-ancestors 'none'"),
              contains("script-src 'sha256-"),
              isNot(contains('unsafe')),
            )
          : "default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
    );

void main() {
  tearDownAll(() => scratch.deleteSync(recursive: true));

  group('the real times:', () {
    late Program program;
    setUpAll(() async => program = await Program.start(await compile('real')));
    tearDownAll(() => program.stop());

    // What the runtime of firebase_functions held for four minutes and more, all at once.
    final Map<String, Object> held = <String, Object>{
      'nothing sent': '',
      'a head that stalls': 'POST /apple HTTP/1.1\r\nHost: x\r\nX-A: b',
      for (final String path in <String>[
        'health',
        'quitquitquit',
        'functions.yaml',
      ])
        'POST /__/$path, body withheld': head('POST /__/$path'),
      'a Host that does not parse': head('POST /nope', host: '[['),
      'a path that does not parse': head('POST x'),
      'a path that does not decode': head('POST /%ff'),
      '404, body withheld': head('POST /nope'),
    };
    test('nothing is held: the head for 20 seconds at most, the rest until its '
        'answer', () async {
      final Map<String, Seen> seen = <String, Seen>{};
      await Future.wait(<Future<void>>[
        for (final MapEntry<String, Object> e in held.entries)
          for (final bool drip in <bool>[false, true])
            if (!drip || e.value != '')
              () async {
                seen['${e.key}${drip ? ', dripping' : ''}'] = await ask(
                  program.port,
                  e.value,
                  drip: drip,
                  wait: 24000,
                );
              }(),
      ]);
      expect(<String, Seen>{
        for (final MapEntry<String, Seen> e in seen.entries)
          if (e.value.end == 'open') e.key: e.value,
      }, isEmpty);
    });

    test('a connection that is idle after its answer: is not held', () async {
      final Seen seen = await ask(
        program.port,
        head('GET /apple', length: 0),
        wait: 3000,
      );
      expect(seen.status, 405);
      expect(seen.end, 'closed');
    });

    test('an accepted form that is withheld has 30 seconds, not 2', () async {
      final Seen seen = await ask(
        program.port,
        head('POST /apple'),
        wait: 36000,
      );
      expect(seen, page(408));
      expect(seen.firstMs, inInclusiveRange(29000, 32000));
      expect(seen.end, 'closed');
    });
  });

  group('the pages:', () {
    late Program program;
    late HttpServer apple;
    Future<void> Function(HttpRequest)? keys;
    int asked = 0;
    setUpAll(() async {
      apple = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      apple.listen((HttpRequest r) async {
        asked++;
        await keys!(r);
      });
      program = await Program.start(
        await compile('short', edits: shortTimes),
        fakePort: apple.port,
      );
    });
    tearDownAll(() async {
      await program.stop();
      await apple.close(force: true);
    });

    Future<void> answer(HttpRequest r, String body) async {
      r.response.write(body);
      await r.response.close();
    }

    test('refusals, with a body withheld, come at once', () async {
      for (final (String request, int status) in <(String, int)>[
        (head('POST /nope'), 404),
        (head('POST /__/health'), 404),
        (head('PUT /apple'), 405),
        (head('GET /apple', length: 0), 405),
        (head('POST /apple', type: 'image/png'), 400),
        (head('POST /apple', type: ';;;'), 400),
        (head('POST /apple', type: null), 400),
        (head('POST /apple', length: 65537), 413),
      ]) {
        final Seen seen = await ask(program.port, request);
        expect(seen, page(status), reason: request);
        expect(seen.firstMs, lessThan(500), reason: request);
        expect(seen.ms, lessThan(1900), reason: request);
      }
    });

    test('HEAD has the headers and no body', () async {
      final Seen seen = await ask(program.port, head('HEAD /apple', length: 0));
      expect(seen.status, 405);
      expect(seen.body, '');
      expect(seen.headers['x-build'], buildId);
    });

    test('the body: late, broken off, too large, exactly the limit', () async {
      expect(await ask(program.port, head('POST /apple')), page(408));
      expect(
        await ask(program.port, head('POST /apple'), drip: true),
        page(408),
      );
      expect(
        await ask(
          program.port,
          '${head('POST /apple', length: null)}10001\r\n${'a' * 65537}\r\n',
        ),
        page(413),
      );
      final String form = 'state=$state&error=e&code='.padRight(65536, 'c');
      final Seen whole = await post(program.port, form);
      expect(whole, page(200, referrer: 'origin'));
      // Broken chunk framing after a whole form.
      final String f = 'state=$state&error=e';
      final Seen broken = await ask(
        program.port,
        '${head('POST /apple', length: null)}${f.length.toRadixString(16)}\r\n$f\r\nzz\r\n',
      );
      expect(broken.status, anyOf(isNull, 400));
      expect(
        (await ask(
          program.port,
          '${head('POST /apple', length: f.length, more: <String>['Connection: Upgrade', 'Upgrade: h2c'])}$f',
        )).status,
        400,
      );
    });

    test('the form page: exactly the fields, and its headers', () async {
      final Seen seen = await post(
        program.port,
        'state=$state&code=c.1%22%3C&error=e&user=%7B%22a%22%3A1%7D&other=x',
      );
      expect(seen, page(200, referrer: 'origin'));
      expect(
        seen.body,
        contains('action="http://127.0.0.1:54321/${'A' * 43}"'),
      );
      expect(
        RegExp(
          'name="([^"]*)" value="([^"]*)"',
        ).allMatches(seen.body).map((Match m) => (m[1], m[2])).toList(),
        <(String, String)>[
          ('state', 'b' * 43),
          ('code', 'c.1&quot;&lt;'),
          ('user', '{&quot;a&quot;:1}'),
          ('error', 'e'),
        ],
      );
      expect(seen.headers, isNot(contains('set-cookie')));
    });

    test('a page of the largest form is whole, quotes and all', () async {
      final String f = 'state=$state&error=e&code='.padRight(65536, '"');
      final Seen seen = await post(program.port, f);
      expect(seen, page(200, referrer: 'origin'));
      expect('&quot;'.allMatches(seen.body).length, greaterThan(65000));
    });

    test('a form that comes slowly, within its time, is forwarded', () async {
      final String f = 'state=$state&error=e&code=c';
      final Seen seen = await ask(
        program.port,
        head('POST /apple', length: f.length),
        parts: <(int, List<int>)>[
          (400, latin1.encode(f.substring(0, 10))),
          (400, latin1.encode(f.substring(10))),
        ],
      );
      expect(seen, page(200, referrer: 'origin'));
    });

    test('the state, the claims and the signature are checked', () async {
      expect(await post(program.port, 'state=1.a.b&error=e'), page(400));
      expect(await post(program.port, 'state=$state'), page(400));
      expect(
        await post(program.port, 'state=$state&id_token=a.b.c&code=c'),
        page(400),
      );
      keys = (HttpRequest r) => answer(r, '{"keys":[]}');
      final Seen seen = await post(
        program.port,
        'state=$state&id_token=$unsigned&code=MARK',
      );
      expect(seen, page(400));
      expect(seen.body, contains('not a valid Apple token'));
      expect(seen.body, isNot(contains('MARK')));
      expect(asked, greaterThan(0));
    });

    test('a token that Apple signed is forwarded, with its code; one that '
        'another key signed is not', () async {
      final Program own = await Program.start(
        await compile('signed'),
        fakePort: apple.port,
      );
      addTearDown(own.stop);
      keys = (HttpRequest r) => answer(
        r,
        jsonEncode(<String, Object>{
          'keys': <Object>[
            <String, String>{
              'kty': 'RSA',
              'kid': 'k',
              'alg': 'RS256',
              'use': 'sig',
              'n': _b64(_bytes(testKeyA.n, testKeyA.length)),
              'e': _b64(_bytes(BigInt.from(testKeyA.e), 3)),
            },
          ],
        }),
      );
      final Seen good = await post(
        own.port,
        'state=$state&id_token=${signed(testKeyA)}&code=c.1',
      );
      expect(good, page(200, referrer: 'origin'));
      expect(good.body, contains('name="code" value="c.1"'));
      final Seen forged = await post(
        own.port,
        'state=$state&id_token=${signed(testKeyB)}&code=MARK',
      );
      expect(forged, page(400));
      expect(forged.body, isNot(contains('MARK')));
    });
  });

  test('requests that share a fetch of the keys that fails all get their 502; '
      'keys that hang are given up after 10 s, under the watchdog', () async {
    final HttpServer apple = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final List<HttpRequest> waiting = <HttpRequest>[];
    apple.listen(waiting.add);
    final Program program = await Program.start(
      await compile('keys'),
      fakePort: apple.port,
    );
    addTearDown(() async {
      await program.stop();
      await apple.close(force: true);
    });
    final List<Seen> seen = await Future.wait(<Future<Seen>>[
      for (int i = 0; i < 5; i++)
        post(
          program.port,
          'state=$state&id_token=$unsigned&code=c',
          wait: 15000,
        ),
    ]);
    for (final Seen s in seen) {
      expect(s, page(502));
      expect(s.firstMs, inInclusiveRange(9000, 12500));
    }
    expect(waiting, hasLength(1));
  });

  test('a request that is stuck gets a page from the watchdog', () async {
    final HttpServer apple = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    apple.listen((_) {});
    final Program program = await Program.start(
      await compile('stuck', edits: shortTimes),
      fakePort: apple.port,
    );
    addTearDown(() async {
      await program.stop();
      await apple.close(force: true);
    });
    final Seen seen = await post(
      program.port,
      'state=$state&id_token=$unsigned&code=c',
    );
    expect(seen, page(504));
    expect(seen.firstMs, inInclusiveRange(3500, 5000));
  });

  test('an error of the handler is a page, and its text is not logged', () async {
    final Program program = await Program.start(
      await compile(
        'throws',
        edits: const <Edit>[
          (
            'examples/apple_relay/lib/src/relay.dart',
            "  final Match? state = stateFormat.firstMatch(form['state'] ?? '');",
            "  if (form['state'] == 'boom') throw StateError('MARK');\n"
                "  final Match? state = stateFormat.firstMatch(form['state'] ?? '');",
          ),
        ],
      ),
    );
    addTearDown(program.stop);
    expect(await post(program.port, 'state=boom'), page(500));
    expect(program.output.toString(), contains('StateError'));
    expect(program.output.toString(), isNot(contains('MARK')));
  });

  group('the process:', () {
    late String binary;
    setUpAll(() async => binary = await compile('process'));

    for (final MapEntry<String, Map<String, String>> e
        in <String, Map<String, String>>{
          'no Services ID': <String, String>{'APPLE_SERVICES_ID': ''},
          'a blank Services ID': <String, String>{'APPLE_SERVICES_ID': ' \t'},
          'a path without /': <String, String>{'APPLE_RELAY_PATH': 'MARK'},
          'another function': <String, String>{'FUNCTION_TARGET': 'other'},
          'no Services ID, discovery': <String, String>{
            'APPLE_SERVICES_ID': '',
            'FUNCTIONS_CONTROL_API': 'true',
          },
        }.entries) {
      test('${e.key}: it ends with 64 and never listens', () async {
        final Program program = await Program.start(binary, env: e.value);
        addTearDown(program.stop);
        expect(
          await program.exit.timeout(
            const Duration(seconds: 5),
            onTimeout: () => -1,
          ),
          64,
        );
        expect(program.output.toString(), contains('"event":"configuration"'));
        expect(program.output.toString(), isNot(contains('MARK')));
      });
    }

    test('FUNCTIONS_CONTROL_API with a Services ID changes nothing', () async {
      final Program program = await Program.start(
        binary,
        env: const <String, String>{'FUNCTIONS_CONTROL_API': 'true'},
      );
      addTearDown(program.stop);
      expect(
        await post(program.port, 'state=$state&error=e'),
        page(200, referrer: 'origin'),
      );
      expect(
        await ask(program.port, head('GET /__/functions.yaml', length: 0)),
        page(404),
      );
    });

    test(
      'the token check cannot be turned off, and the path can be set',
      () async {
        final Program program = await Program.start(
          binary,
          env: const <String, String>{
            'APPLE_RELAY_VERIFY_TOKENS': 'false',
            'APPLE_RELAY_PATH': '/sign-in/apple',
          },
        );
        addTearDown(program.stop);
        final String f = 'state=$state&id_token=a.b.c';
        expect(
          await ask(
            program.port,
            '${head('POST /sign-in/apple', length: f.length)}$f',
          ),
          page(400),
        );
        expect(await post(program.port, f), page(404));
      },
    );

    test(
      'SIGTERM: a form under way is forwarded, then it ends with 0',
      () async {
        final Program program = await Program.start(binary);
        addTearDown(program.stop);
        final String f = 'state=$state&error=e&code=c';
        final Future<Seen> seen = ask(
          program.port,
          head('POST /apple', length: f.length),
          parts: <(int, List<int>)>[(1500, latin1.encode(f))],
        );
        await pause(500);
        program.process.kill();
        expect(await seen, page(200, referrer: 'origin'));
        expect(await program.exit.timeout(const Duration(seconds: 10)), 0);
      },
    );

    test('SIGTERM: a form that does not come gets a page, and it ends within '
        '10 s', () async {
      final Program program = await Program.start(binary);
      addTearDown(program.stop);
      final Future<Seen> seen = ask(
        program.port,
        head('POST /apple'),
        wait: 12000,
      );
      await pause(500);
      program.process.kill();
      expect(await seen, page(504));
      expect(await program.exit.timeout(const Duration(seconds: 10)), 0);
    });

    test('nothing of a request is written', () async {
      final Program program = await Program.start(binary);
      addTearDown(program.stop);
      const String mark = 'MARK_7f3a';
      for (final String request in <String>[
        head('POST /%ff?code=$mark'),
        head('POST /apple?code=$mark', host: '[[$mark'),
        head('POST /$mark', length: 0),
        head('GET /apple?code=$mark', length: 0),
        head('POST /apple', type: mark, more: <String>['X-A: $mark']),
        'POST /apple HTTP/1.1\r\nHost: x\r\nContent-Length: $mark\r\n\r\n',
        '$mark $mark $mark\r\n\r\n',
      ]) {
        await ask(program.port, request, wait: 3000);
      }
      await post(program.port, 'state=$state&error=$mark&code=$mark');
      await post(program.port, 'state=$state&id_token=$mark.$mark.$mark');
      await pause(300);
      program.process.kill();
      await program.exit;
      expect(program.output.toString(), isNot(contains(mark)));
      expect(program.output.toString(), isNot(contains('#0')));
    });
  });
}
