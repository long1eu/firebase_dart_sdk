// The launch of a flow on the loopback server: the presenter is shown a launch address that is good
// once, the URL of the flow goes to the browser in the answer to it, and only a connection of this
// program's own account takes part. The account of a connection is a seam (LoopbackSettings), and
// one test asks the real system.

@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:secure_flow/secure_flow.dart';
import 'package:secure_flow/src/loopback_server.dart';
import 'package:secure_flow/src/loopback_settings.dart';
import 'package:secure_flow/src/peer_owner.dart';
import 'package:test/test.dart';

import 'browser.dart';

const String _state = 'the-client-state';

/// How often the result of [_oauth] was built: the work done with an answer.
int _parsed = 0;

/// An OAuth flow whose authorization URL is at a provider and carries the state.
SecureFlow<OAuthRedirect> _oauth() =>
    OAuthFlow.authorization(
      providerId: 'oidc.fake',
      authorizationUrl: (String redirectUri) => Uri.https(
        'idp.example',
        '/authorize',
        <String, String>{'redirect_uri': redirectUri, 'state': _state},
      ),
      state: _state,
    ).map((OAuthResult result) {
      _parsed++;
      return result as OAuthRedirect;
    });

/// The redirect a provider would send the browser to after [authorize].
Uri _redirect(Uri authorize, {String state = _state}) =>
    Uri.parse(authorize.queryParameters['redirect_uri']!).replace(
      path: '/',
      queryParameters: <String, String>{'code': 'c', 'state': state},
    );

/// A lookup that answers the calls in the order of [owners], and the last of them from then on.
PeerOwnerLookup _owners(List<PeerOwner> owners) {
  int call = 0;
  return (String _, int _, int _) async =>
      owners[call < owners.length ? call++ : owners.length - 1];
}

final PeerOwnerLookup _own = _owners(<PeerOwner>[PeerOwner.own]);
final PeerOwnerLookup _unknown = _owners(<PeerOwner>[PeerOwner.unknown]);

/// Runs [flow]; [browser] gets what the presenter is shown. Returns once [browser] is done too,
/// also when the run fails first.
Future<T> _run<T>(
  SecureFlow<T> flow,
  Future<void> Function(Uri shown) browser, {
  required PeerOwnerLookup peerOwner,
  Duration launchGrace = const Duration(seconds: 30),
  bool requirePeerCheck = false,
  Duration timeout = const Duration(seconds: 10),
}) async {
  Future<void>? browsing;
  try {
    return await LoopbackSettings(
      peerOwner: peerOwner,
      launchGrace: launchGrace,
      requirePeerCheck: requirePeerCheck,
    ).run(
      () => flow.run(
        presenter: CallbackPresenter((Uri shown) {
          browsing = browser(shown);
        }),
        timeout: timeout,
      ),
    );
  } finally {
    await browsing;
  }
}

Future<Object> _errorOf(Future<Object?> future) => future.then<Object>(
  (Object? value) => fail('expected an error, got $value'),
  onError: (Object e) => e,
);

/// A request after the run ended: the not-found page, or no server at all.
Future<int?> _statusAfter(Uri url) async {
  try {
    return (await send('GET', url)).status;
  } on SocketException {
    return null;
  } on HttpException {
    return null;
  }
}

String? _refusal(Answer answer) =>
    answer.headers.value('x-secure-flow-refusal');

