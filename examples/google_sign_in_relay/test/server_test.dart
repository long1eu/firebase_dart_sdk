// The server: what holds a connection, floods, memory, how the process ends, and what it prints.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'harness.dart';

/// Faults that only a bug could bring, each behind a path of its own.
const List<Edit> faults = <Edit>[
  ('bin/server.dart', 'relay.handle,', 'faulty(relay.handle),'),
  (
    'bin/server.dart',
    'void main() => guardProcess(',
    r'''
Future<Answer> Function(Exchange) faulty(Future<Answer> Function(Exchange) next) => (x) async {
  switch (x.path) {
    case '/throw': throw StateError('MARK');
    case '/future': await Future<void>.delayed(const Duration(milliseconds: 20), () => throw StateError('MARK'));
    case '/unawaited':
      Future<void>.delayed(const Duration(milliseconds: 20), () => throw StateError('MARK')).hashCode;
      await Completer<void>().future;
    case '/after': Timer(const Duration(milliseconds: 300), () => throw StateError('MARK'));
    case '/hang': await Completer<void>().future;
    case '/late':
      final body = await Future<void>.delayed(const Duration(milliseconds: 400)).then((_) => x.read());
      return Answer.json(200, {'status': body.refusal, 'bytes': body.refusal == null ? body.bytes.length : 0});
    case '/await':
      await Future<void>.delayed(const Duration(milliseconds: 400));
      return next(x);
  }
  return next(x);
};

void main() => guardProcess(''',
  ),
  (
    'lib/src/relay.dart',
    "path != '/googlesigninrelay'",
    "path != '/googlesigninrelay' && path != '/await'",
  ),
];

Future<int> rss(int pid) async => int.parse(
  '${(await Process.run('ps', <String>['-o', 'rss=', '-p', '$pid'])).stdout}'
      .trim(),
);

