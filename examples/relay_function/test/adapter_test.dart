// The adapter alone: what a relay is given, and what of its answer is sent.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'harness.dart';

void main() {
  late Program program;
  late FakeGoogle google;
  late String binary;
  final Relay relay = relays.first;

  setUpAll(() async {
    binary = '${scratch.path}/adapter';
    final ProcessResult r = await Process.run(
      Platform.resolvedExecutable,
      <String>['compile', 'exe', 'test/adapter_server.dart', '-o', binary],
    );
    expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
  });
  setUp(() async {
    google = await FakeGoogle.start();
    program = await Program.start(
      relay,
      binary,
      more: <String, String>{'FAKE_PORT': '${google.port}'},
    );
  });
  tearDown(() async {
    await program.stop();
    await google.close();
  });

  Future<Seen> send(String h, {String then = ''}) =>
      ask(program.port, h, then: then, wait: 9000);
  Map<String, Object?> json(Seen s) =>
      jsonDecode(s.text.split('\r\n\r\n').last) as Map<String, Object?>;

  test(
    'a relay gets the method, the target, three headers and the body',
    () async {
      final Seen s = await send(
        '${head('/echo?a=b%20c', method: 'PUT', length: 2, app: 'A', user: 'U', more: 'X-Forwarded-For: 1.2.3.4\r\nForwarded: for=1.2.3.4\r\nX-Relay: a\r\nCookie: a=b\r\n')}h',
        then: 'i',
      );
      expect(s.status, 200);
      expect(json(s), <String, Object?>{
        'method': 'PUT',
        'uri': 'http://relay/echo?a=b%20c',
        'headers': <String, Object?>{
          'content-type': 'application/json',
          'x-firebase-appcheck': 'A',
          'authorization': 'Bearer U',
          'content-length': '2',
        },
        'context': 1,
        'body': 'hi',
      });
    },
  );

  test('of its answer come the status, the body and the headers', () async {
    final Seen s = await send('${head('/echo', length: 2)}hi');
    expect(headersOf(s)..remove('content-length'), <String, String>{
      'connection': 'close',
      'cache-control': 'no-store',
      'pragma': 'no-cache',
      'x-content-type-options': 'nosniff',
      'x-build': 'b1',
      'content-type': 'application/json',
      'retry-after': '7',
      'allow': 'POST',
      'content-security-policy': "default-src 'none'",
      'referrer-policy': 'origin',
    });
  });

  test('a header sent twice is neither of the two, and is there', () async {
    final Seen s = await send(
      '${head('/echo', length: 2, app: 'A', user: 'U', more: 'X-Firebase-AppCheck: B\r\nAuthorization: Bearer V\r\n')}hi',
    );
    final Object? headers = json(s)['headers'];
    expect(
      headers,
      allOf(
        containsPair('x-firebase-appcheck', 'A, B'),
        containsPair('authorization', 'Bearer U, Bearer V'),
      ),
    );
  });

  test('a chunked body', () async {
    final Seen s = await send(
      '${head('/echo', length: null)}2\r\nhi\r\n0\r\n\r\n',
    );
    expect(json(s)['body'], 'hi');
    expect(json(s)['headers'], isNot(contains('content-length')));
  });

  test('targets and types shelf cannot hold are refused', () async {
    for (final (String h, int status) in <(String, int)>[
      (head('http://relay/early', length: 0), 404),
      (head('*', method: 'OPTIONS', length: 0), 404),
      (head('/early', type: 'nonsense', length: 0), 415),
    ]) {
      expect((await send(h)).status, status, reason: h);
    }
    expect('${program.output}', isNot(contains('"event":"relay"')));
  });

  test('what would be lost of an answer is an error, never dropped', () async {
    for (final String path in <String>[
      for (final String name in <String>[
        'set-cookie',
        'x-other',
        'x-build',
        'cache-control',
        'access-control-allow-origin',
        'transfer-encoding',
        'www-authenticate',
      ])
        '/header?$name',
      '/connection',
      '/stream',
      '/badretry',
      '/html',
      '/own-read',
      '/second-read',
    ]) {
      final Seen s = await send(head(path, length: 0));
      expect(
        (s.status, headersOf(s)['retry-after']),
        (503, '60'),
        reason: path,
      );
      expect(s.text, endsWith('\r\n\r\n{}'), reason: path);
    }
    final Seen s = await send(head('/moved', length: 0));
    expect((s.status, headersOf(s)['location']), (303, 'https://a.b/c'));
  });

  test('the server reads the body, and refuses it', () async {
    for (final (String h, String then, int status) in <(String, String, int)>[
      ('${head('/guarded')}aa', '', 408),
      (head('/guarded', length: 101), 'a' * 101, 413),
      (
        '${head('/guarded', length: null)}65\r\n${'a' * 101}\r\n0\r\n\r\n',
        '',
        413,
      ),
      (
        '${head('/guarded', length: null, more: 'Connection: upgrade\r\n')}2\r\nhi\r\n0\r\n\r\n',
        '',
        400,
      ),
      (head('/guarded', length: 100), 'a' * 100, 202),
      (head('/guarded', length: 0), '', 204),
    ]) {
      expect((await send(h, then: then)).status, status, reason: h);
    }
  });

  test('a refusal on the head does not wait for the body', () async {
    final Seen s = await send('${head('/early')}aa');
    expect((s.status, s.ms < 1600), (403, true));
  });

  test(
    'errors: 503, 500 or 504, to be tried again, and the type only',
    () async {
      for (final (String path, int status, String? retry)
          in <(String, int, String?)>[
            ('/throw', 503, '60'),
            ('/stray', 500, '60'),
            ('/late', 504, '60'),
          ]) {
        final Seen s = await send(head(path, length: 0));
        expect(
          (s.status, headersOf(s)['retry-after']),
          (status, retry),
          reason: path,
        );
        expect(s.text, endsWith('\r\n\r\n{}'), reason: path);
      }
      expect(
        '${program.output}',
        contains('{"event":"relay","type":"StateError"}'),
      );
    },
  );

  test(
    'the log has what Google answered, and nothing a caller chose',
    () async {
      expect((await send(head('/notes', length: 0))).status, 204);
      await pause(100);
      expect(
        RegExp(
          '"event":"relay".*',
        ).allMatches('${program.output}').map((Match m) => m[0]),
        <String>[
          '"event":"relay","note":"Google Analytics unreachable (_Type)"}',
        ],
      );
    },
  );

  test('a forward goes out as it is, with a retry of its own', () async {
    expect((await send(head('/forward', length: 0))).status, 204);
    expect(google.bodies, <String>['hi', 'hi']);
    expect(google.headers.first['x-a'], 'b');
  });

  test('nothing is sent for a request that has its answer', () async {
    expect((await send(head('/late', length: 0))).status, 504);
    await pause(2000);
    expect(google.bodies, isEmpty);
  });

  test('what is on its way when the answer goes out is broken off', () async {
    google.delay = null;
    final Seen s = await send(head('/forward', length: 0));
    expect((s.status, s.ms < 2600), (504, true));
    await pause(300);
    expect((google.bodies.length, google.gone), (1, 1));
  });

  test('a relay can still give up by itself', () async {
    google.delay = null;
    final Seen s = await send(head('/own', length: 0));
    expect((s.status, s.ms < 1200), (503, true));
    await pause(200);
    expect(google.gone, 1);
  });
}
