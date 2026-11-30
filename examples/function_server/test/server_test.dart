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
