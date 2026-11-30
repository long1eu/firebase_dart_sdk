// The relay over a real socket, against clients that stall: each case asserts what the client gets (the
// refusal, when there is one) and that the connection then ends. The limits are injected and short; the
// defaults are pinned below.

@TestOn('vm')
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:cloud_functions/apple_relay.dart';
import 'package:cloud_functions/src/apple_serve.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

const Duration bodyTimeout = Duration(milliseconds: 600);
const Duration refusalGrace = Duration(milliseconds: 200);
const Duration idleTimeout = Duration(milliseconds: 400);
const Duration requestDeadline = Duration(seconds: 2);

/// How long a client waits before it calls the connection held.
const Duration patience = Duration(milliseconds: 3500);

Handler relay({bool verifyTokens = false, http.Client? client}) => relayHandler(
  RelayConfig(servicesId: 'com.example.web', verifyTokens: verifyTokens),
  client: client ?? MockClient((_) async => http.Response('down', 503)),
  bodyTimeout: bodyTimeout,
  refusalGrace: refusalGrace,
);

Future<HttpServer> start({
  Handler? handler,
  Duration requestDeadline = requestDeadline,
  Duration answerDeadline = const Duration(seconds: 20),
}) async {
  final HttpServer server = await serveRelay(
    handler ?? relay(),
    InternetAddress.loopbackIPv4,
    0,
    idleTimeout: idleTimeout,
    parseDeadline: const Duration(milliseconds: 300),
    requestDeadline: requestDeadline,
    answerDeadline: answerDeadline,
  );
  addTearDown(() => server.close(force: true));
  return server;
}

/// What a client saw: the status (null when there was no answer), everything it received, and when the
/// connection ended (null when it was still open after [patience]).
typedef Seen = ({int? status, String text, Duration? ended});

/// Sends [head], then a byte every 50 ms when [drip], and watches the connection.
Future<Seen> watch(int port, String head, {bool drip = false}) async {
  final Socket socket = await Socket.connect(
    InternetAddress.loopbackIPv4,
    port,
  );
  socket.done.ignore();
  final Stopwatch clock = Stopwatch()..start();
  final StringBuffer text = StringBuffer();
  final Completer<Duration?> end = Completer<Duration?>();
  void ended() {
    if (!end.isCompleted) {
      end.complete(clock.elapsed);
    }
  }

  socket.listen(
    (List<int> data) => text.write(latin1.decode(data)),
    onDone: ended,
    onError: (_) => ended(),
  );
  socket.add(latin1.encode(head));
  final Timer? dripping = drip
      ? Timer.periodic(
          const Duration(milliseconds: 50),
          (_) => socket.add(<int>[97]),
        )
      : null;
  final Duration? at = await end.future.timeout(
    patience,
    onTimeout: () => null,
  );
  dripping?.cancel();
  socket.destroy();
  final String all = text.toString();
  final Match? status = RegExp(r'^HTTP/1\.1 (\d{3}) ').firstMatch(all);
  return (
    status: status == null ? null : int.parse(status[1]!),
    text: all,
    ended: at,
  );
}

String head(
  String line, {
  String type = 'application/x-www-form-urlencoded',
  Object? length = 8000,
}) =>
    '$line HTTP/1.1\r\nHost: x\r\nContent-Type: $type\r\n'
    '${length == null ? 'Transfer-Encoding: chunked' : 'Content-Length: $length'}\r\n\r\n';

final String state = '54321.${'A' * 43}.${'b' * 43}';

