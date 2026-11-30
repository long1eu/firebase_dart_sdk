// The functions with one file replaced, the one that names Google: a verifier that knows its tokens, and
// Google on 127.0.0.1. Everything else is as it is deployed.
@TestOn('vm')
@Timeout(Duration(minutes: 5))
library;

import 'dart:async';
import 'dart:convert';

import 'package:test/test.dart';

import 'harness.dart';

const String fakeGoogle = r'''
import 'dart:async';
import 'dart:io';
import 'package:firebase_admin_sdk/firebase_admin_sdk.dart';
import 'package:http/http.dart' as http;
import 'package:relay_guard/relay_guard.dart';

CallerVerifier callers(FirebaseApp app, String projectNumber) => _Fake();

class _Fake implements CallerVerifier {
  @override
  Future<String> appIdOf(String token) async {
    if (token == 'broken') throw StateError('SECRETMARKER');
    if (token == 'never') await Completer<void>().future;
    if (!token.startsWith('app')) throw const CallerRejected('SECRETMARKER');
    return '1:1:web:$token';
  }
  @override
  Future<String> uidOf(String token) async {
    if (!token.startsWith('user')) throw const CallerRejected('SECRETMARKER');
    return token;
  }
}

http.Client googleClient() => _Local();

class _Local extends http.BaseClient {
  final http.Client inner = http.Client();
  @override
  Future<http.StreamedResponse> send(http.BaseRequest r) async {
    if (!r.url.host.endsWith('.googleapis.com') && !r.url.host.endsWith('.google-analytics.com')) {
      throw StateError('not Google');
    }
    final http.AbortableRequest copy = http.AbortableRequest(r.method,
        r.url.replace(scheme: 'http', host: '127.0.0.1', port: int.parse(Platform.environment['FAKE_PORT']!)),
        abortTrigger: r is http.Abortable ? (r as http.Abortable).abortTrigger : null)
      ..headers.addAll(r.headers)
      ..bodyBytes = await r.finalize().toBytes();
    return inner.send(copy);
  }
}

Future<String> Function({bool forceRefresh}) accessTokens() =>
    ({bool forceRefresh = false}) async => 'SECRETMARKER-token';
''';

