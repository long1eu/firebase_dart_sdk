import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:cloud_functions/relay_guard.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

/// Accepts App Check tokens starting with `app-ok` (app `1:1:web:a`, or `1:1:web:b` for `app-ok-other-app`) and
/// ID tokens starting with `user-ok` (uid `u1`, or the rest after `user-ok-`); `broken` stands for keys that
/// could not be fetched.
final class _Verifier implements CallerVerifier {
  @override
  Future<String> appIdOf(String token) async {
    if (token == 'broken') {
      throw StateError('keys unavailable');
    }
    if (!token.startsWith('app-ok')) {
      throw const CallerRejected('bad app check');
    }
    return token == 'app-ok-other-app' ? '1:1:web:b' : '1:1:web:a';
  }

  @override
  Future<String> uidOf(String token) async {
    if (!token.startsWith('user-ok')) {
      throw const CallerRejected('bad id token');
    }
    return token == 'user-ok' ? 'u1' : token.substring('user-ok-'.length);
  }
}

void main() {
  late List<String> logs;
  late DateTime now;
  late List<Caller> seen;

  Handler handler({
    bool requireAppCheck = true,
    bool requireUser = false,
    int maxPerCaller = 60,
    int maxPerApp = 3000,
    int maxPerMinute = 10000,
    int trustedProxyHops = 0,
    String? path,
    Duration bodyTimeout = const Duration(seconds: 10),
    Duration refusalGrace = const Duration(seconds: 2),
  }) => const Pipeline()
      .addMiddleware(
        relayGuard(
          verifier: _Verifier(),
          requireAppCheck: requireAppCheck,
          requireUser: requireUser,
          maxBodyBytes: 1024,
          maxPerCallerPerMinute: maxPerCaller,
          maxPerAppPerMinute: maxPerApp,
          maxPerMinute: maxPerMinute,
          trustedProxyHops: trustedProxyHops,
          path: path,
          bodyTimeout: bodyTimeout,
          refusalGrace: refusalGrace,
          clock: () => now,
          log: logs.add,
        ),
      )
      .addHandler((Request request) {
        seen.add(callerOf(request));
        return Response.ok(utf8.decode(bodyOf(request)));
      });

  Request post({
    String body = '{"message":"x"}',
    Map<String, String> headers = const <String, String>{
      'x-firebase-appcheck': 'app-ok',
    },
    String method = 'POST',
    String contentType = 'application/json',
    String path = 'errors',
  }) => Request(
    method,
    Uri.parse('http://relay.test/$path'),
    body: body,
    headers: <String, String>{'content-type': contentType, ...headers},
  );

  setUp(() {
    logs = <String>[];
    now = DateTime.utc(2026, 11, 28, 12);
    seen = <Caller>[];
  });

  test(
    'a valid request reaches the handler with its caller and body',
    () async {
      final Response response = await handler()(
        post(
          headers: <String, String>{
            'x-firebase-appcheck': 'app-ok',
            'authorization': 'Bearer user-ok',
          },
        ),
      );
      expect(response.statusCode, 200);
      expect(await response.readAsString(), '{"message":"x"}');
      expect(seen.single.appId, '1:1:web:a');
      expect(seen.single.uid, 'u1');
    },
  );

  test(
    'only POST of JSON, only the given path; refusals close the connection',
    () async {
      expect((await handler()(post(method: 'GET', body: ''))).statusCode, 405);
      expect(
        (await handler()(post(contentType: 'text/plain'))).statusCode,
        415,
      );
      final Response wrong = await handler(path: 'errors')(post(path: 'other'));
      expect(wrong.statusCode, 404);
      expect(wrong.headers['connection'], 'close');
      expect((await handler(path: 'errors')(post())).statusCode, 200);
    },
  );

  test('a body over the limit is refused, declared or streamed', () async {
    expect((await handler()(post(body: 'x' * 2000))).statusCode, 413);
    final Request streamed = Request(
      'POST',
      Uri.parse('http://relay.test/errors'),
      body: Stream<List<int>>.fromIterable(<List<int>>[
        List<int>.filled(800, 32),
        List<int>.filled(800, 32),
      ]),
      headers: <String, String>{
        'content-type': 'application/json',
        'x-firebase-appcheck': 'app-ok',
      },
    );
    expect((await handler()(streamed)).statusCode, 413);
    expect(seen, isEmpty);
  });

  test(
    'a body that does not arrive in time is 408; one that breaks off is 400',
    () async {
      final StreamController<List<int>> never = StreamController<List<int>>();
      final Response slow =
          await handler(bodyTimeout: const Duration(milliseconds: 300))(
            Request(
              'POST',
              Uri.parse('http://relay.test/errors'),
              body: never.stream,
              headers: <String, String>{
                'content-type': 'application/json',
                'x-firebase-appcheck': 'app-ok',
              },
            ),
          );
      expect(slow.statusCode, 408);
      await never.close();
      final Response broken = await handler()(
        Request(
          'POST',
          Uri.parse('http://relay.test/errors'),
          body: Stream<List<int>>.error(
            const HttpException('connection closed'),
          ),
          headers: <String, String>{
            'content-type': 'application/json',
            'x-firebase-appcheck': 'app-ok',
          },
        ),
      );
      expect(broken.statusCode, 400);
    },
  );

  test('a missing or invalid App Check token is 401 without detail', () async {
    final Response missing = await handler()(
      post(headers: const <String, String>{}),
    );
    expect(missing.statusCode, 401);
    expect(await missing.readAsString(), isEmpty);
    expect(
      (await handler()(
        post(headers: <String, String>{'x-firebase-appcheck': 'forged'}),
      )).statusCode,
      401,
    );
    expect(logs, <String>[
      'refused: no App Check token',
      'refused: bad app check',
    ]);
  });

  test(
    'App Check can be optional; a token that is present is still checked',
    () async {
      expect(
        (await handler(requireAppCheck: false)(
          post(headers: const <String, String>{}),
        )).statusCode,
        200,
      );
      expect(
        (await handler(requireAppCheck: false)(
          post(headers: <String, String>{'x-firebase-appcheck': 'forged'}),
        )).statusCode,
        401,
      );
    },
  );

  test(
    'an ID token that is present is checked; requireUser; the bearer form',
    () async {
      expect((await handler(requireUser: true)(post())).statusCode, 401);
      expect((await handler()(post())).statusCode, 200);
      for (final String value in <String>[
        'Bearer bad',
        'bearer user-ok',
        'Bearer  user-ok',
        'Bearer ',
        'Basic abc',
      ]) {
        expect(
          (await handler()(
            post(
              headers: <String, String>{
                'x-firebase-appcheck': 'app-ok',
                'authorization': value,
              },
            ),
          )).statusCode,
          401,
          reason: value,
        );
      }
    },
  );

  test('a verifier that cannot check is 503 with Retry-After', () async {
    final Response response = await handler()(
      post(headers: <String, String>{'x-firebase-appcheck': 'broken'}),
    );
    expect(response.statusCode, 503);
    expect(response.headers['retry-after'], '30');
  });

  group('rate limits', () {
    Request asUser(String user, {String token = 'app-ok'}) => post(
      headers: <String, String>{
        'x-firebase-appcheck': token,
        'authorization': 'Bearer user-ok-$user',
      },
    );

    test('per user, freed after a minute', () async {
      final Handler h = handler(maxPerCaller: 3);
      for (int i = 0; i < 3; i++) {
        expect((await h(asUser('a', token: 'app-ok-$i'))).statusCode, 200);
      }
      final Response limited = await h(asUser('a', token: 'app-ok-9'));
      expect(limited.statusCode, 429);
      expect(limited.headers['retry-after'], '60');
      expect((await h(asUser('b', token: 'app-ok-10'))).statusCode, 200);
      now = now.add(const Duration(seconds: 61));
      expect((await h(asUser('a', token: 'app-ok-11'))).statusCode, 200);
    });

    test(
      'per App Check token: many accounts do not multiply the budget',
      () async {
        final Handler h = handler(maxPerCaller: 3);
        int admitted = 0;
        for (int i = 0; i < 50; i++) {
          if ((await h(asUser('account-$i'))).statusCode == 200) {
            admitted++;
          }
        }
        expect(admitted, 3);
      },
    );

    test('per app, and in all', () async {
      final Handler perApp = handler(maxPerApp: 5);
      int admitted = 0;
      for (int i = 0; i < 10; i++) {
        if ((await perApp(
              post(
                headers: <String, String>{'x-firebase-appcheck': 'app-ok-$i'},
              ),
            )).statusCode ==
            200) {
          admitted++;
        }
      }
      expect(admitted, 5);
      expect(
        (await perApp(
          post(
            headers: <String, String>{
              'x-firebase-appcheck': 'app-ok-other-app',
            },
          ),
        )).statusCode,
        200,
      );
      final Handler all = handler(maxPerMinute: 2);
      expect(
        (await all(
          post(headers: <String, String>{'x-firebase-appcheck': 'app-ok-1'}),
        )).statusCode,
        200,
      );
      expect(
        (await all(
          post(
            headers: <String, String>{
              'x-firebase-appcheck': 'app-ok-other-app',
            },
          ),
        )).statusCode,
        200,
      );
      expect(
        (await all(
          post(headers: <String, String>{'x-firebase-appcheck': 'app-ok-2'}),
        )).statusCode,
        429,
      );
    });

    test(
      'without App Check, per address: X-Forwarded-For counts only with trusted hops, from the right',
      () async {
        Request from(String forwarded) =>
            post(headers: <String, String>{'x-forwarded-for': forwarded});
        final Handler untrusted = handler(
          requireAppCheck: false,
          maxPerCaller: 2,
        );
        // Without trusted hops the header is ignored: here every request comes from "unknown".
        expect((await untrusted(from('1.1.1.1'))).statusCode, 200);
        expect((await untrusted(from('2.2.2.2'))).statusCode, 200);
        expect((await untrusted(from('3.3.3.3'))).statusCode, 429);

        final Handler proxied = handler(
          requireAppCheck: false,
          maxPerCaller: 2,
          trustedProxyHops: 1,
        );
        // A caller cannot choose its address by prepending entries: the last one is what the proxy saw.
        expect((await proxied(from('9.9.9.1, 5.5.5.5'))).statusCode, 200);
        expect((await proxied(from('9.9.9.2, 5.5.5.5'))).statusCode, 200);
        expect((await proxied(from('9.9.9.3, 5.5.5.5'))).statusCode, 429);
        expect((await proxied(from('6.6.6.6'))).statusCode, 200);
        // IPv6 counts per /64.
        expect((await proxied(from('2001:db8:1:2::1'))).statusCode, 200);
        expect((await proxied(from('2001:db8:1:2::2'))).statusCode, 200);
        expect((await proxied(from('2001:db8:1:2:ffff::3'))).statusCode, 429);
      },
    );
  });

  test('serveGuarded destroys a connection that never sends its body', () async {
    final HttpServer server = await serveGuarded(
      handler(),
      InternetAddress.loopbackIPv4,
      0,
      connectionDeadline: const Duration(milliseconds: 500),
    );
    addTearDown(() => server.close(force: true));
    final Socket socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      server.port,
    );
    socket.write(
      'POST /errors HTTP/1.1\r\nHost: x\r\nContent-Type: application/json\r\nContent-Length: 50\r\n\r\n',
    );
    await socket.flush();
    final Stopwatch watch = Stopwatch()..start();
    await socket.drain<void>().timeout(const Duration(seconds: 5));
    expect(watch.elapsed, lessThan(const Duration(seconds: 4)));
    socket.destroy();
  });

  group(
    'a refusal reaches a client that withholds its body, and frees the connection:',
    () {
      const String chunked = 'Transfer-Encoding: chunked\r\n\r\n';
      for (final ({
            String name,
            int status,
            String line,
            String type,
            String token,
            String rest,
          })
          c
          in <
            ({
              String name,
              int status,
              String line,
              String type,
              String token,
              String rest,
            })
          >[
            (
              name: '404',
              status: 404,
              line: 'POST /other',
              type: 'application/json',
              token: 'app-ok',
              rest: 'Content-Length: 50\r\n\r\n',
            ),
            (
              name: '405',
              status: 405,
              line: 'PUT /errors',
              type: 'application/json',
              token: 'app-ok',
              rest: 'Content-Length: 50\r\n\r\n',
            ),
            (
              name: '415',
              status: 415,
              line: 'POST /errors',
              type: 'image/png',
              token: 'app-ok',
              rest: 'Content-Length: 50\r\n\r\n',
            ),
            (
              name: '415, a type that does not parse',
              status: 415,
              line: 'POST /errors',
              type: ';;;',
              token: 'app-ok',
              rest: 'Content-Length: 50\r\n\r\n',
            ),
            (
              name: '413, declared',
              status: 413,
              line: 'POST /errors',
              type: 'application/json',
              token: 'app-ok',
              rest: 'Content-Length: 5000\r\n\r\n',
            ),
            (
              name: '413, streamed',
              status: 413,
              line: 'POST /errors',
              type: 'application/json',
              token: 'app-ok',
              rest: '${chunked}800\r\n${'a' * 2048}\r\n',
            ),
            (
              name: '401',
              status: 401,
              line: 'POST /errors',
              type: 'application/json',
              token: 'forged',
              rest: 'Content-Length: 50\r\n\r\n',
            ),
            (
              name: '503',
              status: 503,
              line: 'POST /errors',
              type: 'application/json',
              token: 'broken',
              rest: 'Content-Length: 50\r\n\r\n',
            ),
            (
              name: '429',
              status: 429,
              line: 'POST /errors',
              type: 'application/json',
              token: 'app-ok',
              rest: '${chunked}5\r\nabc',
            ),
            (
              name: '408',
              status: 408,
              line: 'POST /errors',
              type: 'application/json',
              token: 'app-ok',
              rest: 'Content-Length: 50\r\n\r\n',
            ),
          ]) {
        test(c.name, () async {
          final HttpServer server = await serveGuarded(
            handler(
              path: 'errors',
              bodyTimeout: const Duration(milliseconds: 300),
              refusalGrace: const Duration(milliseconds: 150),
              maxPerCaller: c.status == 429 ? 0 : 60,
            ),
            InternetAddress.loopbackIPv4,
            0,
            connectionDeadline: const Duration(seconds: 2),
          );
          addTearDown(() => server.close(force: true));
          final Socket socket = await Socket.connect(
            InternetAddress.loopbackIPv4,
            server.port,
          );
          final Stopwatch watch = Stopwatch()..start();
          final Future<String> answer = latin1.decodeStream(socket);
          socket.write(
            '${c.line} HTTP/1.1\r\nHost: x\r\nX-Firebase-AppCheck: ${c.token}\r\n'
            'Content-Type: ${c.type}\r\n${c.rest}',
          );
          expect(await answer, startsWith('HTTP/1.1 ${c.status} '));
          expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
          socket.destroy();
        });
      }
    },
  );

  test(
    'a body is copied: a chunk does not keep the buffer it was read into',
    () async {
      // dart:io emits a body in views of whole socket reads, which can be nearly all chunk extensions.
      final Uint8List read = utf8.encode('{}${'x' * 60000}');
      final StreamController<List<int>> body = StreamController<List<int>>(
        sync: true,
      );
      final Future<Response> answer = Future<Response>.value(
        handler()(streamed(body.stream)),
      );
      while (!body.hasListener) {
        await Future<void>.delayed(Duration.zero);
      }
      body.add(Uint8List.sublistView(read, 0, 2));
      read.fillRange(0, read.length, 0x21);
      unawaited(body.close());
      expect(await (await answer).readAsString(), '{}');
    },
  );

  for (final String failure in <String>['too large', 'late']) {
    test('what arrives after a body was $failure is not even read', () async {
      final StreamController<List<int>> body = StreamController<List<int>>();
      final Future<Response> answer = Future<Response>.value(
        handler(bodyTimeout: const Duration(milliseconds: 100))(
          streamed(body.stream),
        ),
      );
      body.add(Uint8List(failure == 'late' ? 10 : 1025));
      expect((await answer).statusCode, failure == 'late' ? 408 : 413);
      final _UnreadChunk chunk = _UnreadChunk();
      body.add(chunk);
      await body.close();
      expect(chunk.reads, 0);
    });
  }

  for (final int status in <int>[404, 413, 408]) {
    test('a body that breaks off is not waited for: $status', () async {
      final StreamController<List<int>> body = StreamController<List<int>>();
      final Future<Response> answer = Future<Response>.value(
        handler(
          path: status == 404 ? 'other' : null,
          bodyTimeout: const Duration(milliseconds: 100),
          refusalGrace: const Duration(seconds: 5),
        )(streamed(body.stream)),
      );
      final Stopwatch watch = Stopwatch()..start();
      if (status == 413) {
        body.add(Uint8List(1025));
      }
      if (status != 404) {
        await answer;
      }
      body.addError(const HttpException('connection closed'));
      final Response response = await answer;
      expect(response.statusCode, status);
      await response.read().drain<void>();
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
    });
  }

  test('a body of exactly the largest size is accepted', () async {
    final Response response = await handler()(
      streamed(Stream<List<int>>.value(Uint8List(1024))),
    );
    expect(response.statusCode, 200);
  });

  group('a refused client that is still sending', () {
    Future<(HttpServer, RawSocket)> connect(
      String head, {
      Duration bodyTimeout = const Duration(seconds: 3),
      Duration refusalGrace = const Duration(milliseconds: 100),
    }) async {
      final HttpServer server = await serveGuarded(
        handler(
          path: 'errors',
          bodyTimeout: bodyTimeout,
          refusalGrace: refusalGrace,
        ),
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => server.close(force: true));
      // Raw, so that a failed write does not hide what can be read.
      final RawSocket socket = await RawSocket.connect(
        InternetAddress.loopbackIPv4,
        server.port,
      );
      addTearDown(socket.close);
      socket.readEventsEnabled = false;
      socket.write(latin1.encode(head));
      return (server, socket);
    }

    String post(String path, String token, {int length = 50}) =>
        'POST /$path HTTP/1.1\r\nHost: x\r\nX-Firebase-AppCheck: $token\r\n'
        'Content-Type: application/json\r\nContent-Length: $length\r\n\r\n';

    final Map<int, String> refused = <int, String>{
      404: post('other', 'app-ok'),
      401: post('errors', 'forged'),
      503: post('errors', 'broken'),
      408: post('errors', 'app-ok'),
      413:
          'POST /errors HTTP/1.1\r\nHost: x\r\nX-Firebase-AppCheck: app-ok\r\n'
          'Content-Type: application/json\r\nTransfer-Encoding: chunked\r\n\r\n'
          '800\r\n${'a' * 2048}\r\n',
    };
    for (final MapEntry<int, String> e in refused.entries) {
      test('gets its ${e.key}', () async {
        final (HttpServer _, RawSocket socket) = await connect(
          e.value,
          bodyTimeout: e.key == 408
              ? const Duration(milliseconds: 200)
              : const Duration(seconds: 3),
        );
        // Answered, and then a byte: one that reaches a closed socket is answered with a reset, which discards
        // what the client has not read yet.
        await Future<void>.delayed(
          Duration(
            milliseconds: switch (e.key) {
              408 => 250,
              413 => 50,
              _ => 150,
            },
          ),
        );
        socket.write(<int>[97]);
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(
          latin1.decode(socket.read() ?? <int>[]),
          // Whole: a client that has only the head waits for the rest.
          allOf(startsWith('HTTP/1.1 ${e.key} '), endsWith('Refused.\n')),
        );
      });
    }

    for (final int status in <int>[404, 401, 503, 413]) {
      test('and then finishes is let go at once with its $status', () async {
        final (HttpServer server, RawSocket socket) = await connect(
          refused[status]!,
          refusalGrace: const Duration(seconds: 1),
        );
        // After its answer (a 413 comes at once), and well within the time it stays.
        await Future<void>.delayed(
          Duration(milliseconds: status == 413 ? 300 : 1300),
        );
        expect(server.connectionsInfo().total, 1);
        socket.write(latin1.encode(status == 413 ? '0\r\n\r\n' : 'a' * 50));
        await Future<void>.delayed(const Duration(milliseconds: 200));
        expect(
          latin1.decode(socket.read() ?? <int>[]),
          startsWith('HTTP/1.1 $status '),
        );
        expect(server.connectionsInfo().total, 0);
      });
    }

    for (final int status in <int>[404, 413, 408]) {
      test('and withholds its body holds no connection longer than the grace '
          'again, whatever the body may take: $status', () async {
        final (HttpServer server, RawSocket _) = await connect(
          refused[status]!,
          bodyTimeout: status == 408
              ? const Duration(milliseconds: 300)
              : const Duration(seconds: 10),
          refusalGrace: const Duration(milliseconds: 300),
        );
        await Future<void>.delayed(
          Duration(milliseconds: status == 413 ? 100 : 450),
        );
        expect(server.connectionsInfo().total, 1);
        await Future<void>.delayed(const Duration(milliseconds: 450));
        expect(server.connectionsInfo().total, 0);
      });
    }

    // A slot that was not given back would be missing in the second and third round.
    test('is one of 20 at a time that stay after their answer', () async {
      final List<HttpServer> servers = <HttpServer>[
        for (int i = 0; i < 2; i++)
          await serveGuarded(
            handler(
              path: 'errors',
              refusalGrace: const Duration(milliseconds: 700),
            ),
            InternetAddress.loopbackIPv4,
            0,
          ),
      ];
      for (final HttpServer server in servers) {
        addTearDown(() => server.close(force: true));
      }
      int held() => servers.fold(
        0,
        (int n, HttpServer s) => n + s.connectionsInfo().total,
      );
      for (int round = 0; round < 3; round++) {
        final List<Socket> sockets = <Socket>[];
        int answered = 0;
        for (int i = 0; i < 400; i++) {
          // The limit is of the process, not of one middleware.
          final Socket socket = await Socket.connect(
            InternetAddress.loopbackIPv4,
            servers[i % 2].port,
          );
          socket.done.ignore();
          bool first = true;
          socket.listen((_) {
            if (first) {
              answered++;
            }
            first = false;
          }, onError: (_) {});
          socket.write(i % 4 < 2 ? refused[404]! : refused[401]!);
          sockets.add(socket);
        }
        final Stopwatch watch = Stopwatch()..start();
        while (answered < 400 && watch.elapsed < const Duration(seconds: 5)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(answered, 400);
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(held(), inInclusiveRange(1, 20));
        if (round == 0) {
          // They go away while they are waited for.
          for (final Socket socket in sockets) {
            socket.destroy();
          }
        }
        await Future<void>.delayed(
          Duration(milliseconds: round == 0 ? 200 : 900),
        );
        expect(held(), 0);
      }
    });
  });

  test('closing a serveGuarded server frees its port', () async {
    final HttpServer server = await serveGuarded(
      handler(),
      InternetAddress.loopbackIPv4,
      0,
    );
    final int port = server.port;
    await server.close(force: true);
    final ServerSocket again = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      port,
    );
    await again.close();
  });

  for (final bool request in <bool>[false, true]) {
    test('an isolate ends soon after it closes a serveGuarded server '
        '(${request ? 'after a keep-alive request' : 'unused'})', () async {
      final ReceivePort exit = ReceivePort();
      final ReceivePort errors = ReceivePort();
      final List<Object?> failures = <Object?>[];
      errors.listen(failures.add);
      addTearDown(() {
        exit.close();
        errors.close();
      });
      final Stopwatch watch = Stopwatch()..start();
      await Isolate.spawn(
        _serveAndClose,
        request,
        onExit: exit.sendPort,
        onError: errors.sendPort,
      );
      await exit.first.timeout(const Duration(seconds: 10));
      expect(failures, isEmpty);
      // The connection deadline is 20 s: a timer left behind would hold the isolate that long.
      expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
    });
  }

  test('serveGuarded answers a complete request normally', () async {
    final HttpServer server = await serveGuarded(
      handler(),
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(() => server.close(force: true));
    final HttpClient client = HttpClient();
    addTearDown(client.close);
    final HttpClientRequest request = await client.post(
      '127.0.0.1',
      server.port,
      '/errors',
    );
    request.headers
      ..contentType = ContentType.json
      ..set('x-firebase-appcheck', 'app-ok');
    request.write('{"message":"x"}');
    final HttpClientResponse response = await request.close();
    expect(response.statusCode, 200);
    await response.drain<void>();
  });
}

/// Runs in its own isolate: serves, optionally answers one keep-alive request, and closes the server.
Future<void> _serveAndClose(bool request) async {
  final HttpServer server = await serveGuarded(
    (Request _) => Response.ok('ok'),
    InternetAddress.loopbackIPv4,
    0,
  );
  if (request) {
    final HttpClient client = HttpClient();
    final HttpClientResponse response = await (await client.get(
      '127.0.0.1',
      server.port,
      '/',
    )).close();
    await response.drain<void>();
    client.close();
  }
  await server.close(force: true);
}

/// A post of the JSON [body] with a valid token.
Request streamed(Stream<List<int>> body) => Request(
  'POST',
  Uri.parse('https://relay.test/errors'),
  headers: <String, String>{
    'content-type': 'application/json',
    'x-firebase-appcheck': 'app-ok',
  },
  body: body,
);

/// Counts every look at what it holds.
class _UnreadChunk extends ListBase<int> {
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
