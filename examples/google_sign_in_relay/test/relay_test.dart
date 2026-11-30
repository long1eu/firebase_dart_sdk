// The contract, over real sockets: a client, the compiled function, and a fake Google over TLS.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'harness.dart';

void main() {
  late FakeGoogle google;
  late Program relay;
  late String binary;

  setUpAll(() async {
    google = await FakeGoogle.start();
    binary = await compile('relay');
  });
  // A program for each test: the limit of all calls is of an instance.
  setUp(() async {
    google
      ..requests.clear()
      ..connections = 0
      ..closed = 0
      ..answer = FakeGoogle.ok;
    relay = await Program.start(binary, google: google);
  });
  tearDown(() async {
    final String out = relay.output.toString();
    await relay.stop();
    expect(relay.ended, isNotNull);
    expect(out, isNot(contains('MARK')));
    expect(out, isNot(contains('PLANTED')));
  });
  tearDownAll(() async {
    await google.stop();
    expect('$allOutput', isNot(contains('PLANTED')));
    scratch.deleteSync(recursive: true);
  });

  Future<void> refused(Seen s, int status, String body) async {
    expect(s.status, status, reason: '$s');
    expect(s.body, body);
    expect(s.ours, isTrue, reason: '$s');
    expect(google.connections, 0);
  }

  group('what reaches Google', () {
    test(
      'an exchange: these fields, this client, the secret, and nothing else',
      () async {
        final Map<String, Object?> body = exchange(
          redirect: 'http://[::1]:8080/a~b/',
        );
        final Seen s = await post(relay.port, body);
        expect(s.status, 200, reason: '$s');
        expect(jsonDecode(s.body), tokens);
        expect(s.ours, isTrue, reason: '$s');
        expect(google.requests, hasLength(1));
        final List<String> parts = google.requests.single.split('\r\n\r\n');
        expect(
          parts.first
              .split('\r\n')
              .map((String l) => l.replaceFirst(RegExp(r':\d+$'), ':PORT'))
              .toSet(),
          <String>{
            'POST /token HTTP/1.1',
            'content-type: application/x-www-form-urlencoded',
            'accept: application/json',
            'connection: close',
            'content-length: ${parts.last.length}',
            'host: 127.0.0.1:PORT',
          },
        );
        expect(Uri.splitQueryString(parts.last), <String, String>{
          'grant_type': 'authorization_code',
          'code': body['code']! as String,
          'code_verifier': verifier,
          'client_id': clientId,
          'client_secret': secret,
          'redirect_uri': 'http://[::1]:8080/a~b/',
        });
        expect(
          parts.first.toLowerCase(),
          contains('content-type: application/x-www-form-urlencoded'),
        );
        expect(parts.first.toLowerCase(), isNot(contains('gzip')));
      },
    );
    test('a refresh', () async {
      final Map<String, Object?> body = refresh();
      final Seen s = await post(relay.port, body);
      expect(jsonDecode(s.body), tokens);
      expect(
        Uri.splitQueryString(google.requests.single.split('\r\n\r\n').last),
        <String, String>{
          'grant_type': 'refresh_token',
          'refresh_token': body['refreshToken']! as String,
          'client_id': clientId,
          'client_secret': secret,
        },
      );
    });
    test('the bytes google_sign_in sends', () async {
      for (final String body in <String>[
        '{"code":"4/0Ab","codeVerifier":"${'v' * 43}","clientId":"$clientId","redirectUrl":"http://127.0.0.1:1/"}',
        '{"refreshToken":"1//x","clientId":"$clientId"}',
      ]) {
        expect((await post(relay.port, body)).status, 200);
      }
    });
    test('nothing of the head is passed on', () async {
      await post(
        relay.port,
        exchange(),
        path: '/?client_id=evil&scope=evil&endpoint=https://evil.example/',
        more: <String>[
          'X-Secret: evil',
          'Authorization: evil',
          'Cookie: evil',
          'X-Forwarded-Host: evil',
        ],
      );
      expect(google.requests.single, isNot(contains('evil')));
      expect(google.requests.single, contains('127.0.0.1:${google.port}'));
    });
    test('form injection stays a value', () async {
      await post(
        relay.port,
        exchange(code: 'x&client_id=evil&grant_type=evil+%26'),
      );
      final Map<String, String> form = Uri.splitQueryString(
        google.requests.single.split('\r\n\r\n').last,
      );
      expect(form['code'], 'x&client_id=evil&grant_type=evil+%26');
      expect(form['client_id'], clientId);
      expect(form['grant_type'], 'authorization_code');
      expect(form, hasLength(6));
    });
    test('a duplicate key: the last wins', () async {
      await post(
        relay.port,
        '{"refreshToken":"first","refreshToken":"last","clientId":"$clientId"}',
      );
      expect(google.requests.single, contains('refresh_token=last'));
    });
    test(
      'application/json, the type in capitals, and the path of the emulator',
      () async {
        expect(
          (await post(relay.port, refresh(), type: 'application/json')).status,
          200,
        );
        expect(
          (await post(relay.port, refresh(), type: 'TEXT/PLAIN')).status,
          200,
        );
        expect(
          (await post(
            relay.port,
            refresh(),
            path: '/googlesigninrelay',
          )).status,
          200,
        );
      },
    );
  });

  group('refused before Google', () {
    final Map<String, Object?> good = exchange(code: 'MARK-x');
    final Map<String, Object> bad = <String, Object>{
      'no JSON': 'x',
      'empty': '',
      'an array': '[]',
      'a string': '"x"',
      'null': 'null',
      'empty object': '{}',
      'a space first': ' ${jsonEncode(good)}',
      'a BOM': <int>[0xef, 0xbb, 0xbf, ...utf8.encode(jsonEncode(good))],
      'invalid UTF-8': <int>[
        ...utf8.encode('{"refreshToken":"'),
        0xff,
        0xfe,
        ...utf8.encode('","clientId":"$clientId"}'),
      ],
      'invalid UTF-8 in a second value of a key': <int>[
        ...utf8.encode('{"refreshToken":"'),
        0xff,
        ...utf8.encode('","refreshToken":"x","clientId":"$clientId"}'),
      ],
      'deep nesting': '[' * 8000,
      'deep objects': '{"a":' * 1600,
      'a key too many': <String, Object?>{...good, 'scope': 'x'},
      'a key too few': (<String, Object?>{...good}..remove('codeVerifier')),
      'both forms': <String, Object?>{...good, 'refreshToken': 'x'},
      'a secret of its own': <String, Object?>{
        ...refresh(),
        'clientSecret': 'x',
      },
      'no client id': <String, Object?>{'refreshToken': 'x'},
      'a number': <String, Object?>{...good, 'code': 1},
      'a null': <String, Object?>{...good, 'code': null},
      'a list': <String, Object?>{
        ...refresh(),
        'refreshToken': <String>['x'],
      },
      'a client id that is no string': <String, Object?>{
        ...refresh(),
        'clientId': 1,
      },
      'empty code': <String, Object?>{...good, 'code': ''},
      'code of 513': <String, Object?>{...good, 'code': 'x' * 513},
      'code with a space': <String, Object?>{...good, 'code': 'a b'},
      'code with a newline at the end': <String, Object?>{
        ...good,
        'code': 'a\n',
      },
      'code outside ASCII': <String, Object?>{...good, 'code': 'é'},
      'code with a lone surrogate':
          '{"code":"\\ud800","codeVerifier":"${'v' * 43}","clientId":"$clientId","redirectUrl":"http://127.0.0.1:1/"}',
      'verifier of 42': <String, Object?>{...good, 'codeVerifier': 'v' * 42},
      'verifier of 129': <String, Object?>{...good, 'codeVerifier': 'v' * 129},
      'verifier with a +': <String, Object?>{
        ...good,
        'codeVerifier': '+${'v' * 43}',
      },
      'verifier with a newline at the end': <String, Object?>{
        ...good,
        'codeVerifier': '${'v' * 43}\n',
      },
      'refresh token of 2049': <String, Object?>{
        ...refresh(),
        'refreshToken': 'x' * 2049,
      },
      'empty refresh token': <String, Object?>{
        ...refresh(),
        'refreshToken': '',
      },
      'refresh token with a newline at the end': <String, Object?>{
        ...refresh(),
        'refreshToken': 'x\n',
      },
      'a foreign redirect': <String, Object?>{
        ...good,
        'redirectUrl': 'https://evil.example/',
      },
      'a dot segment': <String, Object?>{
        ...good,
        'redirectUrl': 'http://127.0.0.1:1/..',
      },
    };
    test('400 invalid_request', () async {
      for (final MapEntry<String, Object> e in bad.entries) {
        final Object v = e.value;
        final Seen s = await post(
          relay.port,
          v is List<int>
              ? v
              : v is String
              ? v
              : jsonEncode(v),
        );
        expect(s.status, 400, reason: '${e.key}: $s');
        expect(s.body, '{"error":"invalid_request"}', reason: e.key);
        expect(s.ours, isTrue, reason: '${e.key}: $s');
        expect(google.connections, 0, reason: e.key);
      }
    });
    test('401 invalid_client for any other client', () async {
      for (final String id in <String>[
        '',
        'x',
        '$clientId ',
        clientId.toUpperCase(),
        '233259864964-go57${'0' * 28}.apps.googleusercontent.com',
      ]) {
        for (final Map<String, Object?> body in <Map<String, Object?>>[
          exchange(),
          refresh(),
        ]) {
          await refused(
            await post(relay.port, <String, Object?>{...body, 'clientId': id}),
            401,
            '{"error":"invalid_client"}',
          );
        }
      }
    });
    test('404 for every other path, also the runtime\'s own', () async {
      for (final String path in <String>[
        '/__/health',
        '/__/quitquitquit',
        '/__/functions.yaml',
        '/nope',
        '/googlesigninrelay/',
        '/a/..%2f',
        '/GoogleSignInRelay',
        '//',
        '//x/',
        '//evil/googlesigninrelay',
      ]) {
        await refused(
          await post(relay.port, exchange(), path: path),
          404,
          '{}',
        );
      }
    });
    test('405 for every other method', () async {
      for (final String method in <String>[
        'GET',
        'PUT',
        'OPTIONS',
        'DELETE',
        'PATCH',
        'post',
        'X',
      ]) {
        final Seen s = await ask(
          relay.port,
          '${head(method: method, length: 2)}{}',
        );
        await refused(s, 405, '{}');
        expect(s.text.toLowerCase(), isNot(contains('access-control')));
      }
      final Seen s = await ask(relay.port, head(method: 'HEAD', length: 0));
      expect(s.status, 405);
      expect(s.body, '');
    });
    test('415 for every other type, none, or two', () async {
      for (final String type in <String>[
        'application/x-www-form-urlencoded',
        'text/html',
        'text/plainx',
        'multipart/form-data',
        '',
        ';',
        ';;=',
        'text',
      ]) {
        await refused(
          await post(relay.port, exchange(), type: type),
          415,
          '{}',
        );
      }
      await refused(
        await ask(relay.port, '${head(type: null, length: 2)}{}'),
        415,
        '{}',
      );
      await refused(
        await post(
          relay.port,
          exchange(),
          more: <String>['Content-Type: text/html'],
        ),
        415,
        '{}',
      );
    });
    test(
      '403 for what only a browser sends, also empty; not counted against the address',
      () async {
        final String from = address();
        for (int i = 0; i < 25; i++) {
          for (final String h in <String>[
            'Origin: https://x',
            'Origin: null',
            'Origin:',
            'Sec-Fetch-Site: none',
            'ORIGIN: x',
            'Sec-Fetch-Site:',
          ]) {
            final Seen s = await post(
              relay.port,
              exchange(),
              from: from,
              more: <String>[h],
            );
            await refused(s, 403, '{}');
            expect(s.text.toLowerCase(), isNot(contains('access-control')));
          }
        }
        expect((await post(relay.port, exchange(), from: from)).status, 200);
      },
    );
    test('413 over 8192 bytes, declared or chunked; 8192 is read', () async {
      await refused(await post(relay.port, 'x' * 8193), 413, '{}');
      await refused(
        await ask(
          relay.port,
          '${head(length: null)}2001\r\n${'x' * 0x2001}\r\n0\r\n\r\n',
        ),
        413,
        '{}',
      );
      await refused(
        await post(relay.port, 'x' * 8192),
        400,
        '{"error":"invalid_request"}',
      );
      await refused(
        await ask(relay.port, head(length: 8193), parts: const []),
        413,
        '{}',
      );
    });
    test('a body that breaks off never reaches Google', () async {
      final String whole = jsonEncode(refresh());
      for (final String h in <String>[
        '${head(length: whole.length + 10)}$whole',
        '${head(length: null)}${whole.length.toRadixString(16)}\r\n$whole\r\n',
      ]) {
        await ask(relay.port, h, halfClose: true, wait: 3500);
        final Socket s = await Socket.connect('127.0.0.1', relay.port);
        s.add(utf8.encode(h));
        await s.flush();
        await pause(50);
        s.destroy();
      }
      await pause(500);
      expect(google.connections, 0);
    });
    test('a chunked body, whole: taken', () async {
      final String whole = jsonEncode(refresh());
      final Seen s = await ask(
        relay.port,
        '${head(length: null)}${whole.length.toRadixString(16)}\r\n$whole\r\n0\r\n\r\n',
      );
      expect(s.status, 200, reason: '$s');
    });
  });

  group('what Google answers', () {
    Future<Seen> answered(int status, Object body, {String more = ''}) async {
      google
        ..requests.clear()
        ..always(status, body, more: more);
      final Map<String, Object?> sent = exchange();
      final Seen s = await post(relay.port, sent);
      expect(s.ours, isTrue, reason: '$s');
      expect(
        google.count(sent['code']! as String),
        1,
        reason: 'once, whatever Google says',
      );
      expect(google.requests, hasLength(1));
      return s;
    }

    test('only the six fields of a 200', () async {
      final Seen s = await answered(200, <String, Object?>{
        ...tokens,
        'refresh_token_expires_in': 5,
        'x': <String, Object?>{'y': 1},
        'error_description': 'x',
      }, more: 'set-cookie: a=b\r\nx-google: y\r\n');
      expect(jsonDecode(s.body), tokens);
      final Seen few = await answered(200, <String, Object?>{
        'access_token': 'a',
        'expires_in': 1.5,
      });
      expect(few.body, '{"access_token":"a","expires_in":1.5}');
    });
    test('a 200 that is no token object: 502', () async {
      for (final String body in <String>[
        '',
        '[]',
        'x',
        'null',
        '{}',
        '{"access_token":"a"}',
        '{"expires_in":1}',
        '{"access_token":"","expires_in":1}',
        '{"access_token":1,"expires_in":1}',
        '{"access_token":"a","expires_in":"1"}',
        '{"access_token":"a","expires_in":null}',
        '{"access_token":"a","expires_in":1e400}',
        '{"access_token":"a","expires_in":-1e400}',
        for (final String f in <String>[
          'refresh_token',
          'id_token',
          'token_type',
          'scope',
        ])
          for (final String v in <String>['1', 'null', '{}', '["MARK"]'])
            '{"access_token":"a","expires_in":1,"$f":$v}',
        '{"access_token":"a","expires_in":1',
        '{"error":"invalid_grant"}',
      ]) {
        final Seen s = await answered(200, body);
        expect((s.status, s.body), (502, '{}'), reason: body);
      }
    });
    test(
      'known errors at 400, 401 and 403; invalid_grant at 400 only',
      () async {
        const List<String> known = <String>[
          'invalid_grant',
          'invalid_client',
          'invalid_request',
          'invalid_scope',
          'unauthorized_client',
          'access_denied',
          'invalid_token',
          'redirect_uri_mismatch',
          'unsupported_grant_type',
          'deleted_client',
          'disabled_client',
        ];
        for (final String error in known) {
          for (final int status in <int>[400, 401, 403]) {
            final Seen s = await answered(status, <String, Object?>{
              'error': error,
              'error_description': 'MARK description',
            }, more: 'www-authenticate: Basic realm="x"\r\n');
            expect(
              (s.status, s.body),
              (
                status,
                error == 'invalid_grant' && status != 400
                    ? '{}'
                    : '{"error":"$error"}',
              ),
            );
          }
        }
      },
    );
    test('unknown errors and no errors at 400, 401 and 403: {}', () async {
      for (final int status in <int>[400, 401, 403]) {
        for (final Object body in <Object>[
          '',
          'x',
          '[]',
          '{"error":1}',
          '{"error":"MARK"}',
          '{"error":["invalid_grant"]}',
          '{"error":"invalid_grant "}',
          '{"error":{"message":"MARK"}}',
          '{"error":null}',
        ]) {
          final Seen s = await answered(status, body);
          expect((s.status, s.body), (status, '{}'), reason: '$status $body');
        }
      }
    });
    test('every other status: 502, never invalid_grant', () async {
      for (final int status in <int>[
        201,
        202,
        204,
        206,
        301,
        302,
        303,
        304,
        307,
        308,
        404,
        405,
        407,
        413,
        429,
        500,
        502,
        503,
        504,
      ]) {
        final Seen s = await answered(
          status,
          <int>[204, 304].contains(status) ? '' : '{"error":"invalid_grant"}',
          more:
              'location: https://127.0.0.1:${google.port}/other\r\nproxy-authenticate: Basic realm="x"\r\n',
        );
        expect((s.status, s.body), (502, '{}'), reason: '$status');
      }
    });
    test(
      'a 200 with a redirect of its own or a 401 challenge is one request',
      () async {
        google.always(
          307,
          '',
          more: 'location: https://127.0.0.1:${google.port}/token\r\n',
        );
        await post(relay.port, exchange());
        expect((google.requests.length, google.connections), (1, 1));
      },
    );
    test('over 64 KiB: 502; up to it: taken', () async {
      String padded(int n) =>
          '{"access_token":"a","expires_in":1,"x":"${'y' * (n - 42)}"}';
      expect((await answered(200, padded(65536))).status, 200);
      expect((await answered(200, padded(65537))).status, 502);
      expect(
        (await answered(
          400,
          '{"error":"invalid_grant","x":"${'y' * 70000}"}',
        )).status,
        502,
      );
    });
    test(
      'gzip, though not asked for: 502, however much it would unpack to',
      () async {
        for (final int n in <int>[10, 200000]) {
          final List<int> packed = gzip.encode(
            utf8.encode('{"access_token":"a","expires_in":1,"x":"${'y' * n}"}'),
          );
          google.answer = (Socket s) {
            s
              ..write(
                'HTTP/1.1 200 X\r\ncontent-encoding: gzip\r\ncontent-length: ${packed.length}\r\n\r\n',
              )
              ..add(packed);
            unawaited(s.close());
          };
          expect((await post(relay.port, exchange())).status, 502);
        }
      },
    );
    test('an endless answer is cut at the cap', () async {
      int sent = 0;
      google.answer = (Socket s) async {
        s.write('HTTP/1.1 200 X\r\ntransfer-encoding: chunked\r\n\r\n');
        while (google.closed == 0) {
          s.write('4000\r\n${'y' * 0x4000}\r\n');
          sent++;
          await s.flush();
          await pause(1);
        }
      };
      final Seen s = await post(relay.port, exchange());
      expect((s.status, s.ms < 3000), (502, true), reason: '$s');
      expect(await eventually(() => google.closed == 1), isTrue);
      expect(sent * 0x4000, lessThan(32 << 20));
    });
    test(
      'bad framing, or a close before the answer is whole: 502 or 504, once',
      () async {
        for (final String raw in <String>[
          '',
          'x',
          'HTTP/1.1 200 X\r\ncontent-length: 100\r\n\r\n{"access',
          'HTTP/1.1 MARK\r\n\r\n',
          'HTTP/1.1 200 X\r\ntransfer-encoding: chunked\r\n\r\nMARK\r\n',
        ]) {
          google
            ..requests.clear()
            ..answer = (Socket s) {
              s.write(raw);
              unawaited(s.close());
            };
          final Seen s = await post(relay.port, exchange());
          expect(s.status, anyOf(502, 504), reason: raw);
          expect((s.body, s.ours), ('{}', true));
          await pause(200);
          expect(google.requests, hasLength(1), reason: raw);
        }
      },
    );
    test('an answer that has the secret is not passed on', () async {
      for (final Map<String, Object?> body in <Map<String, Object?>>[
        <String, Object?>{...tokens, 'access_token': secret},
        <String, Object?>{...tokens, 'scope': 'a $secret b'},
      ]) {
        final Seen s = await answered(200, body);
        expect((s.status, s.body), (502, '{}'));
      }
      expect(
        (await answered(400, <String, Object?>{'error': secret})).body,
        '{}',
      );
    });
    test('unreachable: 504', () async {
      final Program alone = await Program.start(
        binary,
        env: <String, String>{'FAKE_PORT': '1'},
      );
      addTearDown(alone.stop);
      final Seen s = await post(alone.port, exchange());
      expect((s.status, s.body, s.ours), (504, '{}', true));
    });
    test('a certificate that is not trusted: 504 and no code sent', () async {
      final FakeGoogle other = await FakeGoogle.start();
      addTearDown(other.stop);
      // Trusts a certificate, but of nobody here.
      final String dir = '${scratch.path}/other';
      Directory(dir).createSync();
      final ProcessResult r = await Process.run('openssl', <String>[
        'req',
        '-x509',
        '-newkey',
        'rsa:2048',
        '-nodes',
        '-days',
        '2',
        '-config',
        '${scratch.path}/openssl.cnf',
        '-keyout',
        '$dir/key.pem',
        '-out',
        '$dir/cert.pem',
      ]);
      expect(r.exitCode, 0);
      final Program alone = await Program.start(
        binary,
        google: other,
        env: <String, String>{'FAKE_CERT': '$dir/cert.pem'},
      );
      addTearDown(alone.stop);
      expect((await post(alone.port, exchange())).status, 504);
      expect(other.requests, isEmpty);
    });
  });

  group('a Google that stalls: 504 within 8.5 s', () {
    Future<void> stalls(Program program, {int? posts}) async {
      final Seen s = await post(program.port, exchange());
      expect((s.status, s.body, s.ours), (504, '{}', true), reason: '$s');
      expect(s.ms, inInclusiveRange(7500, 8800));
      if (posts != null) {
        expect(google.requests, hasLength(posts));
        expect(
          await eventually(() => google.closed >= 1),
          isTrue,
          reason: 'Google sees the close',
        );
        await pause(500);
        expect(google.requests, hasLength(posts));
      }
    }

    test('before the headers', () async {
      google.answer = (_) {};
      await stalls(relay, posts: 1);
    });
    test('in the body', () async {
      google.answer = (Socket s) =>
          s.write('HTTP/1.1 200 X\r\ncontent-length: 100\r\n\r\n{');
      await stalls(relay, posts: 1);
    });
    test('drip-fed', () async {
      google.answer = (Socket s) async {
        s.write('HTTP/1.1 200 X\r\ncontent-length: 1000\r\n\r\n');
        while (google.closed == 0) {
          s.write(' ');
          await pause(200);
        }
      };
      await stalls(relay, posts: 1);
    });
    test('drip-fed headers', () async {
      google.answer = (Socket s) async {
        s.write('HTTP/1.1 200 X\r\nx: ');
        while (google.closed == 0) {
          s.write('y');
          await pause(200);
        }
      };
      await stalls(relay, posts: 1);
    });
    test('never accepts', () async {
      final ServerSocket server = await ServerSocket.bind('127.0.0.1', 0);
      addTearDown(server.close);
      final Program p = await Program.start(
        binary,
        env: <String, String>{'FAKE_PORT': '${server.port}'},
      );
      addTearDown(p.stop);
      await stalls(p);
    });
    test('a resolver that never answers', () async {
      final Program p = await Program.start(
        binary,
        google: google,
        env: <String, String>{'FAKE_DNS': '1'},
      );
      addTearDown(p.stop);
      await stalls(p);
      expect(google.connections, 0);
    });
    test(
      'in the TLS handshake: at most 20 unfinished, and the count comes back down',
      () async {
        final ServerSocket server = await ServerSocket.bind('127.0.0.1', 0);
        addTearDown(server.close);
        final List<Socket> held = <Socket>[];
        int seen = 0;
        int bytes = 0;
        server.listen((Socket s) {
          seen++;
          held.add(s);
          s.done.ignore();
          s.listen((List<int> d) => bytes += d.length, onError: (_) {});
        });
        final Program p = await Program.start(
          binary,
          env: <String, String>{'FAKE_PORT': '${server.port}'},
        );
        addTearDown(p.stop);
        final List<Future<Seen>> first = <Future<Seen>>[
          for (int i = 0; i < 20; i++) post(p.port, exchange()),
        ];
        expect(await eventually(() => seen == 20), isTrue);
        final Seen extra = await post(p.port, exchange());
        expect(
          (extra.status, extra.ms < 1000, seen),
          (504, true, 20),
          reason: '$extra',
        );
        for (final Seen s in await Future.wait(first)) {
          expect((s.status, s.body), (504, '{}'), reason: '$s');
          expect(s.ms, lessThan(9500));
        }
        expect(
          (await post(p.port, exchange())).ms,
          lessThan(1000),
          reason: 'the handshakes still count',
        );
        expect(bytes, greaterThan(0));
        for (final Socket s in held) {
          s.destroy();
        }
        await pause(500);
        final int before = seen;
        unawaited(post(p.port, exchange()));
        expect(
          await eventually(() => seen == before + 1),
          isTrue,
          reason: 'the count is back',
        );
      },
    );
    test('a code is not sent after its 504: the handshake ends late', () async {
      // A proxy on TCP that holds the handshake back until after the answer.
      final ServerSocket server = await ServerSocket.bind('127.0.0.1', 0);
      addTearDown(server.close);
      final Completer<void> go = Completer<void>();
      server.listen((Socket client) {
        client.done.ignore();
        final StreamController<List<int>> up = StreamController<List<int>>();
        client.listen(up.add, onDone: up.close, onError: (_) => up.close());
        unawaited(
          go.future.then((_) async {
            final Socket s = await Socket.connect('127.0.0.1', google.port);
            s.done.ignore();
            s.listen(
              (List<int> d) {
                try {
                  client.add(d);
                } on Object {
                  // Gone.
                }
              },
              onDone: client.destroy,
              onError: (_) {},
            );
            up.stream.listen(s.add, onDone: s.destroy);
          }),
        );
      });
      final Program p = await Program.start(
        binary,
        google: google,
        env: <String, String>{'FAKE_PORT': '${server.port}'},
      );
      addTearDown(p.stop);
      final Seen s = await post(p.port, exchange());
      expect(s.status, 504, reason: '$s');
      go.complete();
      await pause(1500);
      expect(google.requests, isEmpty);
    });
  });

  group('limits', () {
    test(
      '60 a minute for an address, the last of X-Forwarded-For; others are served',
      () async {
        int ok = 0;
        int limited = 0;
        for (int i = 0; i < 130; i++) {
          final Seen s = await post(
            relay.port,
            '{}',
            from: '203.0.113.$i, 198.51.100.7',
          );
          s.status == 400 ? ok++ : limited++;
          expect(s.status, anyOf(400, 429));
          expect(s.ours, isTrue);
        }
        expect(limited, greaterThanOrEqualTo(10)); // 130 - 2 windows of 60
        expect(ok, greaterThanOrEqualTo(60));
        expect((await post(relay.port, refresh())).status, 200);
        expect(
          (await post(
            relay.port,
            '{}',
            from: '1.1.1.1',
            more: <String>['X-Forwarded-For: 198.51.100.7'],
          )).status,
          429,
          reason: 'two header lines: the last entry of the last',
        );
      },
    );
    test('who knows the check key is told its caller, nobody else', () async {
      Future<Seen> check(List<String> more) =>
          post(relay.port, '{}', from: '9.9.9.9, 198.51.100.8', more: more);
      final Seen told = await check(<String>['X-Relay-Check: $checkKey']);
      expect((told.status, told.ours), (200, true), reason: '$told');
      expect(jsonDecode(told.body), <String, Object>{
        'entries': 2,
        'used': '198.51.100.8',
      });
      for (final List<String> more in <List<String>>[
        <String>[],
        <String>['X-Relay-Check: '],
        <String>['X-Relay-Check: ${checkKey}x'],
        <String>['X-Relay-Check: $checkKey', 'X-Relay-Check: $checkKey'],
      ]) {
        final Seen s = await check(more);
        expect((s.status, s.body), (400, '{"error":"invalid_request"}'));
      }
      expect(google.requests, isEmpty);
    });
    test('600 calls to Google a minute; refusals cost none', () async {
      for (int i = 0; i < 100; i++) {
        await post(relay.port, '{}');
      }
      int limited = 0;
      for (int i = 0; i < 1210; i += 10) {
        for (final Seen s in await Future.wait(<Future<Seen>>[
          for (int k = 0; k < 10; k++) post(relay.port, refresh()),
        ])) {
          expect(s.status, anyOf(200, 429));
          limited += s.status == 429 ? 1 : 0;
        }
      }
      expect(limited, greaterThan(0));
      expect(google.requests.length, anyOf(inInclusiveRange(600, 1200)));
      expect(google.requests.length + limited, 1210);
    }, timeout: const Timeout(Duration(minutes: 3)));
  });

  group('a code is sent once', () {
    test('the client leaves while Google works', () async {
      google.answer = (Socket s) async {
        await pause(500);
        FakeGoogle.ok(s);
      };
      final Map<String, Object?> body = exchange();
      await ask(
        relay.port,
        '${head(length: jsonEncode(body).length)}${jsonEncode(body)}',
        wait: 200,
      );
      await pause(1000);
      expect(google.count(body['code']! as String), 1);
    });
    test('pipelined copies on one connection: the first only', () async {
      final String one = jsonEncode(exchange());
      final String r = '${head(length: one.length)}$one';
      final Seen s = await ask(relay.port, '$r$r$r');
      await pause(300);
      expect('HTTP/1.1 '.allMatches(s.text), hasLength(1));
      expect(google.requests, hasLength(1));
    });
    test(
      'a connection that breaks under the POST is not tried again',
      () async {
        google.answer = (Socket s) => s.destroy();
        expect((await post(relay.port, exchange())).status, 504);
        await pause(500);
        expect((google.requests.length, google.connections), (1, 1));
      },
    );
  });
}