void main() {
  setUp(() => _parsed = 0);

  group('the launch address', () {
    test(
      'is all the presenter is shown; its one GET redirects to the URL of the flow, and '
      'the answer is taken',
      () async {
        late Uri shown;
        late Answer launched;
        final Stopwatch watch = Stopwatch()..start();
        final OAuthRedirect redirect = await _run(_oauth(), (Uri url) async {
          shown = url;
          launched = await send('GET', url);
          final Uri authorize = Uri.parse(
            launched.headers.value(HttpHeaders.locationHeader)!,
          );
          expect(authorize.host, 'idp.example');
          expect(authorize.queryParameters['state'], _state);
          expect((await send('GET', _redirect(authorize))).status, 200);
        }, peerOwner: _own);
        // Not held: every connection is this program's own.
        expect(watch.elapsed, lessThan(const Duration(seconds: 8)));
        expect(redirect.parameters, <String, String>{'code': 'c'});
        expect(_parsed, 1);
        // 127.0.0.1, the port, and 128 random bits: no query, nothing of the flow.
        expect(shown.scheme, 'http');
        expect(shown.host, '127.0.0.1');
        expect(shown.path, matches(RegExp(r'^/[A-Za-z0-9_-]{22}$')));
        expect(shown.hasQuery, isFalse);
        expect(shown.hasFragment, isFalse);
        expect('$shown', isNot(contains(_state)));
        expect(launched.status, HttpStatus.found);
        expect(launched.body, isEmpty);
        expect(
          launched.headers.value(HttpHeaders.cacheControlHeader),
          'no-store',
        );
        expect(launched.headers.value('referrer-policy'), 'no-referrer');
      },
    );

    test('is new for each run', () async {
      final Set<String> paths = <String>{};
      for (int i = 0; i < 3; i++) {
        await _run(_oauth(), (Uri url) async {
          paths.add(url.path);
          await send('GET', _redirect(await launch(url)));
        }, peerOwner: _own);
      }
      expect(paths, hasLength(3));
    });

    test(
      'an answer that comes before it was fetched is refused, and the run goes on',
      () async {
        late Answer early;
        final OAuthRedirect redirect = await _run(_oauth(), (Uri url) async {
          early = await send(
            'GET',
            url.replace(
              path: '/',
              queryParameters: <String, String>{
                'code': 'early',
                'state': _state,
              },
            ),
          );
          expect(_parsed, 0);
          await send('GET', _redirect(await launch(url)));
        }, peerOwner: _own);
        expect(early.status, HttpStatus.badRequest);
        expect(_refusal(early), 'launch');
        expect(redirect.parameters, <String, String>{'code': 'c'});
      },
    );

    test(
      'fetched twice: the run ends, and no answer is taken afterwards',
      () async {
        late Uri shown;
        late Answer second;
        int? late;
        final Object error = await _errorOf(
          _run(_oauth(), (Uri url) async {
            shown = url;
            final Uri authorize = await launch(url);
            second = await send('GET', url);
            late = await _statusAfter(_redirect(authorize));
          }, peerOwner: _own),
        );
        expect(error, isA<SecureFlowRefused>());
        expect('$error', contains('a second one came'));
        expect('$error', isNot(contains(shown.path.substring(1))));
        expect('$error', isNot(contains(_state)));
        expect(second.status, HttpStatus.notFound);
        expect(_refusal(second), 'launch-used');
        expect(second.headers.value(HttpHeaders.locationHeader), isNull);
        expect(late, anyOf(isNull, HttpStatus.notFound));
        expect(_parsed, 0);
      },
    );

    test('a request that is not a GET uses it up and ends the run', () async {
      late Answer head;
      final Object error = await _errorOf(
        _run(_oauth(), (Uri url) async {
          head = await send('POST', url);
        }, peerOwner: _own),
      );
      expect(error, isA<SecureFlowRefused>());
      expect(head.headers.value(HttpHeaders.locationHeader), isNull);
    });

    test(
      'another address ends the run; a browser\'s own requests do not',
      () async {
        final List<int> unprompted = <int>[];
        late Answer other;
        int? late;
        final Object error = await _errorOf(
          _run(_oauth(), (Uri url) async {
            for (final String path in <String>[
              '/favicon.ico',
              '/apple-touch-icon.png',
              '/apple-touch-icon-precomposed.png',
              '/.well-known/appspecific/com.chrome.devtools.json',
            ]) {
              unprompted.add(
                (await send('GET', url.replace(path: path))).status,
              );
            }
            final Uri authorize = await launch(url);
            other = await send('GET', url.replace(path: '/admin'));
            late = await _statusAfter(_redirect(authorize));
          }, peerOwner: _own),
        );
        expect(unprompted, <int>[404, 404, 404, 404]);
        expect(error, isA<SecureFlowRefused>());
        expect('$error', contains('not part of the flow'));
        expect(other.status, HttpStatus.notFound);
        expect(_refusal(other), 'address');
        expect(late, anyOf(isNull, HttpStatus.notFound));
        expect(_parsed, 0);
      },
    );

    test('another address ends the run before the launch too', () async {
      final Object error = await _errorOf(
        _run(_oauth(), (Uri url) async {
          await send('GET', url.replace(path: '/${'x' * 22}'));
          expect(await _statusAfter(url), anyOf(isNull, HttpStatus.notFound));
        }, peerOwner: _own),
      );
      expect(error, isA<SecureFlowRefused>());
    });
  });

  group('the account of a connection', () {
    test(
      'another account at the launch address: refused, and the run ends',
      () async {
        late Answer launched;
        final Object error = await _errorOf(
          _run(_oauth(), (Uri url) async {
            launched = await send('GET', url);
          }, peerOwner: _owners(<PeerOwner>[PeerOwner.foreign])),
        );
        expect(error, isA<SecureFlowRefused>());
        expect('$error', contains('does not belong to the account'));
        expect(launched.status, HttpStatus.badRequest);
        expect(_refusal(launched), 'account');
        // It never learns the URL of the flow.
        expect(launched.headers.value(HttpHeaders.locationHeader), isNull);
        expect(launched.body, isNot(contains(_state)));
      },
    );

    test(
      'another account with the answer: refused, the run ends, nothing is parsed',
      () async {
        late Answer answer;
        final Object error = await _errorOf(
          _run(
            _oauth(),
            (Uri url) async {
              answer = await send('GET', _redirect(await launch(url)));
            },
            peerOwner: _owners(<PeerOwner>[PeerOwner.own, PeerOwner.foreign]),
          ),
        );
        expect(error, isA<SecureFlowRefused>());
        expect(answer.status, HttpStatus.badRequest);
        expect(_refusal(answer), 'account');
        expect(_parsed, 0);
      },
    );

    test(
      'another account at the page of a flow: refused, and the run ends',
      () async {
        late Answer page;
        final Object error = await _errorOf(
          _run(
            RecaptchaFlow(siteKey: '6LcTestSiteKey-for_the_loopback_page_0001'),
            (Uri url) async {
              page = await send('GET', await launch(url));
            },
            peerOwner: _owners(<PeerOwner>[PeerOwner.own, PeerOwner.foreign]),
          ),
        );
        expect(error, isA<SecureFlowRefused>());
        expect(_refusal(page), 'account');
        expect(page.body, isNot(contains('6LcTestSiteKey')));
      },
    );

    test(
      'a wrong state from another account is refused as any wrong state; the run goes '
      'on',
      () async {
        late Answer wrong;
        int lookups = 0;
        final OAuthRedirect redirect = await _run(
          _oauth(),
          (Uri url) async {
            final Uri authorize = await launch(url);
            wrong = await send('GET', _redirect(authorize, state: 'guess'));
            await send('GET', _redirect(authorize));
          },
          peerOwner: (String _, int _, int _) async {
            lookups++;
            return PeerOwner.own;
          },
        );
        expect(_refusal(wrong), 'state');
        // The launch and the answer: a request without the state costs no lookup.
        expect(lookups, 2);
        expect(redirect.parameters['code'], 'c');
      },
    );
  });

  group('when the account cannot be told', () {
    test(
      'the answer is held, unparsed, until the grace has passed since the launch',
      () async {
        const Duration grace = Duration(milliseconds: 900);
        final Stopwatch sinceLaunch = Stopwatch();
        int parsedMidway = -1;
        final OAuthRedirect redirect = await _run(
          _oauth(),
          (Uri url) async {
            final Uri authorize = await launch(url);
            sinceLaunch.start();
            final Future<Answer> answer = send('GET', _redirect(authorize));
            await Future<void>.delayed(const Duration(milliseconds: 400));
            parsedMidway = _parsed;
            expect((await answer).status, 200);
          },
          peerOwner: _unknown,
          launchGrace: grace,
        );
        expect(parsedMidway, 0);
        expect(_parsed, 1);
        expect(
          sinceLaunch.elapsed,
          greaterThanOrEqualTo(grace - const Duration(milliseconds: 100)),
        );
        expect(redirect.parameters['code'], 'c');
      },
    );

    test('a lookup that throws counts as unknown: held too', () async {
      const Duration grace = Duration(milliseconds: 600);
      final Stopwatch watch = Stopwatch()..start();
      await _run(
        _oauth(),
        (Uri url) async {
          await send('GET', _redirect(await launch(url)));
        },
        peerOwner: (String _, int _, int _) => throw StateError('no lsof'),
        launchGrace: grace,
      );
      expect(
        watch.elapsed,
        greaterThanOrEqualTo(grace - const Duration(milliseconds: 100)),
      );
    });

    test('an answer that comes after the grace is not held', () async {
      final Stopwatch watch = Stopwatch();
      await _run(
        _oauth(),
        (Uri url) async {
          final Uri authorize = await launch(url);
          await Future<void>.delayed(const Duration(milliseconds: 500));
          watch.start();
          await send('GET', _redirect(authorize));
        },
        peerOwner: _unknown,
        launchGrace: const Duration(milliseconds: 300),
      );
      expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
    });

    test(
      'whoever fetches the launch address first and answers: the person\'s fetch ends '
      'the run, and the held answer is dropped',
      () async {
        late Answer attackersAnswer;
        late Answer persons;
        final Object error = await _errorOf(
          _run(_oauth(), (Uri url) async {
            // The attacker read the launch address from the opener's arguments.
            final Uri authorize = await launch(url);
            final Future<Answer> held = send('GET', _redirect(authorize));
            await Future<void>.delayed(const Duration(milliseconds: 300));
            expect(_parsed, 0);
            // The person's browser is up.
            persons = await send('GET', url);
            attackersAnswer = await held;
          }, peerOwner: _unknown),
        );
        expect(error, isA<SecureFlowRefused>());
        expect(_refusal(persons), 'launch-used');
        expect(persons.headers.value(HttpHeaders.locationHeader), isNull);
        expect(attackersAnswer.status, HttpStatus.badRequest);
        expect(attackersAnswer.body, contains('Sign-in failed'));
        expect(_parsed, 0);
      },
    );

    test(
      'whoever fetches it first and never answers: the person\'s fetch ends the run',
      () async {
        late Answer persons;
        final Object error = await _errorOf(
          _run(_oauth(), (Uri url) async {
            await launch(url);
            persons = await send('GET', url);
          }, peerOwner: _unknown),
        );
        expect(error, isA<SecureFlowRefused>());
        expect(_refusal(persons), 'launch-used');
        expect(_parsed, 0);
      },
    );

    test(
      'a run that requires the check does not start: nothing is shown',
      () async {
        for (final PeerOwner owner in <PeerOwner>[
          PeerOwner.unknown,
          PeerOwner.foreign,
        ]) {
          bool shown = false;
          final Object error = await _errorOf(
            _run(
              _oauth(),
              (Uri url) async => shown = true,
              peerOwner: _owners(<PeerOwner>[owner]),
              requirePeerCheck: true,
            ),
          );
          expect(
            error,
            isA<SecureFlowRefused>().having(
              (SecureFlowRefused e) => e.message,
              'message',
              peerCheckUnavailableMessage,
            ),
            reason: '$owner',
          );
          expect(shown, isFalse, reason: '$owner');
        }
      },
    );

    test('a run that requires the check runs where the check works', () async {
      final OAuthRedirect redirect = await _run(
        _oauth(),
        (Uri url) async {
          await send('GET', _redirect(await launch(url)));
        },
        peerOwner: _own,
        requirePeerCheck: true,
      );
      expect(redirect.parameters['code'], 'c');
    });

    test(
      'a run that requires the check ends on a connection it cannot check',
      () async {
        late Answer launched;
        final Object error = await _errorOf(
          _run(
            _oauth(),
            (Uri url) async {
              launched = await send('GET', url);
            },
            // The run's own connection is recognised; the browser's cannot be told.
            peerOwner: _owners(<PeerOwner>[PeerOwner.own, PeerOwner.unknown]),
            requirePeerCheck: true,
          ),
        );
        expect(error, isA<SecureFlowRefused>());
        expect('$error', contains('could not tell which account'));
        expect(launched.headers.value(HttpHeaders.locationHeader), isNull);
      },
    );
  });

  group('the lookup of the system', () {
    test(
      'recognises this program\'s own connections in a real run',
      () async {
        final List<PeerOwner> seen = <PeerOwner>[];
        final Stopwatch watch = Stopwatch()..start();
        await _run(
          _oauth(),
          (Uri url) async {
            await send('GET', _redirect(await launch(url)));
          },
          peerOwner: (String peer, int peerPort, int localPort) async {
            final PeerOwner owner = await systemPeerOwner(
              peer,
              peerPort,
              localPort,
            );
            seen.add(owner);
            return owner;
          },
          requirePeerCheck: true,
        );
        // The run's own check, the launch and the answer.
        expect(seen, <PeerOwner>[PeerOwner.own, PeerOwner.own, PeerOwner.own]);
        expect(watch.elapsed, lessThan(const Duration(seconds: 8)));
      },
      testOn: 'linux || mac-os || windows',
    );

    PeerOwnerLookup on(String operatingSystem) =>
        (String peer, int peerPort, int localPort) => systemPeerOwner(
          peer,
          peerPort,
          localPort,
          operatingSystem: operatingSystem,
        );

    test(
      'Android, iOS and Windows: no lookup, no hold, and a run that requires the check runs',
      () async {
        for (final String system in <String>['android', 'ios', 'windows']) {
          expect(await on(system)('127.0.0.1', 1, 2), PeerOwner.own);
          final Stopwatch watch = Stopwatch()..start();
          final OAuthRedirect redirect = await _run(
            _oauth(),
            (Uri url) async {
              await send('GET', _redirect(await launch(url)));
            },
            peerOwner: on(system),
            launchGrace: const Duration(seconds: 30),
            requirePeerCheck: true,
          );
          expect(redirect.parameters['code'], 'c', reason: system);
          expect(
            watch.elapsed,
            lessThan(const Duration(seconds: 5)),
            reason: system,
          );
        }
      },
    );

    test(
      'a system it does not know: the answer is held, and a run that requires the check '
      'does not start',
      () async {
        for (final String system in <String>['fuchsia', 'something-new']) {
          expect(await on(system)('127.0.0.1', 1, 2), PeerOwner.unknown);
          const Duration grace = Duration(milliseconds: 900);
          final Stopwatch sinceLaunch = Stopwatch();
          await _run(
            _oauth(),
            (Uri url) async {
              final Uri authorize = await launch(url);
              sinceLaunch.start();
              await send('GET', _redirect(authorize));
            },
            peerOwner: on(system),
            launchGrace: grace,
          );
          expect(
            sinceLaunch.elapsed,
            greaterThanOrEqualTo(grace - const Duration(milliseconds: 100)),
            reason: system,
          );
          bool shown = false;
          final Object error = await _errorOf(
            _run(
              _oauth(),
              (Uri url) async => shown = true,
              peerOwner: on(system),
              requirePeerCheck: true,
            ),
          );
          expect(
            error,
            isA<SecureFlowRefused>().having(
              (SecureFlowRefused e) => e.message,
              'message',
              peerCheckUnavailableMessage,
            ),
            reason: system,
          );
          expect(shown, isFalse, reason: system);
        }
      },
    );

    test(
      'recognises its own connection over ::1 and over 127.0.0.1',
      () async {
        for (final InternetAddress address in <InternetAddress>[
          InternetAddress.loopbackIPv4,
          InternetAddress.loopbackIPv6,
        ]) {
          final ServerSocket listener;
          try {
            listener = await ServerSocket.bind(address, 0);
          } on SocketException {
            // A machine without IPv6.
            expect(address, InternetAddress.loopbackIPv6);
            continue;
          }
          final Future<Socket> accepting = listener.first;
          final Socket client = await Socket.connect(address, listener.port);
          final Socket accepted = await accepting;
          expect(
            await systemPeerOwner(
              accepted.remoteAddress.address,
              accepted.remotePort,
              listener.port,
            ),
            PeerOwner.own,
            reason: '$address',
          );
          client.destroy();
          accepted.destroy();
          await listener.close();
        }
      },
      testOn: 'linux || mac-os',
    );

    test('does not know a connection that does not exist', () async {
      final ServerSocket free = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final int port = free.port;
      await free.close();
      expect(await systemPeerOwner('127.0.0.1', port, port), PeerOwner.unknown);
    }, testOn: 'linux || mac-os');

    final InternetAddress v4 = InternetAddress('127.0.0.1');
    final InternetAddress v6 = InternetAddress('::1');

    group('/proc/net/tcp', () {
      // Port 8080 is 1F90, 54321 is D431.
      const String header =
          '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  '
          'timeout inode\n';
      String row(String local, String remote, int uid) =>
          '   1: $local $remote 01 00000000:00000000 00:00000000 00000000  $uid        0 '
          '4242 1 0000000000000000 20 4 30 10 -1\n';
      final String serverEnd = row('0100007F:1F90', '0100007F:D431', 0);
      PeerOwner owner(String table, {InternetAddress? peer, int uid = 1000}) =>
          procNetOwner(
            table,
            peer: peer ?? v4,
            peerPort: 54321,
            localPort: 8080,
            uid: uid,
          );

      test('the row of the client\'s end with this user id: own', () {
        expect(
          owner(
            header +
                row('0100007F:0050', '0100007F:D431', 1001) +
                serverEnd +
                row('0100007F:D431', '0100007F:1F90', 1000),
          ),
          PeerOwner.own,
        );
      });

      test('another user id: foreign', () {
        expect(
          owner(
            header + serverEnd + row('0100007F:D431', '0100007F:1F90', 1001),
          ),
          PeerOwner.foreign,
        );
      });

      test('no row of the client\'s end: foreign', () {
        expect(owner(header + serverEnd), PeerOwner.foreign);
        // The same ports on another address, or towards another port, are other connections.
        expect(
          owner(
            header +
                serverEnd +
                row('0A00000A:D431', '0A00000A:1F90', 1000) +
                row('0100007F:D431', '0100007F:1F91', 1000),
          ),
          PeerOwner.foreign,
        );
      });

      test(
        'the overflow id 65534: foreign, also when it is this program\'s',
        () {
          final String table =
              header + serverEnd + row('0100007F:D431', '0100007F:1F90', 65534);
          expect(owner(table), PeerOwner.foreign);
          expect(owner(table, uid: 65534), PeerOwner.foreign);
        },
      );

      test('no row of the server\'s end: the table is not ours, unknown', () {
        expect(owner(header), PeerOwner.unknown);
        expect(owner(''), PeerOwner.unknown);
        expect(
          owner(header + row('0100007F:D431', '0100007F:1F90', 1000)),
          PeerOwner.unknown,
        );
      });

      test('IPv4-mapped rows of /proc/net/tcp6, and ::1', () {
        const String mapped = '0000000000000000FFFF00000100007F';
        expect(
          owner(
            header +
                row('$mapped:1F90', '$mapped:D431', 0) +
                row('$mapped:D431', '$mapped:1F90', 1000),
          ),
          PeerOwner.own,
        );
        const String one = '00000000000000000000000001000000';
        final String table =
            header +
            row('$one:1F90', '$one:D431', 0) +
            row('$one:D431', '$one:1F90', 1000);
        expect(owner(table, peer: v6), PeerOwner.own);
        expect(owner(table), PeerOwner.unknown);
      });

      test('two rows of the client\'s end with different ids: foreign', () {
        expect(
          owner(
            header +
                serverEnd +
                row('0100007F:D431', '0100007F:1F90', 1000) +
                row('0100007F:D431', '0100007F:1F90', 1001),
          ),
          PeerOwner.foreign,
        );
      });
    });

    group('lsof', () {
      PeerOwner owner(String listing, {InternetAddress? peer, int uid = 501}) =>
          lsofOwner(
            listing,
            peer: peer ?? v4,
            peerPort: 54321,
            localPort: 8080,
            uid: uid,
          );
      const String serverEnd =
          'p100\nu501\nf9\nn127.0.0.1:8080->127.0.0.1:54321\n';

      test('the client\'s end under this user id: own', () {
        expect(
          owner(
            '${serverEnd}p200\nu501\nf30\nn127.0.0.1:54321->127.0.0.1:8080\n',
          ),
          PeerOwner.own,
        );
        // Both ends in one process (a test, a tool that fetches its own page).
        expect(
          owner(
            'p100\nu501\nf4\nn127.0.0.1:54321->127.0.0.1:8080\n'
            'f5\nn127.0.0.1:8080->127.0.0.1:54321\n',
          ),
          PeerOwner.own,
        );
      });

      test(
        'the client\'s end not listed (another account\'s socket): foreign',
        () {
          expect(owner(serverEnd), PeerOwner.foreign);
          expect(
            owner(
              '${serverEnd}p200\nu501\nf30\nn127.0.0.1:54321->127.0.0.1:8081\n',
            ),
            PeerOwner.foreign,
          );
        },
      );

      test(
        'the client\'s end under another user id (a list made as root): foreign',
        () {
          expect(
            owner(
              '${serverEnd}p200\nu502\nf30\nn127.0.0.1:54321->127.0.0.1:8080\n',
            ),
            PeerOwner.foreign,
          );
          expect(
            owner(
              '${serverEnd}p200\nu501\nf30\nn127.0.0.1:54321->127.0.0.1:8080\n'
              'p300\nu502\nf30\nn127.0.0.1:54321->127.0.0.1:8080\n',
            ),
            PeerOwner.foreign,
          );
        },
      );

      test(
        'the server\'s end not listed: lsof does not see this connection, unknown',
        () {
          expect(owner(''), PeerOwner.unknown);
          expect(
            owner('p200\nu501\nf30\nn127.0.0.1:54321->127.0.0.1:8080\n'),
            PeerOwner.unknown,
          );
        },
      );

      test('::1 in brackets', () {
        expect(
          owner(
            'p100\nu501\nf9\nn[::1]:8080->[::1]:54321\n'
            'p200\nu501\nf30\nn[::1]:54321->[::1]:8080\n',
            peer: v6,
          ),
          PeerOwner.own,
        );
      });
    });
  });

  group('the listener', () {
    test(
      'holds its port alone: a second bind of 127.0.0.1 on it fails',
      () async {
        final LoopbackServer server = await LoopbackServer.bind();
        addTearDown(server.close);
        await expectLater(
          ServerSocket.bind(InternetAddress.loopbackIPv4, server.port),
          throwsA(isA<SocketException>()),
        );
        await expectLater(
          HttpServer.bind(InternetAddress.loopbackIPv4, server.port),
          throwsA(isA<SocketException>()),
        );
      },
    );

    test(
      'the page that answers a redirect takes the query out of the history',
      () async {
        late Answer done;
        late Answer icon;
        await _run(_oauth(), (Uri url) async {
          final Uri authorize = await launch(url);
          icon = await send('GET', url.replace(path: '/favicon.ico'));
          done = await send('GET', _redirect(authorize));
        }, peerOwner: _own);
        final String nonce = RegExp(
          r'<script nonce="([A-Za-z0-9_-]{22})">history\.replaceState\(null,"",location\.pathname\)'
          r'</script>',
        ).firstMatch(done.body)![1]!;
        expect(
          done.headers.value('content-security-policy'),
          contains("script-src 'nonce-$nonce';"),
        );
        // A page whose address has no query runs nothing.
        expect(icon.body, isNot(contains('<script')));
        expect(
          icon.headers.value('content-security-policy'),
          isNot(contains('script-src')),
        );
      },
    );

    test(
      'a form with two Origin headers is refused, and nothing fails unhandled',
      () async {
        final Completer<String> raw = Completer<String>();
        final String token = await _run(
          RecaptchaFlow(siteKey: '6LcTestSiteKey-for_the_loopback_page_0001'),
          (Uri shown) async {
            final Uri url = await launch(shown);
            final String body = Uri(
              queryParameters: <String, String>{
                'state': url.queryParameters['state']!,
                'token': 'from-two-origins',
              },
            ).query;
            final Socket socket = await Socket.connect(
              InternetAddress.loopbackIPv4,
              url.port,
            );
            socket.write(
              'POST ${url.path} HTTP/1.1\r\n'
              'Host: ${url.host}:${url.port}\r\n'
              'Origin: http://${url.host}:${url.port}\r\n'
              'Origin: https://evil.example\r\n'
              'Content-Type: application/x-www-form-urlencoded\r\n'
              'Content-Length: ${body.length}\r\n'
              'Connection: close\r\n\r\n$body',
            );
            await socket.flush();
            raw.complete(await utf8.decoder.bind(socket).join());
            await socket.close();
            await postForm(url, <String, String>{
              'state': url.queryParameters['state']!,
              'token': 'good',
            });
          },
          peerOwner: _own,
        );
        final String response = await raw.future;
        expect(response, startsWith('HTTP/1.1 400'));
        expect(response, contains('x-secure-flow-refusal: origin'));
        expect(token, 'good');
      },
    );
  });

  group('an OAuthFlow runs once', () {
    OAuthFlow flow({bool pkce = true}) => OAuthFlow.authorization(
      providerId: 'oidc.fake',
      authorizationUrl: (String redirectUri) => Uri.https(
        'idp.example',
        '/authorize',
        <String, String>{'redirect_uri': redirectUri, 'state': _state},
      ),
      state: _state,
      pkce: pkce,
    );

    test(
      'a second run on the loopback server throws a StateError and shows nothing',
      () async {
        final OAuthFlow once = flow();
        final OAuthResult first = await _run(once, (Uri url) async {
          await send('GET', _redirect(await launch(url)));
        }, peerOwner: _own);
        expect((first as OAuthRedirect).codeVerifier, isNotNull);
        bool shown = false;
        final Object error = await _errorOf(
          _run(once, (Uri url) async => shown = true, peerOwner: _own),
        );
        expect(error, isStateError);
        expect('$error', contains('has run already'));
        expect(shown, isFalse);
      },
    );

    test('also after a run that failed, and through map', () async {
      final OAuthFlow once = flow(pkce: false);
      final SecureFlow<String> mapped = once.map((OAuthResult r) => 'done');
      expect(
        await _errorOf(
          _run(
            mapped,
            (Uri url) async {},
            peerOwner: _own,
            timeout: const Duration(milliseconds: 200),
          ),
        ),
        isA<SecureFlowTimeout>(),
      );
      expect(
        await _errorOf(_run(mapped, (Uri url) async {}, peerOwner: _own)),
        isStateError,
      );
      expect(
        await _errorOf(_run(once, (Uri url) async {}, peerOwner: _own)),
        isStateError,
      );
    });

    test('a second run with a provider app throws a StateError', () async {
      final OAuthFlow once = flow();
      final _App app = _App();
      expect(await once.run(presenter: app), isA<OAuthTokens>());
      expect(await _errorOf(once.run(presenter: app)), isStateError);
      expect(app.requests, 1);
    });

    test(
      'a discovery flow too, before the document is fetched again',
      () async {
        int fetches = 0;
        final OAuthFlow once = OAuthFlow.discovery(
          providerId: 'oidc.fake',
          issuer: Uri.parse('https://idp.example'),
          discovery: OidcDiscovery(
            httpGet:
                (
                  Uri url,
                  Map<String, String> headers,
                  Future<void> abort,
                ) async {
                  fetches++;
                  return OidcHttpResponse(
                    statusCode: 200,
                    headers: const <String, String>{},
                    body: Stream<List<int>>.value(
                      utf8.encode(
                        jsonEncode(<String, Object>{
                          'issuer': 'https://idp.example',
                          'authorization_endpoint':
                              'https://idp.example/authorize',
                          'token_endpoint': 'https://idp.example/token',
                          'jwks_uri': 'https://idp.example/jwks',
                        }),
                      ),
                    ),
                  );
                },
          ),
          authorizationUrl: (OidcConfiguration c, String redirectUri) =>
              c.authorizationEndpoint.replace(
                queryParameters: <String, String>{
                  'redirect_uri': redirectUri,
                  'state': _state,
                },
              ),
          state: _state,
        );
        await _run(once, (Uri url) async {
          await send('GET', _redirect(await launch(url)));
        }, peerOwner: _own);
        expect(fetches, 1);
        expect(
          await _errorOf(_run(once, (Uri url) async {}, peerOwner: _own)),
          isStateError,
        );
        expect(fetches, 1);
      },
    );
  });
}

final class _App implements ProviderAppPresenter {
  int requests = 0;

  @override
  SecurePresenterKind get kind => SecurePresenterKind.providerApp;

  @override
  bool canSignIn(String providerId) => true;

  @override
  Future<OAuthResult> signIn(OAuthAppRequest request) async {
    requests++;
    return OAuthTokens(idToken: 'id');
  }
}