void main() {
  const String chunk = '5\r\nabc';
  final List<({String name, String head, int status, Duration min})>
  cases = <({String name, String head, int status, Duration min})>[
    (name: '404', head: head('POST /nope'), status: 404, min: refusalGrace),
    (name: '405', head: head('PUT /apple'), status: 405, min: refusalGrace),
    (
      name: '405 to a HEAD',
      head: head('HEAD /apple'),
      status: 405,
      min: refusalGrace,
    ),
    (
      name: 'another content type',
      head: head('POST /apple', type: 'image/png'),
      status: 400,
      min: refusalGrace,
    ),
    (
      name: 'a content type that does not parse',
      head: head('POST /apple', type: ';;;'),
      status: 400,
      min: refusalGrace,
    ),
    (
      name: 'a declared length over the limit',
      head: head('POST /apple', length: 9000000),
      status: 413,
      min: refusalGrace,
    ),
    (
      name: '404, chunked',
      head: '${head('POST /nope', length: null)}$chunk',
      status: 404,
      min: refusalGrace,
    ),
    (
      name: 'an accepted request',
      head: head('POST /apple'),
      status: 408,
      min: bodyTimeout,
    ),
    (
      name: 'an accepted request, chunked',
      head: '${head('POST /apple', length: null)}$chunk',
      status: 408,
      min: bodyTimeout,
    ),
    (
      name: 'a chunked body over the limit that never ends',
      head: '${head('POST /apple', length: null)}20000\r\n${'a' * 0x20000}\r\n',
      status: 413,
      min: Duration.zero,
    ),
  ];
  for (final bool drip in <bool>[false, true]) {
    group(drip ? 'the rest of the body drips:' : 'the body is withheld:', () {
      for (final c in cases) {
        // Dripped letters are no chunk: dart:io ends those itself.
        if (drip && c.head.contains('chunked')) {
          continue;
        }
        test(c.name, () async {
          final HttpServer server = await start();
          final Seen seen = await watch(server.port, c.head, drip: drip);
          expect(seen.status, c.status);
          expect(seen.ended, isNotNull, reason: 'the connection is held');
          // The limit, and as long as a refusal again for a client still sending.
          expect(seen.ended, greaterThan(c.min * 0.9));
          expect(
            seen.ended,
            lessThan(c.min + refusalGrace + const Duration(milliseconds: 350)),
          );
          if (!c.head.startsWith('HEAD')) {
            expect(seen.text, endsWith('</html>'));
          }
          expect(
            seen.text,
            contains("content-security-policy: default-src 'none'"),
          );
        });
      }
    });
  }

  for (final bool drip in <bool>[false, true]) {
    test('a header that ${drip ? 'drips' : 'stalls'}: cut', () async {
      final HttpServer server = await start();
      final Seen seen = await watch(
        server.port,
        'POST /apple HTTP/1.1\r\nHost: x\r\nX-A: b',
        drip: drip,
      );
      expect(seen.status, isNull);
      expect(seen.ended, isNotNull, reason: 'the connection is held');
    });
  }

  test('nothing sent: cut', () async {
    final HttpServer server = await start();
    expect((await watch(server.port, '')).ended, isNotNull);
  });

  test('requests that shelf refuses before the handler: cut', () async {
    final HttpServer server = await start();
    for (final String request in <String>[
      'POST x HTTP/1.1\r\nHost: x\r\nContent-Length: 80\r\n\r\n',
      'POST /apple HTTP/1.1\r\nHost: [[\r\nContent-Length: 80\r\n\r\n',
    ]) {
      final Seen seen = await watch(server.port, request);
      expect(seen.ended, isNotNull, reason: 'the connection is held');
      expect(seen.ended, lessThan(requestDeadline * 0.5));
    }
  });

  // A byte that reaches a closed socket is answered with a reset, which discards what the client has not read yet.
  for (final ({String name, String head, int status, Duration answered}) c
      in <({String name, String head, int status, Duration answered})>[
        (
          name: 'its 404',
          head: head('POST /nope'),
          status: 404,
          answered: refusalGrace,
        ),
        (
          name: 'its 413',
          head: head('POST /apple', length: 9000000),
          status: 413,
          answered: refusalGrace,
        ),
        (
          name: 'its 408',
          head: head('POST /apple'),
          status: 408,
          answered: bodyTimeout,
        ),
      ]) {
    test('a client still sending when it is refused gets ${c.name}', () async {
      final HttpServer server = await start();
      // Raw, so that a failed write does not hide what can be read.
      final RawSocket socket = await RawSocket.connect(
        InternetAddress.loopbackIPv4,
        server.port,
      );
      socket.readEventsEnabled = false;
      socket.write(latin1.encode(c.head));
      await Future<void>.delayed(c.answered + const Duration(milliseconds: 50));
      socket.write(<int>[97]);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final List<int>? answer = socket.read();
      await socket.close();
      expect(
        latin1.decode(answer ?? <int>[]),
        allOf(startsWith('HTTP/1.1 ${c.status} '), endsWith('</html>')),
      );
    });
  }

  test(
    'a refused client that then finishes its body is let go at once',
    () async {
      final HttpServer server = await serveRelay(
        relayHandler(
          RelayConfig(servicesId: 'com.example.web'),
          refusalGrace: const Duration(seconds: 1),
        ),
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => server.close(force: true));
      final Socket socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        server.port,
      );
      final Future<String> answer = latin1.decodeStream(socket);
      socket.write(head('POST /nope', length: 4));
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      final Stopwatch watch = Stopwatch()..start();
      socket.write('body');
      expect(await answer, startsWith('HTTP/1.1 404 '));
      expect(watch.elapsed, lessThan(const Duration(milliseconds: 400)));
      socket.destroy();
    },
  );

  test('a keep-alive connection ends with its answer', () async {
    final HttpServer server = await start();
    final Seen seen = await watch(
      server.port,
      'GET /apple HTTP/1.1\r\nHost: x\r\n\r\n',
    );
    expect(seen.status, 405);
    expect(seen.text, contains('connection: close'));
    expect(seen.ended, lessThan(const Duration(milliseconds: 200)));
  });

  test(
    'a request the handler never answers: cut at the request deadline',
    () async {
      final HttpServer server = await start(
        handler: (_) => Completer<Response>().future,
      );
      final Seen seen = await watch(
        server.port,
        head('POST /apple', length: 0),
      );
      expect(seen.status, isNull);
      expect(seen.ended, isNotNull, reason: 'the connection is held');
      expect(seen.ended, greaterThan(requestDeadline * 0.9));
    },
  );

  test('a complete refused request gets its whole refusal at once', () async {
    final HttpServer server = await start();
    for (final ({String request, int status}) c
        in <({String request, int status})>[
          (request: head('POST /nope'), status: 404),
          (request: head('PUT /apple'), status: 405),
          (request: head('POST /apple', type: 'image/png'), status: 400),
        ]) {
      final Seen seen = await watch(server.port, '${c.request}${'a' * 8000}');
      expect(seen.status, c.status);
      expect(seen.text, endsWith('</html>'));
      expect(seen.ended, lessThan(refusalGrace));
    }
  });

  test('a body larger than the limit, sent whole, gets its 413', () async {
    final HttpServer server = await start();
    for (final String request in <String>[
      head('POST /apple', length: 300000) + 'a' * 300000,
      '${head('POST /apple', length: null)}493e0\r\n${'a' * 300000}\r\n0\r\n\r\n',
    ]) {
      final Seen seen = await watch(server.port, request);
      expect(seen.status, 413);
      expect(seen.text, endsWith('</html>'));
    }
  });

  test(
    'a form that arrives slowly, within the limit, is forwarded whole',
    () async {
      final HttpServer server = await start();
      final String body = Uri(
        queryParameters: <String, String>{
          'state': state,
          'code': 'c.1',
          'id_token': 'x.${'y' * 1200}.z',
        },
      ).query;
      final Socket socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        server.port,
      );
      final Future<String> answer = latin1.decodeStream(socket);
      socket.write(head('POST /apple', length: body.length));
      // Twice as long as a refusal waits, and less than the limit of the body.
      for (int i = 0; i < 4; i++) {
        await Future<void>.delayed(refusalGrace ~/ 2);
        socket.write(
          body.substring(i * body.length ~/ 4, (i + 1) * body.length ~/ 4),
        );
      }
      final String page = await answer.timeout(patience);
      expect(page, startsWith('HTTP/1.1 200 '));
      expect(page, contains('name="code" value="c.1"'));
      expect(page, endsWith('</script></body></html>'));
      socket.destroy();
    },
  );

  group('an answer that was started', () {
    // Larger than the socket buffers, so that it cannot be handed to the system whole: the relay's largest
    // page is 64 KiB of quotes escaped, and the page of a real answer is a few KiB.
    final String page = '${'p' * (24 * 1024 * 1024)}THE-END';

    /// Reads the answer only after [wait].
    Future<int> readAfter(HttpServer server, Duration wait) async {
      final Socket socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        server.port,
      );
      socket.done.ignore();
      final StreamSubscription<List<int>> reading = socket.listen(null)
        ..pause();
      final Completer<int> done = Completer<int>();
      int received = 0;
      reading
        ..onData((List<int> d) => received += d.length)
        ..onDone(() => done.complete(received))
        ..onError((_) => done.complete(received));
      socket.write('GET /apple HTTP/1.1\r\nHost: x\r\n\r\n');
      await Future<void>.delayed(wait);
      reading.resume();
      final int total = await done.future.timeout(const Duration(seconds: 10));
      socket.destroy();
      return total;
    }

    test('is not cut by the request deadline', () async {
      final HttpServer server = await start(
        handler: (_) => Response.ok(page),
        requestDeadline: const Duration(milliseconds: 300),
      );
      expect(
        await readAfter(server, const Duration(milliseconds: 900)),
        greaterThan(page.length),
      );
    });

    test('is cut when nobody reads it', () async {
      final HttpServer server = await start(
        handler: (_) => Response.ok(page),
        answerDeadline: const Duration(milliseconds: 300),
      );
      expect(
        await readAfter(server, const Duration(milliseconds: 900)),
        lessThan(page.length),
      );
    });

    test('the form page of a code is whole and ends the connection', () async {
      final HttpServer server = await start(
        requestDeadline: const Duration(milliseconds: 300),
      );
      final String body = 'state=$state&code=c.1&error=e';
      final Seen seen = await watch(
        server.port,
        '${head('POST /apple', length: body.length)}$body',
      );
      expect(seen.status, 200);
      expect(seen.text, endsWith('</script></body></html>'));
      expect(seen.ended, isNotNull);
    });
  });

  test('Apple\'s keys are slow: the answer is not cut', () async {
    final HttpServer server = await start(
      handler: relay(
        verifyTokens: true,
        client: MockClient((_) async {
          await Future<void>.delayed(const Duration(seconds: 1));
          return http.Response('down', 503);
        }),
      ),
    );
    String part(Object json) =>
        base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
    final String token =
        '${part(<String, String>{'alg': 'RS256', 'kid': 'k'})}.'
        '${part(<String, Object>{'iss': appleIssuer, 'aud': 'com.example.web', 'exp': 9999999999})}.AA';
    final String body = 'state=$state&id_token=$token';
    final Seen seen = await watch(
      server.port,
      '${head('POST /apple', length: body.length)}$body',
    );
    expect(seen.status, 502);
  });

  test(
    'many stalled connections are all freed, and the relay serves',
    () async {
      final HttpServer server = await start();
      final List<Socket> held = <Socket>[];
      int ended = 0;
      final List<String> stalls = <String>[
        head('POST /nope'),
        head('POST /apple'),
        'POST /apple HTTP/1.1\r\nHost: x\r\nX-A: b',
        '',
      ];
      for (int i = 0; i < 100; i++) {
        final Socket socket = await Socket.connect(
          InternetAddress.loopbackIPv4,
          server.port,
        );
        socket.done.ignore();
        socket.listen((_) {}, onDone: () => ended++, onError: (_) => ended++);
        socket.write(stalls[i % stalls.length]);
        held.add(socket);
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(server.connectionsInfo().total, greaterThan(0));
      await Future<void>.delayed(bodyTimeout + idleTimeout * 2);
      expect(server.connectionsInfo().total, 0);
      expect(ended, 100);
      expect(
        (await watch(
          server.port,
          'GET /apple HTTP/1.1\r\nHost: x\r\n\r\n',
        )).status,
        405,
      );
      for (final Socket socket in held) {
        socket.destroy();
      }
    },
  );

  test(
    'a body is copied: a chunk does not keep the buffer it was read into',
    () async {
      final String body = 'state=$state&code=c.1&error=e';
      // dart:io emits a body in views of whole socket reads, which can be nearly all chunk extensions.
      final Uint8List read = utf8.encode('$body${'x' * 60000}');
      final StreamController<List<int>> stream = StreamController<List<int>>(
        sync: true,
      );
      final Future<Response> answer = Future<Response>.value(
        relay()(posted(stream.stream)),
      );
      stream.add(Uint8List.sublistView(read, 0, body.length));
      read.fillRange(0, read.length, 0x21);
      unawaited(stream.close());
      expect((await answer).statusCode, 200);
    },
  );

  test('a form of exactly the largest size is forwarded', () async {
    final String form = 'state=$state&code=c.1&error=';
    for (final (int size, int status) in <(int, int)>[
      (maxBodyBytes, 200),
      (maxBodyBytes + 1, 413),
    ]) {
      final Response response = await relay()(
        posted(Stream<List<int>>.value(utf8.encode(form.padRight(size, 'e')))),
      );
      expect(response.statusCode, status);
    }
  });

  for (final String failure in <String>['too large', 'late']) {
    test('what arrives after a body was $failure is not even read', () async {
      final StreamController<List<int>> body = StreamController<List<int>>();
      final Future<Response> answer = Future<Response>.value(
        relay()(posted(body.stream)),
      );
      body.add(Uint8List(failure == 'late' ? 10 : maxBodyBytes + 1));
      expect((await answer).statusCode, failure == 'late' ? 408 : 413);
      final UnreadChunk chunk = UnreadChunk();
      body.add(chunk);
      await body.close();
      expect(chunk.reads, 0);
    });
  }

  test('a refusal that stays open has its length', () async {
    final HttpServer server = await start();
    final Seen seen = await watch(server.port, head('POST /nope'));
    final List<String> parts = seen.text.split('\r\n\r\n');
    expect(parts.first, contains('content-length: ${parts.last.length}'));
    expect(parts.first, isNot(contains('transfer-encoding')));
  });

  test('an error outside a request is logged by its type only', () async {
    final List<String> log = <String>[];
    await IOOverrides.runZoned(() async {
      final HttpServer server = await start(
        handler: (_) {
          Timer.run(() => throw StateError('MARKER'));
          return Response.ok('');
        },
      );
      await watch(server.port, 'GET /apple HTTP/1.1\r\nHost: x\r\n\r\n');
    }, stderr: () => FakeStderr(log));
    expect(log, <String>['apple_relay: StateError']);
  });

  for (final String phase in <String>['body', 'linger', 'answer', 'handler']) {
    test('no timer outlives a client that goes away in its $phase', () async {
      final ReceivePort exit = ReceivePort();
      final ReceivePort errors = ReceivePort();
      final List<Object?> failures = <Object?>[];
      errors.listen(failures.add);
      addTearDown(() {
        exit.close();
        errors.close();
      });
      await Isolate.spawn(
        abortAndClose,
        phase,
        onExit: exit.sendPort,
        onError: errors.sendPort,
      );
      // The default deadlines are 60 s: one left behind would hold the isolate that long.
      await exit.first.timeout(const Duration(seconds: 15));
      expect(failures, isEmpty);
    });
  }

  test('a body that breaks off is a 400, and nothing is thrown', () async {
    final StreamController<List<int>> body = StreamController<List<int>>();
    body
      // A whole form, which must not be taken for one.
      ..add(utf8.encode('state=$state&error=e'))
      ..addError(const HttpException('connection closed'));
    final Response response = await relay()(
      Request(
        'POST',
        Uri.parse('https://relay.test/apple'),
        headers: <String, String>{
          'content-type': 'application/x-www-form-urlencoded',
        },
        body: body.stream,
      ),
    );
    expect(response.statusCode, 400);
  });

  test('the default limits leave time for a slow phone and for the answer', () {
    // A form of 4 KiB needs 140 bytes a second.
    expect(defaultBodyTimeout, const Duration(seconds: 30));
    expect(defaultRefusalGrace, const Duration(seconds: 2));
    // The body, and Apple's keys (at most 10 seconds) twice.
    expect(
      defaultRequestDeadline,
      greaterThan(defaultBodyTimeout + const Duration(seconds: 20)),
    );
  });
}

