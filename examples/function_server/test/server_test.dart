// Every guarantee, over raw sockets, against a compiled program. google_sign_in_relay has the longer
// cases (memory, floods, the runtime behind the barriers) for the same server.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';

typedef Seen = ({int? status, String text, String end, int ms});

void main() {
  late Directory dir;
  late Process process;
  late int port;
  final StringBuffer output = StringBuffer();

  setUpAll(() async {
    dir = Directory.systemTemp.createTempSync('function_server');
    final ProcessResult r = await Process.run(
      Platform.resolvedExecutable,
      <String>[
        'compile',
        'exe',
        'test/echo_server.dart',
        '-o',
        '${dir.path}/server',
      ],
    );
    expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
  });
  tearDownAll(() => dir.deleteSync(recursive: true));
  setUp(() async {
    final ServerSocket free = await ServerSocket.bind(
      InternetAddress.anyIPv4,
      0,
    );
    port = free.port;
    await free.close();
    output.clear();
    process = await Process.start(
      '${dir.path}/server',
      <String>[],
      environment: <String, String>{'PORT': '$port'},
    );
    process.stdout.transform(utf8.decoder).listen(output.write);
    process.stderr.transform(utf8.decoder).listen(output.write);
    for (int i = 0; i < 100 && !'$output'.contains('listening'); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  });
  tearDown(() async {
    process.kill(ProcessSignal.sigkill);
    await process.exitCode;
    expect('$output', isNot(contains('MARK')));
  });

  Future<Seen> ask(
    String head, {
    List<int>? then,
    int after = 0,
    bool drip = false,
    String? leave,
    int wait = 9000,
  }) async {
    final RawSocket s = await RawSocket.connect('127.0.0.1', port);
    final Stopwatch clock = Stopwatch()..start();
    final List<int> got = <int>[];
    final Completer<String> end = Completer<String>();
    final List<int> out = latin1.encode(head).toList();
    void push() {
      if (out.isNotEmpty && !end.isCompleted) {
        out.removeRange(0, s.write(out));
        s.writeEventsEnabled = out.isNotEmpty;
      }
    }

    s.listen(
      (RawSocketEvent e) {
        switch (e) {
          case RawSocketEvent.read:
            got.addAll(s.read() ?? const <int>[]);
          case RawSocketEvent.write:
            push();
          default:
            got.addAll(s.read() ?? const <int>[]);
            if (!end.isCompleted) {
              end.complete('closed');
            }
        }
      },
      onError: (_) {
        if (!end.isCompleted) {
          end.complete('reset');
        }
      },
    );
    push();
    if (then != null || leave != null) {
      await Future<void>.delayed(Duration(milliseconds: after));
      out.addAll(then ?? const <int>[]);
      push();
    }
    if (leave == 'shutdown') {
      s.shutdown(SocketDirection.send);
    } else if (leave != null) {
      if (leave == 'rst') {
        final Uint8List linger = Uint8List.fromList(<int>[
          1,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
        ]);
        s.setRawOption(
          Platform.isMacOS
              ? RawSocketOption(0xffff, 0x80, linger)
              : RawSocketOption(1, 13, linger),
        );
      }
      await s.close();
      return (status: null, text: '', end: 'left', ms: 0);
    }
    final Timer? dripping = drip
        ? Timer.periodic(const Duration(milliseconds: 100), (_) {
            out.add(97);
            push();
          })
        : null;
    final String how = await end.future.timeout(
      Duration(milliseconds: wait),
      onTimeout: () => 'open',
    );
    dripping?.cancel();
    unawaited(s.close());
    final String text = latin1.decode(got);
    final Match? m = RegExp(r'^HTTP/1\.1 (\d{3}) ').firstMatch(text);
    return (
      status: m == null ? null : int.parse(m[1]!),
      text: text,
      end: how,
      ms: clock.elapsedMilliseconds,
    );
  }

  String head(String path, {int? length = 50, String method = 'POST'}) =>
      '$method $path HTTP/1.1\r\nHost: x\r\n${length == null ? 'Transfer-Encoding: chunked' : 'Content-Length: $length'}\r\n\r\n';
  List<int> bytes(int n) => List<int>.filled(n, 97);
  Future<void> wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));
  Future<void> serves() async =>
      expect((await ask(head('/', length: 2), then: bytes(2))).status, 200);

  test('an answer: whole, with these headers and no other', () async {
    final Seen s = await ask(head('/', length: 100), then: bytes(100));
    expect(s.text.split('\r\n').toSet(), <String>{
      'HTTP/1.1 200 OK',
      'connection: close',
      'cache-control: no-store',
      'content-length: 13',
      'x-build: b1',
      'content-type: application/json; charset=utf-8',
      'pragma: no-cache',
      'x-content-type-options: nosniff',
      '',
      '{"bytes":100}',
    });
    expect((s.end, s.ms < 500), ('closed', true));
  });
  for (final String path in <String>['/', '/late']) {
    test('$path: a body is whole, split, or refused', () async {
      expect(
        (await ask(head(path), then: bytes(50))).text,
        endsWith('{"bytes":50}'),
      );
      expect(
        (await ask(
          '${head(path)}${'a' * 20}',
          then: bytes(30),
          after: 300,
        )).text,
        endsWith('{"bytes":50}'),
      );
      expect(
        (await ask(
          '${head(path, length: null)}32\r\n${'a' * 50}\r\n0\r\n\r\n',
        )).text,
        endsWith('{"bytes":50}'),
      );
      expect((await ask('${head(path, length: 101)}${'a' * 101}')).status, 413);
      expect(
        (await ask(
          '${head(path, length: null)}65\r\n${'a' * 101}\r\n0\r\n\r\n',
        )).status,
        413,
      );
      expect(
        (await ask(
          '${head(path, length: null)}32\r\n${'a' * 50}\r\n33\r\n',
          then: bytes(51),
          after: 100,
        )).status,
        413,
      );
      expect((await ask('${head(path)}aa')).status, 408);
      expect(
        (await ask(
          '${head(path)}aa',
          then: const <int>[],
          leave: 'shutdown',
          after: 50,
        )).status,
        isNot(200),
      );
      expect(
        (await ask(
          '${head(path, length: null)}2\r\naa\r\n',
          leave: 'shutdown',
          after: 50,
        )).status,
        isNot(200),
      );
      expect(
        (await ask('${head(path, length: null)}2\r\naa\r\nZZ\r\n')).status,
        isNot(200),
      );
    });
  }
  for (final (String name, String h) in <(String, String)>[
    ('nothing', head('/refuse')),
    ('some', '${head('/refuse')}aa'),
    ('a chunk', '${head('/refuse', length: null)}5\r\naa'),
  ]) {
    test(
      'refused with $name sent: at once, then a linger of a second',
      () async {
        final Seen s = await ask(h);
        expect((s.status, s.end), (403, 'closed'));
        expect(s.ms, inInclusiveRange(800, 1600));
      },
    );
  }
  test('refused and dripping: the answer, and the end', () async {
    final Seen s = await ask(head('/refuse', length: 100000), drip: true);
    expect((s.status, s.end != 'open', s.ms < 1800), (403, true, true));
  });
  test('1 MiB refused: the answer arrives', () async {
    int got = 0;
    for (int i = 0; i < 20; i++) {
      got +=
          (await ask(
                head('/', length: 1 << 20),
                then: bytes(1 << 20),
              )).status ==
              413
          ? 1
          : 0;
    }
    expect(got, greaterThanOrEqualTo(19));
  });
  test('at most 20 linger, and their places come back', () async {
    for (int round = 0; round < 2; round++) {
      final List<Seen> all = await Future.wait(<Future<Seen>>[
        for (int i = 0; i < 60; i++) ask(head('/refuse')),
      ]);
      expect(
        all.where((Seen s) => s.ms > 800).length,
        inInclusiveRange(15, 20),
      );
      expect(all.where((Seen s) => s.end == 'open'), isEmpty);
    }
  });
  test('the watchdog: 504 at 4 s, also to a drip', () async {
    for (final Seen s in await Future.wait(<Future<Seen>>[
      ask(head('/hang', length: 0)),
      ask(head('/hang')),
      ask(head('/hang', length: 10000), drip: true),
    ])) {
      expect((s.status, s.end != 'open'), (504, true));
      expect(s.ms, inInclusiveRange(3800, 5800));
    }
  });
  test(
    'errors: 500 with nothing in it, the type in the log, and it goes on',
    () async {
      for (final String path in <String>['/throw', '/unawaited']) {
        final Seen s = await ask(head(path, length: 0));
        expect((s.status, s.text.split('\r\n').last), (500, '{}'));
      }
      expect('$output', contains('StateError'));
      await serves();
    },
  );
  test('what clients do writes no line', () async {
    final int before = '\n'.allMatches('$output').length;
    for (int i = 0; i < 30; i++) {
      for (final String how in <String>['close', 'rst', 'shutdown']) {
        unawaited(ask(head('/?id=%ff'), leave: how, after: 5).then((_) {}));
      }
    }
    await wait(2500);
    await serves();
    expect('\n'.allMatches('$output').length, before);
  });
  String tail(Seen s) => s.text.substring(s.text.indexOf('\r\n\r\n') + 4);
  Map<String, String> headersOf(Seen s) => <String, String>{
    for (final String l in s.text.split('\r\n\r\n').first.split('\r\n').skip(1))
      l.split(': ').first: l.split(': ').skip(1).join(': '),
  };
  const Map<String, String> always = <String, String>{
    'connection': 'close',
    'cache-control': 'no-store',
    'pragma': 'no-cache',
    'x-content-type-options': 'nosniff',
    'x-build': 'b1',
  };
  final Map<String, (int, Map<String, String>)> answers =
      <String, (int, Map<String, String>)>{
        '/page': (
          200,
          <String, String>{
            'content-length': '5',
            'content-type': 'text/html; charset=utf-8',
            'content-security-policy': "default-src 'none'",
            'referrer-policy': 'origin',
            'x-frame-options': 'DENY',
          },
        ),
        '/303': (
          303,
          <String, String>{
            'content-length': '0',
            'location': 'http://127.0.0.1:5000/a?code=x',
            'referrer-policy': 'no-referrer',
          },
        ),
        '/204': (204, <String, String>{'content-length': '0'}),
        '/503': (
          503,
          <String, String>{'content-length': '0', 'retry-after': '30'},
        ),
        '/405': (405, <String, String>{'content-length': '0', 'allow': 'POST'}),
      };
  for (final String path in answers.keys) {
    test('$path: these headers and no other', () async {
      final Seen s = await ask(head(path, length: 0));
      final (int status, Map<String, String> more) = answers[path]!;
      expect(s.status, status);
      expect(headersOf(s), <String, String>{...always, ...more});
    });
  }
  test('a header that cannot be sent safely: 500, and nothing of it', () async {
    final Seen s = await ask(head('/inject', length: 0));
    expect((s.status, tail(s)), (500, '{}'));
    expect(s.text, isNot(contains('set-cookie')));
  });
  test(
    'a body after the answer is a refusal, never an empty whole one',
    () async {
      final Seen s = await ask(head('/afterwards'), then: bytes(50));
      expect(s.status, 504);
      await wait(1500);
      expect(
        '$output',
        contains('"event":"afterwards","refusal":504,"over":true'),
      );
    },
  );
  for (final bool chunked in <bool>[false, true]) {
    test(
      'answered while it reads: refused at once, its finally runs ($chunked)',
      () async {
        final Seen s = await ask(
          chunked ? '${head('/half', length: null)}5\r\naa' : head('/half'),
          then: chunked ? latin1.encode('aaa\r\n0\r\n\r\n') : bytes(50),
          after: 300,
        );
        expect((s.status, tail(s)), (500, '{}'));
        await wait(200);
        expect('$output', contains('"event":"half","refusal":504'));
        await wait(200);
        expect('$output', contains('freed'));
      },
    );
  }
  test(
    'answered while it reads a body that never comes: its finally runs',
    () async {
      expect((await ask(head('/half'))).status, 500);
      expect('$output', contains('freed'));
    },
  );
  for (final String path in <String>['/twice', '/bytes', '/over2', '/stop2']) {
    test('$path: misuse is a 500', () async {
      final Seen s = await ask('${head(path)}aa', wait: 5000);
      expect((s.status, '$output'.contains('StateError')), (500, true));
    });
  }
  test('a body that was dropped for an upgrade is no whole body', () async {
    for (final String more in <String>[
      'Connection: upgrade',
      'Connection: Upgrade\r\nUpgrade: h2c',
      'Connection: keep-alive, upgrade',
      'Connection: keep-alive\r\nConnection: UPGRADE',
    ]) {
      final Seen s = await ask(
        'POST / HTTP/1.1\r\nHost: x\r\n$more\r\nTransfer-Encoding: chunked\r\n\r\n32\r\n${'a' * 50}\r\n0\r\n\r\n',
      );
      expect(s.status, 400, reason: more);
    }
    expect(
      (await ask(
        'POST / HTTP/1.1\r\nHost: x\r\nConnection: keep-alive\r\nContent-Length: 50\r\n\r\n${'a' * 50}',
      )).status,
      200,
    );
  });
  for (final String path in <String>['/shared', '/sharedboot']) {
    test(
      '$path: requests that share a future that fails are all answered',
      () async {
        final List<Seen> all = await Future.wait(<Future<Seen>>[
          for (int i = 0; i < 3; i++) ask(head(path, length: 0)),
        ]);
        expect(all.map((Seen s) => s.status), everyElement(500));
        expect(all.map((Seen s) => s.ms), everyElement(lessThan(1500)));
      },
    );
  }
  test(
    'the work is told to stop, and a stop that throws stops nothing',
    () async {
      final List<Seen> all = await Future.wait(<Future<Seen>>[
        ask(head('/hang', length: 0)),
        ask(head('/hang', length: 0)),
        ask(head('/badstop', length: 0)),
      ]);
      expect(all.map((Seen s) => s.status), everyElement(504));
      expect(
        (await ask(head('/stats', length: 0))).text,
        contains('"waiting":0'),
      );
    },
  );
  test('an answer over the cap: 500 before its first byte', () async {
    for (final String path in <String>['/large', '/utf8']) {
      final Seen s = await ask(head(path, length: 0));
      expect((s.status, tail(s)), (500, '{}'));
    }
    final Seen most = await ask(head('/cap', length: 0));
    expect((most.status, tail(most).length), (200, 1 << 20));
  });
  test(
    'answers of 1 MiB that nobody reads: bounded, and gone in time',
    () async {
      final List<RawSocket> all = <RawSocket>[];
      for (int i = 0; i < 40; i++) {
        final RawSocket s = await RawSocket.connect('127.0.0.1', port);
        s.readEventsEnabled = false;
        s.write(latin1.encode(head('/cap', length: 0)));
        all.add(s);
      }
      await wait(1000);
      final Seen s = await ask(head('/stats', length: 0));
      final int rss = int.parse(RegExp(r'"rss":(\d+)').firstMatch(s.text)![1]!);
      expect(rss, lessThan(400));
      await wait(3000);
      process.kill();
      expect(await process.exitCode.timeout(const Duration(seconds: 2)), 0);
      await wait(50);
      expect('$output', contains('"event":"exit","active":0'));
      for (final RawSocket s in all) {
        s.close().ignore();
      }
    },
  );
  test(
    'an answer that starts just before the watchdog has its whole time',
    () async {
      final Socket s = await Socket.connect('127.0.0.1', port);
      s.setRawOption(
        Platform.isMacOS
            ? RawSocketOption.fromInt(0xffff, 0x1002, 4096)
            : RawSocketOption.fromInt(1, 8, 4096),
      );
      int got = 0;
      final Completer<void> done = Completer<void>();
      late final StreamSubscription<List<int>> sub;
      sub = s.listen(
        (List<int> b) => got += b.length,
        onDone: done.complete,
        onError: (_) => done.complete(),
      );
      s.write('${head('/latepage', length: 2)}aa');
      await wait(3700);
      sub.pause();
      await wait(
        2700,
      ); // past the watchdog and the time after it, within the time of the answer
      sub.resume();
      await done.future;
      expect(got, greaterThan(1 << 20));
    },
  );
  test('SIGTERM with a handler that never answers: 504, and 0', () async {
    final Future<Seen> open = ask(head('/hang', length: 0));
    await wait(200);
    process.kill();
    expect((await open).status, 504);
    expect(await process.exitCode.timeout(const Duration(seconds: 2)), 0);
  });
  test('a header sent twice is none', () async {
    expect(
      (await ask('GET /header HTTP/1.1\r\nHost: x\r\nX-One: a\r\n\r\n')).text,
      endsWith('"a"'),
    );
    expect(
      (await ask(
        'GET /header HTTP/1.1\r\nHost: x\r\nX-One: a\r\nX-One: b\r\n\r\n',
      )).text,
      endsWith('"none"'),
    );
  });

  Future<Map<String, Object?>> stats() async =>
      jsonDecode(tail(await ask(head('/stats', length: 0))))
          as Map<String, Object?>;
  // Another binary, or another environment, in the place of the one that setUp started.
  Future<void> restart({
    String? binary,
    Map<String, String> env = const <String, String>{},
  }) async {
    process.kill(ProcessSignal.sigkill);
    await process.exitCode;
    output.clear();
    process = await Process.start(
      binary ?? '${dir.path}/server',
      <String>[],
      environment: <String, String>{'PORT': '$port', ...env},
    );
    process.stdout.transform(utf8.decoder).listen(output.write);
    process.stderr.transform(utf8.decoder).listen(output.write);
    for (int i = 0; i < 100 && !'$output'.contains('listening'); i++) {
      await wait(20);
    }
  }

  // Whatever the status: what the handler was given.
  final Map<String, (String, String)> broken = <String, (String, String)>{
    'a length, half closed': ('${head('/note')}aa', 'shutdown'),
    'a length, left': ('${head('/note')}aa', 'close'),
    'a length, reset': ('${head('/note')}aa', 'rst'),
    'a chunk, half closed': (
      '${head('/note', length: null)}2\r\naa\r\n',
      'shutdown',
    ),
    'a chunk, left': ('${head('/note', length: null)}2\r\naa\r\n', 'close'),
    'a chunk, reset': ('${head('/note', length: null)}2\r\naa\r\n', 'rst'),
    'a part of a chunk, half closed': (
      '${head('/note', length: null)}5\r\naa',
      'shutdown',
    ),
    'a chunk that is none': (
      '${head('/note', length: null)}2\r\naa\r\nZZ\r\n',
      '',
    ),
  };
  broken.forEach((String name, (String, String) how) {
    test('a body that broke off is never whole: $name', () async {
      await ask(how.$1, leave: how.$2.isEmpty ? null : how.$2, after: 100);
      await wait(1000);
      expect('$output', contains('"event":"note","refusal":4'));
      expect('$output', isNot(contains('"event":"note","refusal":0')));
    });
  });
  test('control: a whole one is noted as whole', () async {
    await ask(head('/note'), then: bytes(50));
    await wait(100);
    expect('$output', contains('"event":"note","refusal":0,"n":50'));
  });
  test('whenBodyOver: at the end of the body, not of the request', () async {
    final Future<Seen> open = ask(head('/bodies'), then: bytes(50), after: 300);
    await wait(200);
    expect((await stats())['bodies'], 0);
    await wait(500);
    expect((await stats())['bodies'], 1, reason: 'and the handler works on');
    expect((await open).status, 200);
    expect((await stats())['bodies'], 1, reason: 'once');
  });
  test('whenBodyOver: when a body that does not end is given up', () async {
    await ask(head('/refusebody'));
    expect((await stats())['bodies'], 1);
  });
  test('whenBodyOver: at once, when the body is read no more', () async {
    await ask(head('/lateBodies'));
    await wait(700);
    expect((await stats())['bodies'], 1);
  });
  test('the timers of a request: these, and none after its answer', () async {
    await restart(env: <String, String>{'TIMERS': '1'});
    const int dog = 4000, deadline = 7000, answer = 3000, linger = 1000;
    Future<List<Object?>> active() async {
      // Its own three are those of /stats.
      final List<Object?> all = (await stats())['timers']! as List<Object?>;
      all
        ..remove(dog)
        ..remove(deadline);
      return all.where((Object? t) => t != 10000).toList()..sort();
    }

    expect(await active(), isEmpty);
    final Future<Seen> hang = ask(head('/hang', length: 0));
    await wait(200);
    expect(await active(), <int>[dog, deadline]);
    final Future<Seen> refused = ask(head('/refuse'));
    await wait(200);
    expect(await active(), <int>[
      linger,
      answer,
      dog,
      deadline,
    ], reason: 'answered: its watchdog is gone, and its deadline a new one');
    await refused;
    expect(await active(), <int>[dog, deadline]);
    expect((await hang).ms, inInclusiveRange(3800, 4600));
    await wait(100);
    expect(await active(), isEmpty);
  });
  test('the timers of the end: whatever hangs, it ends', () async {
    await restart(env: <String, String>{'TIMERS': '1'});
    process.kill();
    expect(await process.exitCode.timeout(const Duration(seconds: 2)), 0);
    await wait(50);
    expect(
      '$output'.split('\n'),
      containsAll(<String>['timer 9500', 'timer 200']),
    );
  });
  test('the server closes by itself: 70', () async {
    final Directory copy = Directory('${dir.path}/closes/lib/src')
      ..createSync(recursive: true);
    for (final File f in Directory('lib/src').listSync().whereType<File>()) {
      f.copySync('${copy.path}/${f.uri.pathSegments.last}');
    }
    final File server = File('${copy.path}/server.dart');
    const String at = '  serverStarted();\n';
    final String source = server.readAsStringSync();
    expect(at.allMatches(source), hasLength(1));
    server.writeAsStringSync(
      source.replaceFirst(
        at,
        '$at  Timer(const Duration(seconds: 1), server.close);\n',
      ),
    );
    File(
      'lib/function_server.dart',
    ).copySync('${copy.parent.path}/function_server.dart');
    final File echo = File('${copy.parent.path}/echo.dart');
    echo.writeAsStringSync(
      File(
        'test/echo_server.dart',
      ).readAsStringSync().replaceFirst('package:function_server/', ''),
    );
    final ProcessResult r = await Process.run(
      Platform.resolvedExecutable,
      <String>['compile', 'exe', echo.path, '-o', '${dir.path}/closes/server'],
    );
    expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
    await restart(binary: '${dir.path}/closes/server');
    expect((await ask(head('/', length: 2), then: bytes(2))).status, 200);
    expect(await process.exitCode.timeout(const Duration(seconds: 3)), 70);
  });

  test('SIGTERM after aborts: nothing is held, 0 at once', () async {
    for (final String how in <String>['close', 'rst', 'shutdown']) {
      unawaited(ask('${head('/')}aa', leave: how, after: 50).then((_) {}));
      unawaited(ask(head('/refuse'), leave: how, after: 50).then((_) {}));
    }
    await serves();
    await wait(2500);
    process.kill();
    expect(await process.exitCode.timeout(const Duration(seconds: 2)), 0);
    await wait(50);
    expect('$output', contains('"event":"exit","active":0'));
  });
  test(
    'SIGTERM with a request open: it is answered, none is accepted, 0',
    () async {
      final Future<Seen> open = ask(head('/slow', length: 0));
      await wait(300);
      process.kill();
      await wait(200);
      await expectLater(
        Socket.connect('127.0.0.1', port),
        throwsA(isA<SocketException>()),
      );
      expect((await open).status, 200);
      expect(await process.exitCode.timeout(const Duration(seconds: 3)), 0);
    },
  );
  test('mustEnd: the answer, then 70', () async {
    expect((await ask(head('/end', length: 0))).status, 200);
    expect(await process.exitCode.timeout(const Duration(seconds: 3)), 70);
  });
  for (final (String path, int status) in <(String, int)>[
    ('/endthrow', 500),
    ('/endstray', 500),
    ('/endhang', 504),
  ]) {
    test('mustEnd after a $status ($path): the answer, then 70', () async {
      expect((await ask(head(path, length: 0))).status, status);
      expect(await process.exitCode.timeout(const Duration(seconds: 3)), 70);
    });
  }
  test('a mustEnd that throws: its type in the log, and it goes on', () async {
    expect((await ask(head('/endbad', length: 0))).status, 200);
    expect((await ask(head('/', length: 2), then: bytes(2))).status, 200);
    expect('$output', contains('"event":"mustEnd","type":"StateError"'));
  });
  test('a stop that was taken back is not called, the next one is', () async {
    expect((await ask(head('/stopback', length: 0))).status, 504);
    expect((await stats())['waiting'], 7);
  });
  test('the port is taken: 70', () async {
    final Process second = await Process.start(
      '${dir.path}/server',
      <String>[],
      environment: <String, String>{'PORT': '$port'},
    );
    expect(await second.exitCode.timeout(const Duration(seconds: 3)), 70);
  });
  test('a connection that sends nothing is cut within 21 s', () async {
    final List<Seen> all = await Future.wait(<Future<Seen>>[
      ask('', wait: 22000),
      ask('POST / HTTP/1.1\r\nx: ', wait: 22000),
    ]);
    expect(all.where((Seen s) => s.end == 'open' || s.ms < 9000), isEmpty);
  });
}