void main() {
  for (final Relay relay in relays) {
    group(relay.name, () {
      late String binary;
      late FakeGoogle google;
      late Program program;
      setUpAll(() async {
        binary = await compile(
          relay,
          'forward',
          files: <String, String>{'lib/src/google.dart': fakeGoogle},
        );
      });
      Future<void> start([
        Map<String, String> more = const <String, String>{},
      ]) async {
        program = await Program.start(
          relay,
          binary,
          more: <String, String>{'FAKE_PORT': '${google.port}', ...more},
        );
      }

      setUp(() async {
        google = await FakeGoogle.start();
        await start();
      });
      tearDown(() async {
        await program.stop();
        await google.close();
      });

      String good({
        String? app = 'app',
        String? user = 'user',
        String? body,
        String more = '',
      }) {
        final String b = body ?? relay.body;
        return '${head(relay.path, app: app, user: user, length: b.length, more: more)}$b';
      }

      Future<Seen> send(String h, {String then = '', int wait = 9000}) =>
          ask(program.port, h, then: then, wait: wait);

      test('a good request is forwarded, once; whole or in parts', () async {
        Seen s = await send(good());
        expect((s.status, s.end, s.ms < 900), (204, 'closed', true));
        expect(headersOf(s), <String, String>{
          'connection': 'close',
          'cache-control': 'no-store',
          'pragma': 'no-cache',
          'x-content-type-options': 'nosniff',
          'x-build': 'dev',
          'content-length': '0',
        });
        expect(google.bodies, hasLength(1));
        expect(google.headers.single, isNot(contains('x-firebase-appcheck')));
        final String all = good();
        s = await send(
          all.substring(0, all.length - 5),
          then: all.substring(all.length - 5),
        );
        expect(s.status, 204);
        s = await send(
          '${head(relay.path, app: 'app', user: 'user', length: null)}'
          '${relay.body.length.toRadixString(16)}\r\n${relay.body}\r\n0\r\n\r\n',
        );
        expect(s.status, 204);
        expect(google.bodies, hasLength(3));
        expect(google.bodies.toSet(), hasLength(1));
        if (relay.name == 'errors') {
          final Object? sent = jsonDecode(google.bodies.first);
          expect((sent! as Map<String, Object?>)['context'], <String, Object?>{
            'user': 'user',
          });
        }
      });

      test('no App Check or no user: 401, and nothing is forwarded', () async {
        for (final String h in <String>[
          good(app: null),
          good(app: ''),
          good(app: 'other'),
          good(user: null),
          good(user: 'other'),
          good(more: 'X-Firebase-AppCheck: app\r\n').replaceFirst(
            'X-Firebase-AppCheck: app\r\n',
            'X-Firebase-AppCheck: other\r\n',
          ),
          good(more: 'Authorization: other\r\n', user: null),
        ]) {
          expect((await send(h)).status, 401, reason: h);
        }
        await program.stop();
        await start(<String, String>{
          'REQUIRE_USER': 'false',
          'REQUIRE_APP_CHECK': 'false',
        });
        expect((await send(good(app: null))).status, 401);
        expect((await send(good(user: 'other'))).status, 401);
        // Two tokens are not no token.
        expect(
          (await send(
            good(user: null, more: 'Authorization: a\r\nAuthorization: b\r\n'),
          )).status,
          401,
        );
        expect(google.bodies, isEmpty);
        expect((await send(good(user: null))).status, 204);
        expect(google.bodies, hasLength(1));
      });

      test('what broke off, or is too large, is never forwarded', () async {
        for (final String how in <String>['close', 'rst', 'shutdown']) {
          final String all = good();
          await ask(program.port, all.substring(0, all.length - 1), leave: how);
          await ask(
            program.port,
            '${head(relay.path, app: 'app', user: 'user', length: null)}'
            '${relay.body.length.toRadixString(16)}\r\n${relay.body}\r\n',
            leave: how,
          );
        }
        for (final String h in <String>[
          '${head(relay.path, app: 'app', user: 'user', length: null)}2\r\n{}\r\nZZ\r\n',
          '${head(relay.path, app: 'app', user: 'user', length: null, more: 'Connection: upgrade\r\n')}'
              '${relay.body.length.toRadixString(16)}\r\n${relay.body}\r\n0\r\n\r\n',
        ]) {
          expect((await send(h)).status, isNot(204));
        }
        final String large = relay.body.padRight(relay.cap + 1);
        expect((await send(good(body: large))).status, 413);
        expect(
          (await send(
            '${head(relay.path, app: 'app', user: 'user', length: null)}'
            '${large.length.toRadixString(16)}\r\n$large\r\n0\r\n\r\n',
          )).status,
          413,
        );
        expect(google.bodies, isEmpty);
        final int most = relay.name == 'errors' ? relay.cap : 130000;
        expect((await send(good(body: relay.body.padRight(most)))).status, 204);
        // The server's cap, not a smaller one: here the analytics relay's own limit refuses.
        expect(
          (await send(good(body: relay.body.padRight(relay.cap)))).status,
          relay.name == 'errors' ? 204 : 413,
        );
      });

      test(
        'a caller that stalls: 408 at 10 s, also to a drip; 9 s is in time',
        () async {
          final String h = head(
            relay.path,
            app: 'app',
            user: 'user',
            length: 5000,
          );
          final List<Seen> all = await Future.wait(<Future<Seen>>[
            send(h, wait: 14000),
            send('${h}aa', wait: 14000),
            ask(program.port, h, drip: true, wait: 14000),
            ask(
              program.port,
              good().substring(0, good().length - 1),
              then: '}',
              after: 9000,
              wait: 14000,
            ),
          ]);
          expect(all.take(3).map((Seen s) => s.status), everyElement(408));
          expect(
            all.take(3).map((Seen s) => s.ms),
            everyElement(inInclusiveRange(9800, 12000)),
          );
          expect(all.last.status, 204);
          expect(google.bodies, hasLength(1));
        },
      );

      test(
        'many callers that stall with large bodies: small, and it serves',
        () async {
          final List<Future<Seen>> all = <Future<Seen>>[
            for (int i = 0; i < 120; i++)
              ask(
                program.port,
                '${head(relay.path, app: 'app$i', user: 'user$i', length: relay.cap)}'
                '${'a' * (relay.cap - 1)}',
                wait: 14000,
              ),
          ];
          await pause(1500);
          final Seen s = await send(good());
          expect((s.status, s.ms < 2000), (204, true));
          expect(await program.rss, lessThan(220));
          expect(
            (await Future.wait(all)).map((Seen s) => s.status),
            everyElement(408),
          );
          expect(google.bodies, hasLength(1));
        },
      );

      test('the limits go by the token, whatever address is claimed', () async {
        final List<int?> status = <int?>[
          for (int i = 0; i < 62; i++)
            (await send(good(more: 'X-Forwarded-For: 10.0.0.$i\r\n'))).status,
        ];
        expect(status.where((int? s) => s == 204), hasLength(60));
        expect(status.skip(60), everyElement(429));
        expect((await send(good(app: 'app2', user: 'user2'))).status, 204);
        expect(google.bodies, hasLength(61));
      });

      test('what fails is tried again later, and shows nothing', () async {
        google.status = 403;
        Seen s = await send(good());
        expect(
          (s.status, headersOf(s).containsKey('retry-after')),
          (503, true),
        );
        s = await send(good(app: 'broken'));
        expect((s.status, headersOf(s)['retry-after']), (503, '30'));
        await pause(100);
        expect('${program.output}', contains('answered HTTP 403'));
        expect('${program.output}', contains('(StateError)'));
        expect(google.bodies, hasLength(1));
      });

      test('Google does not answer: 503 after 10 s', () async {
        google.delay = null;
        final Seen s = await send(good(), wait: 14000);
        expect(s.status, 503);
        expect(s.ms, inInclusiveRange(9800, 11500));
        expect(google.bodies, hasLength(1));
      });

      test(
        'a check that never ends: 504, within the service timeout',
        () async {
          final int watchdog = relay.service == 30 ? 26 : 40;
          final Seen s = await send(good(app: 'never'), wait: 45000);
          expect((s.status, headersOf(s)['retry-after']), (504, '60'));
          expect(
            s.ms,
            inInclusiveRange(watchdog * 1000 - 200, watchdog * 1000 + 1000),
          );
          expect(google.bodies, isEmpty);
        },
      );

      test(
        'SIGTERM with a forward in flight: it is finished, once, and 0',
        () async {
          google.delay = const Duration(seconds: 3);
          final Future<Seen> s = send(good());
          await pause(500);
          program.process.kill();
          expect((await s).status, 204);
          expect(
            await program.process.exitCode.timeout(const Duration(seconds: 2)),
            0,
          );
          expect(google.bodies, hasLength(1));
        },
      );

      test('SIGTERM with a forward that hangs: 504 at 7 s, and 0', () async {
        google.delay = null;
        final Future<Seen> s = send(good(), wait: 12000);
        await pause(500);
        program.process.kill();
        expect((await s).status, 504);
        expect(
          await program.process.exitCode.timeout(const Duration(seconds: 3)),
          0,
        );
        expect((await s).ms, inInclusiveRange(7000, 9000));
        expect(google.bodies, hasLength(1));
      });
    });
  }
}
