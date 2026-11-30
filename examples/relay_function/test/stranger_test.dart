// The functions exactly as they are deployed, against those who have no valid token: whatever is sent, and
// however little, is answered by us and ended.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';

import 'package:test/test.dart';

import 'harness.dart';

/// A token of the right shape, with a key id nobody has.
String shaped() {
  final int now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  String part(Object o) =>
      base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
  return '${part(<String, Object>{'alg': 'RS256', 'typ': 'JWT', 'kid': 'k'})}.'
      '${part(<String, Object>{
        'sub': 'x',
        'aud': <String>['projects/123', 'projects/demo-test'],
        'iss': 'https://firebaseappcheck.googleapis.com/123',
        'iat': now - 60,
        'exp': now + 3000,
      })}.${'A' * 342}';
}

void main() {
  for (final Relay relay in relays) {
    group(relay.name, () {
      late String binary;
      late RefusingProxy proxy;
      late Program program;
      setUpAll(() async {
        binary = await compile(relay, 'asis');
        proxy = await RefusingProxy.start();
      });
      tearDownAll(() => proxy.close());
      setUp(() async {
        proxy
          ..calls = 0
          ..delay = const Duration(milliseconds: 600);
        program = await Program.start(relay, binary, proxy: proxy.port);
      });
      tearDown(() => program.stop());

      for (final (String path, int status) in <(String, int)>[
        (relay.path, 401),
        ('/', 404),
        ('/other', 404),
        ('/__/health', 404),
        ('/__/quitquitquit', 404),
        ('/__/functions.yaml', 404),
        ('${relay.path}/', 404),
        ('/${relay.function}', 404),
      ]) {
        test('$path: a body that does not come holds nothing', () async {
          final List<(String, Future<Seen>)> all = <(String, Future<Seen>)>[
            for (final (String name, String h) in <(String, String)>[
              ('none of it', head(path)),
              ('none, GET', head(path, method: 'GET')),
              ('some', '${head(path)}aa'),
              ('some, text', '${head(path, type: 'text/plain')}aa'),
              ('a chunk', '${head(path, length: null)}5\r\naa'),
              ('too much', head(path, length: 1 << 30)),
              ('a bad token', head(path, app: secret, user: secret)),
            ])
              (name, ask(program.port, h)),
            ('a drip', ask(program.port, head(path, length: 5000), drip: true)),
          ];
          for (final (String name, Future<Seen> seen) in all) {
            final Seen s = await seen;
            expect(s.end, isNot('open'), reason: name);
            expect(s.ms, lessThan(2500), reason: name);
            // At once, not with the end of the linger.
            expect(s.firstMs, lessThan(700), reason: name);
            final int wanted = switch (name) {
              _ when status == 404 => 404,
              'none, GET' => 405,
              'some, text' => 415,
              'too much' => 413,
              _ => status,
            };
            expect(s.status, wanted, reason: name);
            expect(headersOf(s)['x-build'], 'dev', reason: name);
          }
        });
        test('$path: every method is answered by us', () async {
          for (final String method in <String>[
            'GET',
            'HEAD',
            'OPTIONS',
            'PUT',
            'DELETE',
            'TRACE',
          ]) {
            final Seen s = await ask(
              program.port,
              head(
                path,
                method: method,
                length: 0,
                more: 'Origin: https://a.b\r\n',
              ),
            );
            expect(s.status, status == 404 ? 404 : 405, reason: method);
            expect(headersOf(s).keys.toSet(), <String>{
              'connection',
              'cache-control',
              'pragma',
              'x-content-type-options',
              'x-build',
              'content-length',
              'content-type',
              if (s.status == 405) 'allow',
            }, reason: method);
            expect(s.end, 'closed');
          }
        });
      }

      test('odd targets and headers: refused, and nothing is logged', () async {
        final int before = '\n'.allMatches('${program.output}').length;
        for (final (String h, int status) in <(String, int)>[
          (head('${relay.path}?api_secret=$secret', length: 0), 401),
          (head('${relay.path}?a=%ff', length: 0), 400),
          (head('http://x${relay.path}', length: 0), 404),
          (head('http://x:y@z${relay.path}', length: 0), 404),
          (head('/${relay.path}', length: 0), 404),
          (head('*', length: 0, method: 'OPTIONS'), 404),
          (head(relay.path, length: 0, type: 'nonsense'), 415),
          (head(relay.path, length: 0, type: 'a/b; c'), 415),
          (head(relay.path, length: 0, app: '', user: ''), 401),
          (
            head(
              relay.path,
              length: 0,
              app: 'a',
              more: 'X-Firebase-AppCheck: b\r\n',
            ),
            401,
          ),
        ]) {
          final Seen s = await ask(program.port, h);
          expect(s.status, status, reason: h);
        }
        await pause(100);
        expect('\n'.allMatches('${program.output}').length, before);
        expect(proxy.calls, 0);
      });

      test(
        'requests that share a key fetch that fails are all answered',
        () async {
          final List<Seen> all = await Future.wait(<Future<Seen>>[
            for (int i = 0; i < 5; i++)
              ask(
                program.port,
                '${head(relay.path, app: shaped(), user: shaped(), length: 2)}{}',
                wait: 20000,
              ),
          ]);
          expect(all.map((Seen s) => s.status), everyElement(503));
          expect(all.map((Seen s) => s.ms), everyElement(lessThan(3000)));
          expect(
            all.map((Seen s) => headersOf(s)['retry-after']),
            everyElement('30'),
          );
          expect(proxy.calls, lessThanOrEqualTo(2), reason: 'shared');
        },
      );

      test(
        'a flood of stalled requests, and of large ones: served, and small',
        () async {
          final List<Future<Seen>> all = <Future<Seen>>[
            for (int i = 0; i < 250; i++) ...<Future<Seen>>[
              ask(program.port, '${head(relay.path)}aa', wait: 9000),
              ask(program.port, head('/__/health', method: 'GET'), wait: 9000),
              ask(
                program.port,
                '${head(relay.path, length: relay.cap)}${'a' * 20000}',
                wait: 9000,
              ),
            ],
          ];
          await pause(300);
          final Seen s = await ask(program.port, head(relay.path, length: 0));
          expect(s.status, 401);
          expect(await program.rss, lessThan(200));
          final List<Seen> seen = await Future.wait(all);
          expect(seen.map((Seen s) => s.end), isNot(contains('open')));
        },
      );

      test('half a head, or none: cut by 21 s', () async {
        final List<Seen> all = await Future.wait(<Future<Seen>>[
          ask(program.port, '', wait: 22000),
          ask(program.port, 'POST ${relay.path} HT', wait: 22000),
          ask(
            program.port,
            'POST /__/health HTTP/1.1\r\nHost: x\r\nX-A',
            wait: 22000,
          ),
        ]);
        expect(all.map((Seen s) => s.end), isNot(contains('open')));
      });

      test('SIGTERM with stalled requests: 0, soon', () async {
        for (final String path in <String>[relay.path, '/__/health']) {
          unawaited(ask(program.port, '${head(path)}aa').then((_) {}));
        }
        await pause(200);
        program.process.kill();
        expect(
          await program.process.exitCode.timeout(const Duration(seconds: 3)),
          0,
        );
      });

      test('what clients break off writes no line', () async {
        final int before = '\n'.allMatches('${program.output}').length;
        for (int i = 0; i < 20; i++) {
          for (final String how in <String>['close', 'rst', 'shutdown']) {
            unawaited(
              ask(
                program.port,
                head(relay.path),
                leave: how,
                after: 5,
              ).then((_) {}),
            );
          }
        }
        await pause(2500);
        expect('\n'.allMatches('${program.output}').length, before);
      });
    });
  }
}