/// A post of the form [body] on the relay's path.
Request posted(Stream<List<int>> body) => Request(
  'POST',
  Uri.parse('https://relay.test/apple'),
  headers: <String, String>{
    'content-type': 'application/x-www-form-urlencoded',
  },
  body: body,
);

/// Counts every look at what it holds.
class UnreadChunk extends ListBase<int> {
  int reads = 0;

  @override
  int get length {
    reads++;
    return 10;
  }

  @override
  set length(int value) => throw UnsupportedError('length');

  @override
  int operator [](int index) {
    reads++;
    return 0;
  }

  @override
  void operator []=(int index, int value) => throw UnsupportedError('[]=');
}

class FakeStderr implements Stdout {
  FakeStderr(this.lines);

  final List<String> lines;

  @override
  void writeln([Object? object = '']) => lines.add('$object');

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Runs in its own isolate: 20 clients go away in [phase] of their request, then the server is closed by force.
Future<void> abortAndClose(String phase) async {
  final Completer<void> release = Completer<void>();
  final HttpServer server = await serveRelay(
    switch (phase) {
      'answer' => (Request _) => Response.ok('p' * (8 * 1024 * 1024)),
      'handler' => (Request _) async {
        await release.future;
        return Response.ok('late');
      },
      _ => relayHandler(
        RelayConfig(servicesId: 'com.example.web'),
        refusalGrace: const Duration(milliseconds: 200),
      ),
    },
    InternetAddress.loopbackIPv4,
    0,
  );
  final List<Socket> clients = <Socket>[];
  for (int i = 0; i < 20; i++) {
    final Socket socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      server.port,
    );
    socket.done.ignore();
    final StreamSubscription<List<int>> reading = socket.listen(
      (_) {},
      onError: (_) {},
    );
    if (phase == 'answer') {
      reading.pause();
    }
    socket.write(switch (phase) {
      'answer' || 'handler' => 'GET /apple HTTP/1.1\r\nHost: x\r\n\r\n',
      'linger' => head('POST /nope'),
      _ => '${head('POST /apple')}abc',
    });
    await socket.flush();
    clients.add(socket);
  }
  await Future<void>.delayed(const Duration(milliseconds: 300));
  for (final Socket client in clients) {
    client.destroy();
  }
  await Future<void>.delayed(const Duration(milliseconds: 300));
  release.complete();
  await Future<void>.delayed(const Duration(milliseconds: 100));
  await server.close(force: true);
}