void main() {
  late FakeGoogle google;
  late String binary;
  late String faulty;
  setUpAll(() async {
    google = await FakeGoogle.start();
    binary = await compile('server');
    faulty = await compile('faulty', edits: faults);
  });
  tearDownAll(() async {
    await _one?.stop();
    await google.stop();
    expect('$allOutput', isNot(contains('PLANTED')));
    expect('$allOutput', isNot(contains('MARK')));
    scratch.deleteSync(recursive: true);
  });
  setUp(
    () => google
      ..requests.clear()
      ..connections = 0
      ..closed = 0
      ..answer = FakeGoogle.ok,
  );
  Future<Program> start(String b, {Map<String, String> env = const {}}) async {
    final Program p = await Program.start(b, google: google, env: env);
    addTearDown(p.stop);
    expect(p.ended, isNull, reason: 'it runs: ${p.output}');
    return p;
  }

  group('a body that stalls gets its answer, and the connection ends', () {
    final Map<String, (int, String)> heads = <String, (int, String)>{
      '403': (403, head(more: <String>['Origin: x'])),
      '404': (404, head(path: '/nope')),
      '405': (405, head(method: 'PUT')),
      '405 to a HEAD': (405, head(method: 'HEAD')),
      '405 to a GET': (405, head(method: 'GET')),
      '413': (413, head(length: 8193)),
      '413 huge': (413, head(length: 1 << 40)),
      '415': (415, head(type: 'text/html')),
      '/__/health': (404, head(path: '/__/health')),
      '/__/quitquitquit': (404, head(path: '/__/quitquitquit')),
      'GET /__/health': (404, head(path: '/__/health', method: 'GET')),
      '/__/functions.yaml': (404, head(path: '/__/functions.yaml')),
      '//': (404, head(path: '//')),
      'the Host does not parse': (408, head(host: '[::')),
      'Expect: 100-continue': (
        408,
        head(more: <String>['Expect: 100-continue']),
      ),
      'the body expected': (408, head()),
      'the body expected, encoded path': (408, head(path: '/%2e%2e/')),
    };
    heads.forEach((String name, (int, String) c) {
      for (final (String how, String h, List<(int, List<int>)> parts, bool drip)
          in <(String, String, List<(int, List<int>)>, bool)>[
            ('nothing', c.$2, const [], false),
            ('some', c.$2, <(int, List<int>)>[(50, utf8.encode('{"a'))], false),
            ('a drip', c.$2, const [], true),
            if (c.$1 != 413)
              (
                'a chunk that never ends',
                '${c.$2.replaceFirst(RegExp(r'Content-Length: \d+'), 'Transfer-Encoding: chunked')}5\r\nabc',
                const [],
                false,
              ),
          ]) {
        test('$name, $how sent', () async {
          final Program p = await _shared(binary, google);
          final Seen s = await ask(
            p.port,
            h,
            parts: parts,
            drip: drip,
            wait: 6000,
          );
          expect(s.status, c.$1, reason: '$s');
          expect(s.ours, isTrue, reason: '$s');
          // `dart:io` closes a HEAD at once: there is no linger.
          final bool isHead = name.contains('HEAD');
          if (c.$1 == 408) {
            expect(s.firstMs, inInclusiveRange(1800, 2600), reason: '$s');
            expect(s.ms, lessThan(3800), reason: '$s');
          } else {
            expect(s.firstMs, lessThan(400), reason: '$s');
            expect(
              s.ms,
              inInclusiveRange(drip || isHead ? 0 : 800, 1800),
              reason: 'the linger of 1 s: $s',
            );
          }
          expect(s.end, isNot('open'));
        });
      }
    });
    test('429: the address is over its rate', () async {
      final Program p = await start(binary);
      for (int i = 0; i < 121; i++) {
        await post(p.port, '{}', from: '198.51.100.1');
      }
      final Seen s = await ask(p.port, head(from: '198.51.100.1'));
      expect(
        (s.status, s.ours, s.end != 'open'),
        (429, true, true),
        reason: '$s',
      );
      expect(s.firstMs, lessThan(300));
    });
    test('unparseable request lines', () async {
      final Program p = await start(binary);
      for (final String h in <String>[
        'POST http://[:: HTTP/1.1\r\nHost: x\r\nContent-Length: 8000\r\n\r\n',
        'x\r\n\r\n',
        '\x16\x03\x01',
        'POST  HTTP/1.1\r\n\r\n',
      ]) {
        final Seen s = await ask(p.port, h, wait: h.length < 5 ? 25000 : 4000);
        expect(s.end, isNot('open'), reason: '$h $s');
      }
      expect((await post(p.port, refresh())).status, 200);
    });
    test(
      'nothing sent, stalled headers, dripped headers: cut within 21 s',
      () async {
        final Program p = await start(binary);
        final Socket dripping = await Socket.connect('127.0.0.1', p.port);
        dripping.done.ignore();
        final Completer<void> cut = Completer<void>();
        dripping.listen(
          (_) {},
          onDone: cut.complete,
          onError: (_) => cut.isCompleted ? null : cut.complete(),
        );
        dripping.write('POST / HTTP/1.1\r\nx: ');
        final Timer t = Timer.periodic(const Duration(milliseconds: 200), (_) {
          try {
            dripping.write('y');
          } on Object {
            /* gone */
          }
        });
        addTearDown(t.cancel);
        final List<Seen> all = await Future.wait(<Future<Seen>>[
          ask(p.port, '', wait: 22000),
          ask(p.port, 'POST / HTTP/1.1\r\nHost: x\r\nX: ', wait: 22000),
        ]);
        for (final Seen s in all) {
          expect(s.end, isNot('open'), reason: '$s');
          expect(s.ms, inInclusiveRange(9000, 21000));
        }
        await cut.future.timeout(const Duration(seconds: 2));
      },
    );
    test('after an answer the connection closes at once', () async {
      final Program p = await start(binary);
      final Seen s = await post(
        p.port,
        refresh(),
        more: <String>['Connection: keep-alive'],
      );
      expect((s.status, s.end, s.ms < 1000), (200, 'closed', true));
    });
    test(
      'a client that never reads its answer, or leaves, is not kept',
      () async {
        final Program p = await start(binary);
        for (int i = 0; i < 200; i++) {
          final Socket s = await Socket.connect('127.0.0.1', p.port);
          s.done.ignore();
          s.write(head());
          s.destroy();
        }
        expect((await post(p.port, refresh())).status, 200);
        expect(p.ended, isNull);
      },
    );
  });

  group('a body that is here before it is asked for', () {
    final String body = jsonEncode(refresh());
    test('complete: whole', () async {
      final Program p = await start(faulty);
      final Seen s = await ask(
        p.port,
        '${head(path: '/late', length: 100)}${'a' * 100}',
      );
      expect(s.body, '{"status":null,"bytes":100}', reason: '$s');
    });
    test('partial, the rest after: whole', () async {
      final Program p = await start(faulty);
      final Seen s = await ask(
        p.port,
        '${head(path: '/late', length: 100)}${'a' * 60}',
        parts: <(int, List<int>)>[(800, List<int>.filled(40, 97))],
      );
      expect(s.body, '{"status":null,"bytes":100}', reason: '$s');
    });
    test('partial, the rest never: 408', () async {
      final Program p = await start(faulty);
      final Seen s = await ask(
        p.port,
        '${head(path: '/late', length: 100)}${'a' * 60}',
        wait: 5000,
      );
      expect(s.body, '{"status":408,"bytes":0}', reason: '$s');
    });
    test('over the cap, complete, chunked: 413', () async {
      final Program p = await start(faulty);
      final Seen s = await ask(
        p.port,
        '${head(path: '/late', length: null)}2001\r\n${'a' * 0x2001}\r\n0\r\n\r\n',
      );
      expect(s.body, '{"status":413,"bytes":0}', reason: '$s');
    });
    test('over the cap and unfinished, in two parts: 413', () async {
      final Program p = await start(faulty);
      final Seen s = await ask(
        p.port,
        '${head(path: '/late', length: null)}1000\r\n${'a' * 0x1000}\r\n',
        parts: <(int, List<int>)>[
          (150, utf8.encode('2000\r\n${'b' * 0x1fff}')),
        ],
      );
      expect(s.body, '{"status":413,"bytes":0}', reason: '$s');
    });
    test('broken off before it is asked for: 400', () async {
      final Program p = await start(faulty);
      await ask(
        p.port,
        '${head(path: '/await', length: 8000)}$body',
        halfClose: true,
      );
      await ask(
        p.port,
        '${head(path: '/await', length: null)}${body.length.toRadixString(16)}\r\n$body\r\n',
        halfClose: true,
      );
      await pause(800);
      expect(google.connections, 0);
    });
    test('in the relay itself: what Google gets is the whole of it', () async {
      final Program p = await start(faulty);
      final Map<String, Object?> sent = exchange();
      final String text = jsonEncode(sent);
      for (final List<(int, List<int>)> parts in <List<(int, List<int>)>>[
        const [],
        <(int, List<int>)>[(600, utf8.encode(text.substring(50)))],
      ]) {
        google.requests.clear();
        final Seen s = await ask(
          p.port,
          '${head(path: '/await', length: text.length)}${parts.isEmpty ? text : text.substring(0, 50)}',
          parts: parts,
        );
        expect(s.status, 200, reason: '$s');
        expect(
          Uri.splitQueryString(
            google.requests.single.split('\r\n\r\n').last,
          )['code'],
          sent['code'],
        );
      }
    });
  });

  group('a body that was aborted is never taken for whole', () {
    final String body = jsonEncode(refresh());
    final Map<String, String> bodies = <String, String>{
      'declared 8000, two bytes': '${head(path: '/PATH')}ab',
      'declared, a whole request and one byte missing':
          '${head(path: '/PATH', length: body.length + 1)}$body',
      'chunked, whole but for the last chunk':
          '${head(path: '/PATH', length: null)}${body.length.toRadixString(16)}\r\n$body\r\n',
    };
    bodies.forEach((String name, String request) {
      for (final String how in <String>['shutdown', 'close', 'rst']) {
        for (final String path in <String>['', 'await', 'late']) {
          test('$name, $how, /$path', () async {
            final Program p = await start(faulty);
            final String seen = await sendAndEnd(
              p.port,
              request.replaceFirst('/PATH', '/$path'),
              how,
            );
            await pause(700);
            expect(google.connections, 0);
            expect(seen, isNot(contains('"status":null')));
            expect(p.ended, isNull);
            expect((await post(p.port, refresh())).status, 200);
          });
        }
      }
    });
  });

  group('the log', () {
    test('nothing an anonymous caller sends writes a line', () async {
      final Program p = await start(binary);
      await pause(100);
      final int before = '\n'.allMatches('${p.output}').length;
      for (int i = 0; i < 100; i++) {
        await ask(p.port, '${head(path: '/?id=%ff', length: 2)}{}');
        await sendAndEnd(p.port, head(path: '/%ff'), 'rst');
      }
      await pause(200);
      expect(
        '\n'.allMatches('${p.output}').length,
        before,
        reason: '${p.output}',
      );
    });
    test(
      'a fault that can be repeated writes at most 60 lines a minute',
      () async {
        final Program p = await start(faulty);
        for (int i = 0; i < 200; i++) {
          await ask(p.port, head(path: '/throw', length: 0));
        }
        await pause(200);
        expect(
          '\n'.allMatches('${p.output}').length,
          inInclusiveRange(30, 125),
        );
      },
    );
    test(
      'a blocked stdout: the requests are still answered, and SIGTERM ends it',
      () async {
        final String b = await compile(
          'blocked',
          edits: <Edit>[
            ...faults,
            (
              '../function_server/lib/src/log.dart',
              '_lines >= maxLinesAMinute',
              '_lines < 0',
            ),
          ],
        );
        final Program p = await start(b);
        p.out.pause();
        for (int i = 0; i < 300; i++) {
          final List<Seen> all = await Future.wait(<Future<Seen>>[
            for (int k = 0; k < 20; k++)
              ask(p.port, head(path: '/throw', length: 0)),
          ]);
          expect(all.where((Seen s) => s.status != 500), isEmpty, reason: '$i');
        }
        expect((await post(p.port, refresh())).status, 200);
        p.process.kill();
        expect(await p.exit.timeout(const Duration(seconds: 10)), 0);
      },
    );
    test(
      'a closed stdout: the requests are still answered, and SIGTERM ends it',
      () async {
        final Program p = await start(faulty);
        await p.out.cancel();
        for (int i = 0; i < 5; i++) {
          expect(
            (await ask(p.port, head(path: '/throw', length: 0))).status,
            500,
          );
        }
        expect((await post(p.port, refresh())).status, 200);
        p.process.kill();
        expect(await p.exit.timeout(const Duration(seconds: 10)), 0);
      },
    );
  });

  group('floods', () {
    test(
      '80 stalled bodies of one address: 4 are read, the rest 429 at once, and another is served',
      () async {
        final Program p = await start(binary);
        final List<Future<Seen>> held = <Future<Seen>>[
          for (int i = 0; i < 80; i++)
            ask(p.port, head(from: '198.51.100.9'), wait: 6000),
        ];
        await pause(400);
        final Seen good = await post(p.port, refresh());
        expect((good.status, good.ms < 1000), (200, true), reason: '$good');
        final Seen fifth = await ask(p.port, head(from: '198.51.100.9'));
        expect(
          (fifth.status, fifth.firstMs! < 300),
          (429, true),
          reason: '$fifth',
        );
        final List<Seen> all = await Future.wait(held);
        expect(all.where((Seen s) => s.status == 408), hasLength(4));
        expect(all.where((Seen s) => s.end == 'open'), isEmpty);
        await pause(1200);
        expect(
          (await post(p.port, refresh(), from: '198.51.100.8')).status,
          200,
        );
      },
    );
    test('the reads of an address come back after their end', () async {
      final Program p = await start(binary);
      for (int round = 0; round < 2; round++) {
        final List<Seen> all = await Future.wait(<Future<Seen>>[
          for (int i = 0; i < 4; i++)
            ask(p.port, head(from: '198.51.100.10'), wait: 6000),
        ]);
        expect(all.map((Seen s) => s.status).toSet(), <int>{408});
      }
      for (int i = 0; i < 8; i++) {
        expect(
          (await post(p.port, refresh(), from: '198.51.100.11')).status,
          200,
        );
      }
    });
    test('60 reads of 15 addresses: the 61st gets 429 at once', () async {
      final Program p = await start(binary);
      final List<Future<Seen>> held = <Future<Seen>>[
        for (int a = 0; a < 15; a++)
          for (int i = 0; i < 4; i++)
            ask(p.port, head(from: '198.51.100.$a'), wait: 6000),
      ];
      await pause(500);
      final Seen s = await ask(p.port, head(from: '198.51.100.200'));
      expect((s.status, s.firstMs! < 400), (429, true), reason: '$s');
      expect(
        (await Future.wait(held)).where((Seen s) => s.status != 408),
        isEmpty,
      );
    });
    test(
      'at most 20 linger: 80 refused on every path, the others close at once',
      () async {
        final Program p = await start(binary);
        final List<Seen> all = await Future.wait(<Future<Seen>>[
          for (int i = 0; i < 80; i++)
            ask(p.port, head(path: i.isEven ? '/__/health' : '/nope')),
        ]);
        expect(all.where((Seen s) => s.end == 'open'), isEmpty);
        expect(
          all.where((Seen s) => s.ms > 900).length,
          inInclusiveRange(1, 20),
        );
        expect(
          all.where((Seen s) => s.ms < 700).length,
          greaterThanOrEqualTo(60),
        );
      },
    );
    for (final (int size, String path, int status) in <(int, String, int)>[
      (9216, '/', 413),
      (1 << 20, '/', 413),
      (4 << 20, '/', 413),
      (9216, '/__/health', 404),
      (1 << 20, '/__/health', 404),
      (4 << 20, '/__/health', 404),
    ]) {
      test('$size bytes to $path: the status arrives', () async {
        final Program p = await _shared(binary, google);
        int got = 0;
        for (int i = 0; i < 20; i++) {
          final Seen s = await ask(p.port, <int>[
            ...latin1.encode(head(path: path, length: size)),
            ...List<int>.filled(size, 97),
          ]);
          got += s.status == status && s.ours ? 1 : 0;
          expect(s.end, isNot('open'));
        }
        expect(got, greaterThanOrEqualTo(19));
      });
    }
    test(
      'memory: 300 connections that each send 4 MiB, declared or chunked, and tiny chunks',
      () async {
        final Program p = await start(binary);
        int most = 0;
        final Timer t = Timer.periodic(const Duration(milliseconds: 100), (
          _,
        ) async {
          try {
            final int now = await rss(p.process.pid);
            most = now > most ? now : most;
          } on Object {
            /* ended */
          }
        });
        final List<int> big = List<int>.filled(4 << 20, 97);
        final List<int> chunk = <int>[...utf8.encode('400000\r\n'), ...big];
        final List<int> tiny = utf8.encode('1\r\na\r\n' * 20000);
        for (int r = 0; r < 3; r++) {
          await Future.wait(<Future<Seen>>[
            for (int i = 0; i < 34; i++)
              ask(
                p.port,
                head(length: big.length, path: '/nope'),
                parts: <(int, List<int>)>[(0, big)],
                wait: 6000,
              ),
            for (int i = 0; i < 33; i++)
              ask(
                p.port,
                head(length: null),
                parts: <(int, List<int>)>[(0, chunk)],
                wait: 6000,
              ),
            for (int i = 0; i < 33; i++)
              ask(
                p.port,
                head(length: null),
                parts: <(int, List<int>)>[(0, tiny)],
                wait: 6000,
              ),
          ]);
        }
        t.cancel();
        expect(most, inInclusiveRange(1, 400 * 1024), reason: 'KiB');
        expect((await post(p.port, refresh())).status, 200);
      },
    );
    test(
      'memory: 20000 stalls that are refused leave nothing behind',
      () async {
        final Program p = await start(binary);
        Future<void> round(int n) async {
          for (int i = 0; i < n; i += 40) {
            await Future.wait(<Future<void>>[
              for (int k = 0; k < 40; k++)
                () async {
                  final Socket s = await Socket.connect('127.0.0.1', p.port);
                  s.done.ignore();
                  s.write('${head(path: k.isEven ? '/nope' : '/')}x');
                  await s.flush().catchError((_) {});
                  await s.first
                      .catchError((_) => utf8.encode(''))
                      .timeout(
                        const Duration(milliseconds: 30),
                        onTimeout: () => utf8.encode(''),
                      );
                  s.destroy();
                }(),
            ]);
          }
        }

        await round(4000);
        final int before = await rss(p.process.pid);
        await round(8000);
        await pause(15000); // every timer of every connection is over
        final int after = await rss(p.process.pid);
        expect(
          after - before,
          lessThan(60 * 1024),
          reason: '$before to $after KiB',
        );
        expect((await post(p.port, refresh())).status, 200);
      },
    );
  });

  group('faults of ours', () {
    for (final String path in <String>['/throw', '/future']) {
      test(
        '$path: 500 {}, the type only in the log, the process lives',
        () async {
          final Program p = await start(faulty);
          final Seen s = await ask(p.port, head(path: path));
          expect((s.status, s.body, s.ours), (500, '{}', true), reason: '$s');
          expect('${p.output}', contains('StateError'));
          expect('${p.output}', isNot(contains('MARK')));
          expect((await post(p.port, refresh())).status, 200);
        },
      );
    }
    test(
      'outside every request: the type only, and the process goes on',
      () async {
        final String b = await compile(
          'stray',
          edits: <Edit>[
            (
              '../function_server/lib/src/server.dart',
              '  serverStarted();\n',
              "  serverStarted();\n  Timer(const Duration(milliseconds: 200), () => throw StateError('MARK'));\n",
            ),
          ],
        );
        final Program p = await start(b);
        await pause(800);
        expect(p.ended, isNull);
        expect(
          '${p.output}',
          contains('"event":"uncaught","type":"StateError"'),
        );
        expect('${p.output}', isNot(contains('MARK')));
        expect((await post(p.port, refresh())).status, 200);
      },
    );
    test(
      '/unawaited: the watchdog ends it, the type only in the log',
      () async {
        final Program p = await start(faulty);
        final Seen s = await ask(p.port, head(path: '/unawaited'), wait: 17000);
        expect((s.status, s.body, s.ours), (504, '{}', true), reason: '$s');
        expect(
          '${p.output}',
          contains('"event":"uncaught","type":"StateError"'),
        );
        expect('${p.output}', isNot(contains('MARK')));
        expect((await post(p.port, refresh())).status, 200);
      },
    );
    test('/after: the answer stands, the process lives', () async {
      final Program p = await start(faulty);
      expect((await ask(p.port, head(path: '/after', length: 0))).status, 404);
      await pause(600);
      expect('${p.output}', contains('StateError'));
      expect((await post(p.port, refresh())).status, 200);
    });
    test(
      'a handler that never answers: 504 by the watchdog at 12 s, body here or stalled',
      () async {
        final Program p = await start(faulty);
        for (final Seen s in await Future.wait(<Future<Seen>>[
          ask(p.port, head(path: '/hang', length: 0), wait: 17000),
          ask(p.port, head(path: '/hang'), wait: 17000),
          ask(p.port, head(path: '/hang'), drip: true, wait: 17000),
        ])) {
          expect((s.status, s.body, s.ours), (504, '{}', true), reason: '$s');
          expect(s.firstMs, inInclusiveRange(11800, 12600));
          expect(s.end, isNot('open'));
        }
      },
    );
    test(
      'the watchdog ends a call to Google: 504, Google sees the close, nothing after',
      () async {
        final String b = await compile(
          'slow',
          edits: <Edit>[
            (
              'lib/src/google.dart',
              'googleTimeout = Duration(seconds: 8)',
              'googleTimeout = Duration(seconds: 60)',
            ),
          ],
        );
        final Program p = await start(b);
        google.answer = (_) {};
        final Seen s = await post(p.port, exchange(), wait: 17000);
        expect((s.status, s.ours), (504, true), reason: '$s');
        expect(s.firstMs, inInclusiveRange(11800, 12600));
        expect(await eventually(() => google.closed == 1), isTrue);
        await pause(500);
        expect(google.requests, hasLength(1));
      },
    );
    test('without the watchdog, response.deadline cuts at 14 s', () async {
      final String b = await compile(
        'nodog',
        edits: <Edit>[
          ...faults,
          (
            '../function_server/lib/src/server.dart',
            'Timer(_options.watchdog, _bark)',
            'Timer(const Duration(days: 1), _bark)',
          ),
        ],
      );
      final Program p = await start(b);
      final Seen s = await ask(p.port, head(path: '/hang'), wait: 18000);
      expect((s.status, s.end != 'open'), (null, true), reason: '$s');
      expect(s.ms, inInclusiveRange(13500, 15000));
    });
    test(
      'the watchdog during an await before the call: the code is never sent',
      () async {
        final String b = await compile(
          'dead',
          edits: <Edit>[
            (
              'lib/src/relay.dart',
              'final Answer answer = await _google.call(x, form);',
              'await Future<void>.delayed(const Duration(milliseconds: 12500));\n'
                  'final Answer answer = await _google.call(x, form);',
            ),
          ],
        );
        final Program p = await start(b);
        final Seen s = await post(p.port, exchange(), wait: 17000);
        expect(s.status, 504, reason: '$s');
        await pause(2000);
        expect(google.connections, 0);
      },
    );
  });

  group('handshakes that never end', () {
    test(
      'at the cap, the oldest too old: drains and exits 70, so that a new one serves',
      () async {
        final String b = await compile(
          'stuck',
          edits: <Edit>[
            (
              'lib/src/google.dart',
              'stuckAfter = Duration(seconds: 60)',
              'stuckAfter = Duration(seconds: 10)',
            ),
          ],
        );
        final ServerSocket server = await ServerSocket.bind('127.0.0.1', 0);
        addTearDown(server.close);
        server.listen((Socket s) => s.listen((_) {}, onError: (_) {}));
        final Program p = await start(
          b,
          env: <String, String>{'FAKE_PORT': '${server.port}'},
        );
        await Future.wait(<Future<Seen>>[
          for (int i = 0; i < 20; i++) post(p.port, exchange()),
        ]);
        expect((await post(p.port, exchange())).status, 504);
        expect(p.ended, isNull, reason: 'not old enough yet');
        await pause(2500);
        final Seen last = await post(p.port, exchange());
        expect((last.status, last.ours), (504, true));
        expect(await p.exit.timeout(const Duration(seconds: 10)), 70);
        expect('${p.output}', contains('"event":"stuck"'));
        final Program again = await start(binary);
        expect((await post(again.port, exchange())).status, 200);
      },
    );
  });

  group('the end of the process', () {
    test(
      'SIGTERM with an exchange in flight: answered once, nothing new accepted, exit 0',
      () async {
        final Program p = await start(binary);
        final Completer<void> here = Completer<void>();
        google.answer = (Socket s) async {
          here.complete();
          await pause(2000);
          FakeGoogle.ok(s);
        };
        final Future<Seen> open = post(p.port, exchange());
        await here.future;
        p.process.kill();
        await pause(300);
        bool accepted = false;
        try {
          accepted = (await post(p.port, refresh(), wait: 1000)).status != null;
        } on SocketException {
          // Not accepted.
        }
        final Seen s = await open;
        expect((s.status, s.ours), (200, true), reason: '$s');
        expect(await p.exit.timeout(const Duration(seconds: 3)), 0);
        expect(accepted, isFalse);
        expect(google.requests, hasLength(1));
      },
    );
    test(
      'SIGTERM with a Google that stalls: ends by itself within 8.5 s',
      () async {
        final Program p = await start(faulty);
        unawaited(ask(p.port, head(path: '/hang'), wait: 12000).then((_) {}));
        await pause(300);
        final Stopwatch w = Stopwatch()..start();
        p.process.kill();
        expect(await p.exit.timeout(const Duration(seconds: 12)), 0);
        expect(w.elapsedMilliseconds, inInclusiveRange(7500, 8800));
      },
    );
    test(
      'SIGTERM, twice, after answers and aborts: nothing is held, exit 0 at once',
      () async {
        final Program p = await start(binary);
        for (int i = 0; i < 10; i++) {
          await post(p.port, refresh());
          await ask(p.port, head(path: '/nope', length: 0));
          for (final String how in <String>['close', 'rst', 'shutdown']) {
            unawaited(sendAndEnd(p.port, '${head()}ab', how).then((_) {}));
            unawaited(
              sendAndEnd(p.port, head(path: '/nope'), how).then((_) {}),
            );
          }
        }
        await pause(3500);
        p.process.kill();
        p.process.kill();
        expect(await p.exit.timeout(const Duration(seconds: 2)), 0);
        await pause(50);
        expect('${p.output}', contains('"event":"exit","active":0'));
      },
    );
    test('the port is taken: 70', () async {
      final Program p = await start(binary);
      final Program q = await Program.start(
        binary,
        google: google,
        port: p.port,
        wait: false,
      );
      addTearDown(q.stop);
      expect(await q.exit.timeout(const Duration(seconds: 5)), 70);
    });
    const Edit await_ = (
      '../function_server/lib/src/server.dart',
      '  await Completer<void>().future;\n',
      '',
    );
    const Edit close = (
      '../function_server/lib/src/server.dart',
      '  serverStarted();\n',
      '  serverStarted();\n  Timer(const Duration(milliseconds: 400), () => server.close(force: true));\n',
    );
    // The barriers, each enough alone.
    const Edit noDone = (
      '../function_server/lib/src/server.dart',
      'if (_draining == null) {\n        exit(70);\n      }',
      '',
    );
    const Edit open = (
      '../function_server/lib/src/server.dart',
      'Future<Never> serveForEver',
      'Future<void> serveForEver',
    );
    const Edit noThrow = (
      '../function_server/lib/src/server.dart',
      "  throw StateError('the server ended');\n",
      '  await server.close(force: true);\n',
    );
    const Edit noInner = (
      '../function_server/lib/src/process.dart',
      'exit(70); // in the callback',
      '',
    );
    const Edit noOuter = (
      '../function_server/lib/src/process.dart',
      'exit(70); // around runFunctions',
      '',
    );
    const Edit openInner = (
      '../function_server/lib/src/process.dart',
      'Future<Never> neverReturn',
      'Future<void> neverReturn',
    );
    final Map<String, List<Edit>> ends = <String, List<Edit>>{
      'our server closes': <Edit>[close],
      'the callback goes on after the server': <Edit>[await_],
      'it returns': <Edit>[open, await_, noThrow],
      'it returns, only the finally in the callback is left': <Edit>[
        open,
        await_,
        noThrow,
        noDone,
        noOuter,
      ],
      'it returns, our server closed, only the outer finally is left': <Edit>[
        close,
        noDone,
        (
          '../function_server/lib/src/server.dart',
          '  await Completer<void>().future;\n',
          '  await Future<void>.delayed(const Duration(seconds: 1));\n',
        ),
        openInner,
        noInner,
      ],
    };
    ends.forEach((String name, List<Edit> edits) {
      test('$name: exit 70', () async {
        final String b = await compile('end', edits: edits);
        final Program p = await Program.start(b, google: google, wait: false);
        addTearDown(p.stop);
        expect(await p.exit.timeout(const Duration(seconds: 5)), 70);
      });
    });
    test(
      'control: with every barrier removed the runtime does serve, its dead handler 500',
      () async {
        final String b = await compile(
          'open',
          edits: <Edit>[
            (
              '../function_server/lib/src/server.dart',
              '  await Completer<void>().future;\n',
              '  await Future<void>.delayed(const Duration(milliseconds: 400));\n',
            ),
            noThrow,
            noDone,
            openInner,
            noInner,
            noOuter,
            (
              '../function_server/lib/src/server.dart',
              'Future<Never> serveForEver',
              'Future<void> serveForEver',
            ),
          ],
        );
        final Program p = await Program.start(b, google: google);
        addTearDown(p.stop);
        await pause(1500);
        expect(p.ended, isNull);
        final Seen s = await post(p.port, refresh());
        expect(
          (s.status, s.body, s.header('x-build')),
          (500, '{}', null),
          reason: '$s',
        );
        expect(google.connections, 0);
      },
    );
    test('exactly one listening socket', () async {
      final Program p = await start(binary);
      final int pid = p.process.pid;
      if (Platform.isLinux) {
        final Set<String> inodes = <String>{
          for (final FileSystemEntity e in Directory(
            '/proc/$pid/fd',
          ).listSync(followLinks: false))
            if (e is Link && e.targetSync().startsWith('socket:['))
              e.targetSync().substring(8, e.targetSync().length - 1),
        };
        final List<String> listening = <String>[
          for (final String table in <String>['tcp', 'tcp6'])
            for (final String line in File(
              '/proc/$pid/net/$table',
            ).readAsLinesSync().skip(1))
              if (line.trim().split(RegExp(r'\s+')) case final List<String> f
                  when f[3] == '0A' && inodes.contains(f[9]))
                f[1],
        ];
        expect(listening, <String>[
          '00000000:${p.port.toRadixString(16).toUpperCase().padLeft(4, '0')}',
        ]);
        // /proc/<pid>/net/unix: the sixth column is the state (01: listening), the seventh the inode.
        for (final String line in File(
          '/proc/$pid/net/unix',
        ).readAsLinesSync().skip(1)) {
          final List<String> f = line.trim().split(RegExp(r'\s+'));
          expect(
            f[5] == '01' && f[3] == '00010000' && inodes.contains(f[6]),
            isFalse,
            reason: line,
          );
        }
        return;
      }
      final ProcessResult tcp = await Process.run('lsof', <String>[
        '-nP',
        '-a',
        '-p',
        '$pid',
        '-iTCP',
        '-sTCP:LISTEN',
        '-Fn',
      ]);
      expect(
        RegExp('^n', multiLine: true).allMatches('${tcp.stdout}'),
        hasLength(1),
      );
      expect('${tcp.stdout}', contains('n*:${p.port}'));
      final ProcessResult unix = await Process.run('lsof', <String>[
        '-nP',
        '-a',
        '-p',
        '$pid',
        '-U',
        '-Fn',
      ]);
      expect('${unix.stdout}', isNot(contains('/')));
    }, testOn: 'mac-os || linux');
  });

  group('configuration', () {
    final Map<String, Map<String, String>> bad = <String, Map<String, String>>{
      'no secret': <String, String>{'GOOGLE_OAUTH_DESKTOP_SECRET': '-'},
      'empty secret': <String, String>{'GOOGLE_OAUTH_DESKTOP_SECRET': ''},
      'a newline': <String, String>{'GOOGLE_OAUTH_DESKTOP_SECRET': '$secret\n'},
      'a space': <String, String>{'GOOGLE_OAUTH_DESKTOP_SECRET': ' $secret'},
      'short': <String, String>{
        'GOOGLE_OAUTH_DESKTOP_SECRET': secret.substring(0, 34),
      },
      'white space': <String, String>{'GOOGLE_OAUTH_DESKTOP_SECRET': ' ' * 35},
      'no client': <String, String>{'GOOGLE_OAUTH_CLIENT_ID': '-'},
      'a bad client': <String, String>{
        'GOOGLE_OAUTH_CLIENT_ID': 'MARK$clientId',
      },
      'another function': <String, String>{'FUNCTION_TARGET': 'MARKother'},
      'the build phase': <String, String>{'FUNCTIONS_CONTROL_API': 'true'},
    };
    bad.forEach((String name, Map<String, String> env) {
      test(
        '$name: exit 64 before the bind, naming the parameter only',
        () async {
          final Program p = await Program.start(
            binary,
            google: google,
            env: env,
            wait: false,
          );
          addTearDown(p.stop);
          expect(await p.exit.timeout(const Duration(seconds: 5)), 64);
          await pause(50);
          final String out = '${p.output}';
          expect(
            out,
            contains(
              env.containsKey('FUNCTIONS_CONTROL_API')
                  ? 'GOOGLE_OAUTH'
                  : env.keys.single,
            ),
          );
          expect(out, isNot(contains('listening')));
          expect(out, isNot(contains(secret.substring(0, 20))));
          expect(out, isNot(contains('MARK')));
        },
      );
    });
    test('no project: 70', () async {
      final Program p = await Program.start(
        binary,
        google: google,
        env: <String, String>{'GCLOUD_PROJECT': '-'},
        wait: false,
      );
      addTearDown(p.stop);
      expect(await p.exit.timeout(const Duration(seconds: 5)), 70);
    });
    test('a PORT that is none: 70, and not printed', () async {
      final Program p = await Program.start(
        binary,
        google: google,
        env: <String, String>{'PORT': 'MARK'},
        wait: false,
      );
      addTearDown(p.stop);
      expect(await p.exit.timeout(const Duration(seconds: 5)), 70);
    });
    for (final (String k, String v) in <(String, String)>[
      ('FUNCTION_TARGET', '-'),
      ('K_SERVICE', '-'),
      ('FUNCTIONS_EMULATOR', 'true'),
      ('FIREBASE_DEBUG_MODE', 'true'),
    ]) {
      test('$k=$v changes nothing', () async {
        final Program p = await start(binary, env: <String, String>{k: v});
        final Seen s = await ask(p.port, head(path: '/__/health'));
        expect((s.status, s.ours), (404, true), reason: '$s');
        expect((await post(p.port, refresh())).status, 200);
      });
    }
  });

  test(
    'a soak: after everything, what was printed has no secret, no code, no token',
    () async {
      final Program p = await start(binary);
      for (final Object b in <Object>[
        exchange(),
        refresh(),
        <String, Object?>{...exchange(), 'clientId': secret},
        secret,
        '{"$secret":1}',
      ]) {
        final Seen s = await post(p.port, b);
        expect(s.text, isNot(contains('PLANTED')));
      }
      google.always(500, 'MARK $secret');
      await post(p.port, exchange());
      await pause(100);
      expect('${p.output}', contains('listening'));
      expect(
        '${p.output}',
        isNot(anyOf(contains('MARK'), contains('PLANTED'))),
      );
    },
  );
}

Program? _one;
Future<Program> _shared(String binary, FakeGoogle google) async {
  _one ??= await Program.start(binary, google: google);
  return _one!;
}
