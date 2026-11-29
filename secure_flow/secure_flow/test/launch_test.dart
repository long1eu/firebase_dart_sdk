// The launch of a flow on the loopback server: the presenter is shown a launch address that is good
// once, the URL of the flow goes to the browser in the answer to it, and only a connection of this
// program's own account takes part. The account of a connection and the times are a seam
// (LoopbackSettings), and some tests ask the real system.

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
  Duration launchHold = Duration.zero,
  bool requirePeerCheck = false,
  Duration timeout = const Duration(seconds: 10),
}) async {
  Future<void>? browsing;
  try {
    return await LoopbackSettings(
      peerOwner: peerOwner,
      launchGrace: launchGrace,
      launchHold: launchHold,
    ).run(() {
      final CallbackPresenter presenter = CallbackPresenter((Uri shown) {
        browsing = browser(shown);
      });
      return requirePeerCheck
          ? flow.runWithAccountCheck(presenter: presenter, timeout: timeout)
          : flow.run(presenter: presenter, timeout: timeout);
    });
  } finally {
    await browsing;
  }
}

Future<Object> _errorOf(Future<Object?> future) => future.then<Object>(
  (Object? value) => fail('expected an error, got $value'),
  onError: (Object e) => e,
);

/// A request after the run ended: the not-found page of its server (404), the failed page of
/// the hold on its port (400, the run ended without a taken answer), or no answer at all (the
/// connection was dropped as the server closed). Never a page of the flow or a redirect.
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

/// A flow with a page, which counts how often the page was built.
final class _PageFlow extends SecureFlow<String> {
  int pages = 0;

  @override
  SecureFlowPurpose get purpose => SecureFlowPurpose.recaptcha;

  @override
  List<SecurePresenterKind> get presenterKinds => SecurePresenterKind.values;

  @override
  SecureFlowHost get host => SecureFlowHost.loopbackIPv4;

  @override
  SecureAnswer get answer => const SecureAnswer.form();

  @override
  Uri start(SecureFlowSession session) =>
      Uri.parse('${session.address}?state=${session.state}');

  @override
  SecurePage? page(SecureFlowSession session) {
    pages++;
    return const SecurePage.message(title: 'The page', text: 'Of the flow.');
  }

  @override
  String parse(Map<String, String> parameters, SecureFlowSession session) =>
      parameters['token'] ?? '';
}

/// One GET of [url] over a connection that comes from [source], written by hand. Returns the
/// response as text.
Future<String> _getFrom(InternetAddress source, Uri url) async {
  final Socket socket = await Socket.connect(
    InternetAddress.loopbackIPv4,
    url.port,
    sourceAddress: source,
    timeout: const Duration(seconds: 5),
  );
  try {
    socket.write(
      'GET ${url.path} HTTP/1.1\r\n'
      'Host: ${url.host}:${url.port}\r\n'
      'Connection: close\r\n\r\n',
    );
    await socket.flush();
    return await utf8.decoder
        .bind(socket)
        .join()
        .timeout(const Duration(seconds: 5));
  } finally {
    socket.destroy();
  }
}

/// An address of this machine that is not 127.0.0.1 and from which 127.0.0.1 can be reached, or
/// null: on Linux 127.0.0.2 (all of 127.0.0.0/8 is local there), else an address of a network
/// interface.
Future<InternetAddress?> _otherLocalAddress() async {
  final List<InternetAddress> candidates = <InternetAddress>[
    if (Platform.isLinux) InternetAddress('127.0.0.2'),
    for (final NetworkInterface interface in await NetworkInterface.list(
      type: InternetAddressType.IPv4,
    ))
      ...interface.addresses,
  ];
  final ServerSocket listener = await ServerSocket.bind(
    InternetAddress.loopbackIPv4,
    0,
  );
  listener.listen((Socket socket) => socket.destroy());
  try {
    for (final InternetAddress candidate in candidates) {
      try {
        final Socket socket = await Socket.connect(
          InternetAddress.loopbackIPv4,
          listener.port,
          sourceAddress: candidate,
          timeout: const Duration(seconds: 2),
        );
        socket.destroy();
        return candidate;
      } on Object {
        // Not an address a connection to 127.0.0.1 can come from.
      }
    }
    return null;
  } finally {
    await listener.close();
  }
}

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
        expect(
          error,
          isA<SecureFlowRefused>().having(
            (SecureFlowRefused e) => e.accountCheckUnavailable,
            'accountCheckUnavailable',
            isFalse,
          ),
        );
        expect('$error', contains('a second one came'));
        expect('$error', isNot(contains(shown.path.substring(1))));
        expect('$error', isNot(contains(_state)));
        expect(second.status, HttpStatus.notFound);
        expect(_refusal(second), 'launch-used');
        expect(second.headers.value(HttpHeaders.locationHeader), isNull);
        expect(late, anyOf(isNull, HttpStatus.notFound, HttpStatus.badRequest));
        expect(_parsed, 0);
      },
    );

    test(
      'a request that is not a GET, or for another host, ends the run',
      () async {
        for (final ({String method, String? host}) request
            in <({String method, String? host})>[
              (method: 'POST', host: null),
              (method: 'PUT', host: null),
              (method: 'GET', host: 'evil.example'),
            ]) {
          late Answer answer;
          int? late;
          final Object error = await _errorOf(
            _run(_oauth(), (Uri url) async {
              answer = await send(
                request.method,
                url,
                hostHeader: request.host,
              );
              late = await _statusAfter(url);
            }, peerOwner: _own),
          );
          expect(error, isA<SecureFlowRefused>(), reason: '$request');
          expect('$error', contains('does not send'), reason: '$request');
          expect(answer.status, HttpStatus.badRequest, reason: '$request');
          expect(_refusal(answer), 'launch-request', reason: '$request');
          expect(answer.headers.value(HttpHeaders.locationHeader), isNull);
          expect(answer.body, isNot(contains(_state)));
          expect(
            late,
            anyOf(isNull, HttpStatus.notFound, HttpStatus.badRequest),
            reason: '$request',
          );
        }
      },
    );

    test(
      'a HEAD gets a 405, does not use it up, and the run goes on',
      () async {
        final List<Answer> heads = <Answer>[];
        final OAuthRedirect redirect = await _run(_oauth(), (Uri url) async {
          heads.add(await send('HEAD', url));
          final Uri authorize = await launch(url);
          // Afterwards too: it is not the second fetch that ends the run.
          heads.add(await send('HEAD', url));
          expect((await send('GET', _redirect(authorize))).status, 200);
        }, peerOwner: _own);
        expect(redirect.parameters['code'], 'c');
        for (final Answer head in heads) {
          expect(head.status, HttpStatus.methodNotAllowed);
          expect(head.headers.value(HttpHeaders.allowHeader), 'GET');
          expect(head.headers.value(HttpHeaders.locationHeader), isNull);
          expect(head.body, isEmpty);
          expect(_refusal(head), isNull);
        }
      },
    );

    test('a request to another path gets a 404 and never ends the run, before or after the '
        'launch', () async {
      // What a web page open in any browser of the machine can send to a port it guesses.
      const Map<String, String> crossSite = <String, String>{
        'origin': 'https://evil.example',
        'sec-fetch-site': 'cross-site',
        'sec-fetch-mode': 'no-cors',
      };
      final List<Answer> others = <Answer>[];
      Future<void> knock(Uri url) async {
        for (final String path in <String>[
          '/favicon.ico',
          '/.well-known/appspecific/com.chrome.devtools.json',
          '/x',
          '/admin',
          // As long as a launch address, and as the path of the flow with something added.
          '/${'x' * 22}',
          '//',
        ]) {
          others.add(await send('GET', url.replace(path: path)));
          others.add(
            await send('GET', url.replace(path: path), headers: crossSite),
          );
        }
        others.add(await send('POST', url.replace(path: '/x'), body: 'a=b'));
        others.add(
          await send(
            'GET',
            url.replace(path: '/x'),
            hostHeader: 'evil.example',
          ),
        );
      }

      final OAuthRedirect redirect = await _run(_oauth(), (Uri url) async {
        await knock(url);
        final Uri authorize = await launch(url);
        await knock(url);
        expect((await send('GET', _redirect(authorize))).status, 200);
      }, peerOwner: _own);
      expect(redirect.parameters['code'], 'c');
      expect(others, hasLength(28));
      for (final Answer other in others) {
        expect(other.status, HttpStatus.notFound);
        expect(_refusal(other), isNull);
        expect(other.body, isNot(contains(_state)));
      }
    });

    test(
      'the page of a flow is built only for a request that carries the state',
      () async {
        final _PageFlow flow = _PageFlow();
        late Answer without;
        late Answer wrong;
        int builtBefore = -1;
        final String token = await _run(flow, (Uri shown) async {
          final Uri url = await launch(shown);
          without = await send('GET', url.replace(query: ''));
          wrong = await send(
            'GET',
            url.replace(queryParameters: <String, String>{'state': 'guess'}),
          );
          builtBefore = flow.pages;
          final Answer page = await send('GET', url);
          expect(page.status, 200);
          expect(page.body, contains('The page'));
          await postForm(url, <String, String>{
            'state': url.queryParameters['state']!,
            'token': 'good',
          });
        }, peerOwner: _own);
        expect(token, 'good');
        expect(_refusal(without), 'state');
        expect(_refusal(wrong), 'state');
        expect(builtBefore, 0);
        expect(flow.pages, 1);
      },
    );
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

  group('a connection that does not come from a loopback address', () {
    test(
      'is another account\'s without a lookup: refused, and the run ends',
      () async {
        final InternetAddress? source = await _otherLocalAddress();
        if (source == null) {
          markTestSkipped('This machine has no other address to connect from.');
          return;
        }
        // Each answer of the system's lookup for such a connection would be wrong: it finds no
        // row for it (unknown), and Windows answers own.
        for (final PeerOwner lookupSays in <PeerOwner>[
          PeerOwner.unknown,
          PeerOwner.own,
        ]) {
          final List<String> lookedUp = <String>[];
          late String launched;
          bool shown = false;
          final Object error = await _errorOf(
            _run(
              _oauth(),
              (Uri url) async {
                shown = true;
                launched = await _getFrom(source, url);
              },
              peerOwner: (String peer, int _, int _) async {
                lookedUp.add(peer);
                return lookupSays;
              },
              // Unknown would only hold the answer; the run must end at once.
              launchGrace: const Duration(seconds: 30),
            ),
          );
          expect(shown, isTrue);
          expect(error, isA<SecureFlowRefused>(), reason: '$source');
          expect('$error', contains('does not belong to the account'));
          expect(launched, startsWith('HTTP/1.1 400'), reason: '$source');
          expect(launched, contains('x-secure-flow-refusal: account'));
          expect(launched.toLowerCase(), isNot(contains('location:')));
          expect(launched, isNot(contains(_state)));
          expect(lookedUp, isEmpty, reason: '$source');
        }
      },
    );

    test('only 127.0.0.1, ::1 and ::ffff:127.0.0.1 are loopback peers', () {
      for (final String address in <String>[
        '127.0.0.1',
        '::1',
        '0:0:0:0:0:0:0:1',
        '::ffff:127.0.0.1',
        '::FFFF:7f00:1',
      ]) {
        expect(isLoopbackPeer(address), isTrue, reason: address);
      }
      for (final String address in <String>[
        '127.0.0.2',
        '127.1.0.1',
        '127.255.255.254',
        '192.168.0.102',
        '10.0.0.1',
        '0.0.0.0',
        '::',
        '::2',
        '::ffff:127.0.0.2',
        '::ffff:192.168.0.102',
        '::fffe:127.0.0.1',
        '1::1',
        'fe80::1',
        '::1%lo0',
        '127.0.0.1 ',
        '127.1',
        'localhost',
        '',
      ]) {
        expect(isLoopbackPeer(address), isFalse, reason: address);
      }
    });

    test('the lookup of every system answers foreign for one', () async {
      for (final String system in <String>[
        'linux',
        'macos',
        'windows',
        'android',
        'ios',
        'fuchsia',
      ]) {
        for (final String address in <String>[
          '127.0.0.2',
          '192.168.0.102',
          '::ffff:10.0.0.1',
          'fe80::1',
        ]) {
          expect(
            await systemPeerOwner(
              address,
              54321,
              8080,
              operatingSystem: system,
            ),
            PeerOwner.foreign,
            reason: '$system $address',
          );
        }
      }
    });
  });

  group('the hold after the launch', () {
    test('is 3 seconds, and 15 where the account cannot be told', () {
      expect(defaultLaunchHold, const Duration(seconds: 3));
      expect(defaultLaunchGrace, const Duration(seconds: 15));
    });

    test(
      'an answer is held, unparsed, until it has passed, also when every connection is '
      'this program\'s own',
      () async {
        const Duration hold = Duration(milliseconds: 900);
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
          peerOwner: _own,
          launchHold: hold,
          requirePeerCheck: true,
        );
        expect(parsedMidway, 0);
        expect(_parsed, 1);
        expect(
          sinceLaunch.elapsed,
          greaterThanOrEqualTo(hold - const Duration(milliseconds: 100)),
        );
        expect(redirect.parameters['code'], 'c');
      },
    );

    test(
      'a second fetch of the launch address within it ends the run, and the held answer '
      'is dropped',
      () async {
        late Answer firstAnswer;
        late Answer persons;
        final Object error = await _errorOf(
          _run(
            _oauth(),
            (Uri url) async {
              // Someone fetched the launch address through a relay of the person's account.
              final Uri authorize = await launch(url);
              final Future<Answer> held = send('GET', _redirect(authorize));
              await Future<void>.delayed(const Duration(milliseconds: 300));
              expect(_parsed, 0);
              // The person's browser is up.
              persons = await send('GET', url);
              firstAnswer = await held;
            },
            peerOwner: _own,
            launchHold: const Duration(seconds: 30),
          ),
        );
        expect(error, isA<SecureFlowRefused>());
        expect(_refusal(persons), 'launch-used');
        expect(firstAnswer.status, HttpStatus.badRequest);
        expect(firstAnswer.body, contains('Sign-in failed'));
        expect(_parsed, 0);
      },
    );

    test('an answer that comes after it is not held', () async {
      final Stopwatch watch = Stopwatch();
      await _run(
        _oauth(),
        (Uri url) async {
          final Uri authorize = await launch(url);
          await Future<void>.delayed(const Duration(milliseconds: 500));
          watch.start();
          await send('GET', _redirect(authorize));
        },
        peerOwner: _own,
        launchHold: const Duration(milliseconds: 300),
      );
      expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
    });

    test(
      'where the account cannot be told, the longer of the two times is waited',
      () async {
        for (final ({Duration grace, Duration hold}) times
            in <({Duration grace, Duration hold})>[
              (
                grace: const Duration(milliseconds: 100),
                hold: const Duration(milliseconds: 800),
              ),
              (
                grace: const Duration(milliseconds: 800),
                hold: const Duration(milliseconds: 100),
              ),
            ]) {
          final Stopwatch sinceLaunch = Stopwatch();
          await _run(
            _oauth(),
            (Uri url) async {
              final Uri authorize = await launch(url);
              sinceLaunch.start();
              await send('GET', _redirect(authorize));
            },
            peerOwner: _unknown,
            launchGrace: times.grace,
            launchHold: times.hold,
          );
          expect(
            sinceLaunch.elapsed,
            greaterThanOrEqualTo(const Duration(milliseconds: 700)),
            reason: '$times',
          );
        }
      },
    );

    test('the default applies when nothing replaces it', () async {
      final Stopwatch sinceLaunch = Stopwatch();
      Future<void>? browsing;
      await LoopbackSettings(peerOwner: _own).run(
        () => _oauth().run(
          presenter: CallbackPresenter((Uri url) {
            browsing = () async {
              final Uri authorize = await launch(url);
              sinceLaunch.start();
              await send('GET', _redirect(authorize));
            }();
          }),
        ),
      );
      await browsing;
      expect(
        sinceLaunch.elapsed,
        greaterThanOrEqualTo(
          defaultLaunchHold - const Duration(milliseconds: 100),
        ),
      );
    });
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
            isA<SecureFlowRefused>()
                .having(
                  (SecureFlowRefused e) => e.accountCheckUnavailable,
                  'accountCheckUnavailable',
                  isTrue,
                )
                .having(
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

    test('no settings of a test relax a run that requires the check: only a lookup that '
        'answers own lets it run', () async {
      // The times at zero, and settings set again inside the run that requires the check.
      for (final Future<OAuthRedirect> Function() run
          in <Future<OAuthRedirect> Function()>[
            () =>
                const LoopbackSettings(
                  launchGrace: Duration.zero,
                  launchHold: Duration.zero,
                ).run(
                  () => LoopbackSettings(peerOwner: _unknown).run(
                    () => _oauth().runWithAccountCheck(
                      presenter: CallbackPresenter(
                        (Uri url) => fail('shown $url'),
                      ),
                      timeout: const Duration(seconds: 10),
                    ),
                  ),
                ),
            () => _RunsInside(
              // What a flow, a presenter or a map does inside the run cannot undo it either.
              () =>
                  LoopbackSettings(
                    peerOwner: _unknown,
                    launchGrace: Duration.zero,
                    launchHold: Duration.zero,
                  ).run(
                    () => _oauth().run(
                      presenter: CallbackPresenter(
                        (Uri url) => fail('shown $url'),
                      ),
                      timeout: const Duration(seconds: 10),
                    ),
                  ),
            ).runWithAccountCheck(),
          ]) {
        expect(
          await _errorOf(run()),
          isA<SecureFlowRefused>().having(
            (SecureFlowRefused e) => e.accountCheckUnavailable,
            'accountCheckUnavailable',
            isTrue,
          ),
        );
      }
      // The same settings with a lookup that answers own: the run goes on.
      final OAuthRedirect redirect = await _run(
        _oauth(),
        (Uri url) async {
          await send('GET', _redirect(await launch(url)));
        },
        peerOwner: _own,
        launchGrace: Duration.zero,
        requirePeerCheck: true,
      );
      expect(redirect.parameters['code'], 'c');
    });

    test(
      'a run outside the settings of a test is not changed by them, during or after',
      () async {
        // A run with the hold at zero and a lookup of its own goes on meanwhile.
        final Completer<void> release = Completer<void>();
        final Future<OAuthRedirect> inside = _run(_oauth(), (Uri url) async {
          final Uri authorize = await launch(url);
          await release.future;
          await send('GET', _redirect(authorize));
        }, peerOwner: _own);
        // Outside: the lookup of the system, and the default hold. The answer is not taken
        // within the first second, as it is at once under the settings.
        final List<PeerOwner> asked = <PeerOwner>[];
        Future<void> outside() async {
          expect(LoopbackSettings.current.launchHold, isNull);
          expect(LoopbackSettings.current.peerOwner, isNull);
          expect(LoopbackSettings.current.launchGrace, isNull);
          final Stopwatch sinceLaunch = Stopwatch();
          final int before = _parsed;
          int parsedMidway = -1;
          Future<void>? browsing;
          await _oauth().run(
            presenter: CallbackPresenter((Uri url) {
              browsing = () async {
                final Uri authorize = await launch(url);
                sinceLaunch.start();
                final Future<Answer> answer = send('GET', _redirect(authorize));
                await Future<void>.delayed(const Duration(seconds: 1));
                parsedMidway = _parsed;
                expect((await answer).status, 200);
              }();
            }),
            timeout: const Duration(seconds: 30),
          );
          await browsing;
          expect(parsedMidway, before, reason: 'taken before the hold passed');
          expect(
            sinceLaunch.elapsed,
            greaterThanOrEqualTo(
              defaultLaunchHold - const Duration(milliseconds: 200),
            ),
          );
        }

        await outside();
        release.complete();
        await inside;
        // And after settings were used: nothing of them is left.
        await LoopbackSettings(
          peerOwner: (String a, int b, int c) async {
            asked.add(PeerOwner.own);
            return PeerOwner.own;
          },
          launchHold: Duration.zero,
        ).run(() async {});
        await outside();
        expect(asked, isEmpty);
      },
      // The real lookup of the system and twice the default hold.
      testOn: 'linux || mac-os',
      timeout: const Timeout(Duration(seconds: 60)),
    );

    test(
      'a class with the run of 0.4.0 still compiles, and the check reaches its run',
      () async {
        bool required = false;
        final _RunsInside<int> flow = _RunsInside<int>(() async {
          required = accountCheckRequired;
          return 1;
        });
        await flow.run();
        expect(required, isFalse);
        await flow.runWithAccountCheck();
        expect(required, isTrue);
        expect(accountCheckRequired, isFalse);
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
        expect(
          error,
          isA<SecureFlowRefused>().having(
            (SecureFlowRefused e) => e.accountCheckUnavailable,
            'accountCheckUnavailable',
            isFalse,
          ),
        );
        expect('$error', contains('could not tell which account'));
        expect(launched.headers.value(HttpHeaders.locationHeader), isNull);
      },
    );

    test(
      'requiring the check changes nothing for a presenter that needs no loopback server',
      () async {
        final _App app = _App();
        final OAuthResult result = await LoopbackSettings(peerOwner: _unknown)
            .run(
              () => OAuthFlow.authorization(
                providerId: 'oidc.fake',
                authorizationUrl: (String redirectUri) =>
                    Uri.https('idp.example', '/authorize'),
                state: _state,
              ).runWithAccountCheck(presenter: app),
            );
        expect(result, isA<OAuthTokens>());
        expect(app.requests, 1);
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
            isA<SecureFlowRefused>()
                .having(
                  (SecureFlowRefused e) => e.accountCheckUnavailable,
                  'accountCheckUnavailable',
                  isTrue,
                )
                .having(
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
      String row(
        String local,
        String remote,
        int uid, {
        String state = '01',
        int inode = 4242,
      }) =>
          '   1: $local $remote $state 00000000:00000000 00:00000000 00000000  $uid        0 '
          '$inode 1 0000000000000000 20 4 30 10 -1\n';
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

      test('the user id 0, the administrator: own', () {
        final String table =
            header + serverEnd + row('0100007F:D431', '0100007F:1F90', 0);
        expect(owner(table), PeerOwner.own);
        expect(owner(table, uid: 0), PeerOwner.own);
      });

      test('a row of a socket no process holds (time-wait, or closed and without an inode) '
          'is not the client\'s end: foreign, also for root', () {
        for (final String closed in <String>[
          // The kernel prints the user id 0 for both, whoever owned the socket.
          row('0100007F:D431', '0100007F:1F90', 0, state: '06', inode: 0),
          row('0100007F:D431', '0100007F:1F90', 0, state: '06'),
          row('0100007F:D431', '0100007F:1F90', 0, state: '04', inode: 0),
          // Cut short: no inode column to read.
          '   1: 0100007F:D431 0100007F:1F90 01 00000000:00000000 00:00000000 00000000 '
              '0\n',
        ]) {
          final String table = header + serverEnd + closed;
          expect(owner(table, uid: 0), PeerOwner.foreign, reason: closed);
          expect(owner(table), PeerOwner.foreign, reason: closed);
        }
        // Next to a row that a process does hold, it changes nothing.
        expect(
          owner(
            header +
                serverEnd +
                row(
                  '0100007F:D431',
                  '0100007F:1F90',
                  0,
                  state: '06',
                  inode: 0,
                ) +
                row('0100007F:D431', '0100007F:1F90', 1000),
          ),
          PeerOwner.own,
        );
      });

      test('the effective user id is the second number of the Uid line', () {
        expect(
          effectiveUidOf(
            'Name:\tdart\nUmask:\t0022\nState:\tR (running)\nTgid:\t4242\n'
            'Uid:\t1000\t1001\t1002\t1003\nGid:\t2000\t2001\t2002\t2003\n',
          ),
          1001,
        );
        expect(effectiveUidOf('Uid:\t0\t0\t0\t0\n'), 0);
        expect(effectiveUidOf('Name:\tdart\nGid:\t1\t1\t1\t1\n'), isNull);
        expect(effectiveUidOf('Uid:\t1000\n'), isNull);
        expect(effectiveUidOf('Uid:\tabc\tdef\n'), isNull);
        expect(effectiveUidOf(''), isNull);
      });

      test(
        'the effective user id of this program is read from /proc/self/status',
        () async {
          final ProcessResult id = await Process.run('id', <String>['-u']);
          expect(
            effectiveUidOf(await File('/proc/self/status').readAsString()),
            int.parse('${id.stdout}'.trim()),
          );
        },
        testOn: 'linux',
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

      test(
        'the client\'s end under the user id 0 (a list made as root): own',
        () {
          expect(
            owner(
              '${serverEnd}p200\nu0\nf30\nn127.0.0.1:54321->127.0.0.1:8080\n',
            ),
            PeerOwner.own,
          );
          // Root and another account on one socket: not own.
          expect(
            owner(
              '${serverEnd}p200\nu0\nf30\nn127.0.0.1:54321->127.0.0.1:8080\n'
              'p300\nu502\nf30\nn127.0.0.1:54321->127.0.0.1:8080\n',
            ),
            PeerOwner.foreign,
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

  group('a lookup that runs a program', () {
    late Directory folder;
    setUp(() => folder = Directory.systemTemp.createTempSync('secure_flow_'));
    tearDown(() => folder.deleteSync(recursive: true));

    /// A program at an absolute path that ignores its arguments and runs [body].
    String script(String body) {
      final File file = File('${folder.path}/program')
        ..writeAsStringSync('#!/bin/sh\n$body\n');
      expect(
        Process.runSync('/bin/chmod', <String>['+x', file.path]).exitCode,
        0,
      );
      return file.path;
    }

    test('gives the output of a program that exits with 0', () async {
      expect(await processOutput(script('echo 501'), <String>['-u']), '501\n');
    });

    test('gives nothing for one that fails or cannot be started', () async {
      expect(
        await processOutput(script('echo 501; exit 1'), <String>[]),
        isNull,
      );
      expect(await processOutput('${folder.path}/missing', <String>[]), isNull);
    });

    test(
      'kills one that takes longer than the timeout, and gives nothing',
      () async {
        final Stopwatch watch = Stopwatch()..start();
        expect(
          await processOutput(
            script('echo early; exec sleep 20'),
            <String>[],
            timeout: const Duration(milliseconds: 300),
          ),
          isNull,
        );
        expect(watch.elapsed, lessThan(const Duration(seconds: 10)));
      },
    );

    test('the timeout is 5 seconds', () {
      expect(defaultLookupTimeout, const Duration(seconds: 5));
    });

    test(
      'macOS: an lsof that fails or takes too long is unknown, never own',
      () async {
        // A listing that would read as own, if it were taken.
        const String own =
            'echo p1; echo u\$(/usr/bin/id -u); echo n127.0.0.1:8080-\\>127.0.0.1:54321; '
            'echo n127.0.0.1:54321-\\>127.0.0.1:8080';
        Future<PeerOwner> lookup(String lsof, {Duration? timeout}) =>
            systemPeerOwner(
              '127.0.0.1',
              54321,
              8080,
              operatingSystem: 'macos',
              lsof: lsof,
              lookupTimeout: timeout ?? const Duration(seconds: 10),
            );
        // The seam works: this listing is taken.
        expect(await lookup(script(own)), PeerOwner.own);
        expect(await lookup(script('$own; exit 1')), PeerOwner.unknown);
        expect(await lookup('${folder.path}/missing'), PeerOwner.unknown);
        final Stopwatch watch = Stopwatch()..start();
        expect(
          await lookup(
            script('$own; exec sleep 20'),
            timeout: const Duration(milliseconds: 300),
          ),
          PeerOwner.unknown,
        );
        // Less than the default of 5 seconds: the time given is the one that is used.
        expect(watch.elapsed, lessThan(const Duration(seconds: 4)));
      },
    );
  }, testOn: 'linux || mac-os');

  group('the listener', () {
    test(
      'holds its port alone: a second process cannot bind it, with SO_REUSEADDR either',
      () async {
        final LoopbackServer server = await LoopbackServer.bind(alsoIPv6: true);
        addTearDown(server.close);
        final bool ipv6 = server.addressCount == 2;
        final String root = Platform.environment['SystemRoot'] ?? r'C:\Windows';
        final ProcessResult result = await Process.run(
          '$root\\System32\\WindowsPowerShell\\v1.0\\powershell.exe',
          <String>[
            '-NoLogo',
            '-NoProfile',
            '-NonInteractive',
            '-ExecutionPolicy',
            'Bypass',
            '-EncodedCommand',
            // Base64 of UTF-16LE: no quoting of the script on the command line.
            base64.encode(<int>[
              for (final int unit in _reuseBindScript(
                server.port,
                ipv6,
              ).codeUnits) ...<int>[unit & 0xff, unit >> 8],
            ]),
          ],
        );
        // In the log of the CI job, whatever the outcome.
        print('second process:\n${result.stdout}${result.stderr}');
        expect(result.exitCode, 0, reason: '${result.stderr}');
        final Map<String, String> outcome = <String, String>{
          for (final String line in const LineSplitter().convert(
            '${result.stdout}',
          ))
            if (line.contains('='))
              line.substring(0, line.indexOf('=')).trim(): line
                  .substring(line.indexOf('=') + 1)
                  .trim(),
        };
        // The probe is able to take a port: one whose holder shares it.
        expect(outcome['control-shared'], 'bound');
        // It is refused one whose holder set no option at all: so a refusal of the server's
        // port below shows that the port cannot be taken over, not which option Dart set.
        expect(outcome['control-default'], startsWith('refused:'));
        // And it is refused one whose holder asked for exclusive use.
        expect(outcome['control-exclusive'], startsWith('refused:'));
        // The server's port is refused in the same way.
        expect(outcome['target-ipv4'], startsWith('refused:'));
        if (ipv6) {
          expect(outcome['target-ipv6'], startsWith('refused:'));
        }
        // The server still listens on its port.
        final Socket client = await Socket.connect(
          InternetAddress.loopbackIPv4,
          server.port,
          timeout: const Duration(seconds: 5),
        );
        client.destroy();
      },
      testOn: 'windows',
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

    test(
      'also after a run that sent a browser to the authorization URL and then '
      'failed, and through map',
      () async {
        final OAuthFlow once = flow(pkce: false);
        final SecureFlow<String> mapped = once.map((OAuthResult r) => 'done');
        expect(
          await _errorOf(
            _run(
              mapped,
              launch,
              peerOwner: _own,
              timeout: const Duration(seconds: 1),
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
      },
    );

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

  group('a run that gave nothing away does not use an OAuthFlow up', () {
    Uri authorize(String redirectUri) => Uri.https(
      'idp.example',
      '/authorize',
      <String, String>{'redirect_uri': redirectUri, 'state': _state},
    );
    OAuthFlow flow({int port = 0}) => OAuthFlow.authorization(
      providerId: 'oidc.fake',
      authorizationUrl: authorize,
      state: _state,
      port: port,
      pkce: true,
    );

    /// Runs [once] to its result, then expects that it is used up.
    Future<void> runsThenIsUsed(SecureFlow<OAuthResult> once) async {
      expect(
        await _run(once, (Uri url) async {
          await send('GET', _redirect(await launch(url)));
        }, peerOwner: _own),
        isA<OAuthRedirect>(),
      );
      expect(
        await _errorOf(_run(once, (Uri url) async {}, peerOwner: _own)),
        isStateError,
      );
    }

    test('a refusal before the flow is prepared', () async {
      final OAuthFlow once = flow();
      expect(
        await _errorOf(
          _run(
            once,
            (Uri url) async => fail('shown'),
            peerOwner: _unknown,
            requirePeerCheck: true,
          ),
        ),
        isA<SecureFlowRefused>(),
      );
      await runsThenIsUsed(once);
    });

    test('a discovery document that could not be fetched', () async {
      int fetches = 0;
      final OAuthFlow once = OAuthFlow.discovery(
        providerId: 'oidc.fake',
        issuer: Uri.parse('https://idp.example'),
        discovery: OidcDiscovery(
          httpGet:
              (Uri url, Map<String, String> headers, Future<void> abort) async {
                if (++fetches == 1) {
                  throw const SocketException('offline');
                }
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
            authorize(redirectUri),
        state: _state,
      );
      expect(
        await _errorOf(
          _run(once, (Uri url) async => fail('shown'), peerOwner: _own),
        ),
        isA<OidcDiscoveryException>(),
      );
      expect(fetches, 1);
      await runsThenIsUsed(once);
      expect(fetches, 2);
    });

    test('a port that is taken', () async {
      final ServerSocket other = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final OAuthFlow once = flow(port: other.port);
      expect(
        await _errorOf(
          _run(once, (Uri url) async => fail('shown'), peerOwner: _own),
        ),
        isA<SocketException>(),
      );
      await other.close();
      await runsThenIsUsed(once);
    });

    test('an authorization URL that could not be built', () async {
      int built = 0;
      final OAuthFlow once = OAuthFlow.authorization(
        providerId: 'oidc.fake',
        authorizationUrl: (String redirectUri) => ++built == 1
            ? throw const FormatException('no endpoint yet')
            : authorize(redirectUri),
        state: _state,
      );
      expect(
        await _errorOf(
          _run(once, (Uri url) async => fail('shown'), peerOwner: _own),
        ),
        isFormatException,
      );
      await runsThenIsUsed(once);
    });

    test('a presenter that fails before anything fetched the launch '
        'address', () async {
      final OAuthFlow once = flow();
      expect(
        await _errorOf(
          _run(
            once,
            (Uri url) => throw StateError('no browser'),
            peerOwner: _own,
          ),
        ),
        isA<StateError>().having(
          (StateError e) => e.message,
          'message',
          'no browser',
        ),
      );
      await runsThenIsUsed(once);
    });

    test(
      'a launch address that nobody fetched before the timeout, and through map',
      () async {
        final OAuthFlow once = flow();
        expect(
          await _errorOf(
            _run(
              once.map((OAuthResult r) => 'done'),
              (Uri url) async {},
              peerOwner: _own,
              timeout: const Duration(milliseconds: 200),
            ),
          ),
          isA<SecureFlowTimeout>(),
        );
        await runsThenIsUsed(once);
      },
    );

    test('a fetch of the launch address that was refused: no redirect was '
        'sent', () async {
      final OAuthFlow once = flow();
      expect(
        await _errorOf(
          _run(once, (Uri url) async {
            expect((await send('POST', url)).status, 400);
          }, peerOwner: _own),
        ),
        isA<SecureFlowRefused>(),
      );
      await runsThenIsUsed(once);
    });

    test(
      'while a run that built its URL goes on, a second run is refused before '
      'it shows anything',
      () async {
        final OAuthFlow once = flow();
        final Completer<void> shown = Completer<void>();
        final Completer<void> proceed = Completer<void>();
        final Future<OAuthResult> first = _run(once, (Uri url) async {
          shown.complete();
          await proceed.future;
          await send('GET', _redirect(await launch(url)));
        }, peerOwner: _own);
        await shown.future;
        expect(
          await _errorOf(
            _run(once, (Uri url) async => fail('shown'), peerOwner: _own),
          ),
          isStateError,
        );
        proceed.complete();
        expect(await first, isA<OAuthRedirect>());
      },
    );

    test('two runs of one object that started in the same instant: the first '
        'browser gets the URL, the second run ends', () async {
      final OAuthFlow once = OAuthFlow.authorization(
        providerId: 'oidc.fake',
        authorizationUrl: authorize,
        state: _state,
      );
      final Completer<Uri> shownA = Completer<Uri>();
      final Completer<Uri> shownB = Completer<Uri>();
      final Future<OAuthResult> a = _run(once, (Uri url) async {
        shownA.complete(url);
      }, peerOwner: _own);
      final Future<Object> b = _errorOf(
        _run(once, (Uri url) async {
          shownB.complete(url);
        }, peerOwner: _own),
      );
      final Uri target = await launch(await shownA.future);
      final Answer second = await send('GET', await shownB.future);
      expect(second.status, 400);
      expect(second.headers.value(HttpHeaders.locationHeader), isNull);
      expect(second.body, isNot(contains(_state)));
      final Object error = await b;
      expect(error, isStateError);
      expect('$error', contains('has run already'));
      await send('GET', _redirect(target));
      expect(await a, isA<OAuthRedirect>());
    });
  });
}

/// A flow of an app written against 0.4.0: it implements [SecureFlow] and its `run` has the
/// parameters of 0.4.0, no more. [body] is what its run does.
final class _RunsInside<T> implements SecureFlow<T> {
  _RunsInside(this.body);

  final Future<T> Function() body;

  @override
  Future<T> run({
    SecurePresenter? presenter,
    SecureEnvironment? environment,
    Duration? timeout,
    Future<void>? cancel,
  }) => body();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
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

/// A PowerShell script for a second process on Windows: it tries to bind a listening port with
/// `SO_REUSEADDR` set (and exclusive use off), the way a program takes over a port whose holder
/// did not ask for exclusive use, and prints one `name=outcome` line for each attempt, the
/// outcome being `bound` or `refused:<socket error>`.
///
/// * `control-shared`: a listener of its own that set `SO_REUSEADDR`. Must be `bound`, or the
///   probe proves nothing.
/// * `control-default`: a listener of its own with neither option. Refused on the CI runner
///   (Windows refuses an `SO_REUSEADDR` bind over another listener), and expected to be: it
///   records that the refusal of the target does not depend on exclusive use.
/// * `control-exclusive`: a listener of its own with exclusive use. Must be refused.
/// * `target-ipv4` (and `target-ipv6`): the port of the loopback server, [port].
String _reuseBindScript(int port, bool ipv6) =>
    """
\$ErrorActionPreference = 'Stop'
\$stream = [System.Net.Sockets.SocketType]::Stream
\$tcp = [System.Net.Sockets.ProtocolType]::Tcp
\$level = [System.Net.Sockets.SocketOptionLevel]::Socket
\$reuse = [System.Net.Sockets.SocketOptionName]::ReuseAddress
\$loopback = [System.Net.IPAddress]::Loopback

function Probe(\$address, \$port) {
  \$socket = [System.Net.Sockets.Socket]::new(\$address.AddressFamily, \$stream, \$tcp)
  try {
    \$socket.ExclusiveAddressUse = \$false
    \$socket.SetSocketOption(\$level, \$reuse, \$true)
    \$socket.Bind([System.Net.IPEndPoint]::new(\$address, \$port))
    return 'bound'
  } catch {
    \$e = \$_.Exception
    while (\$null -ne \$e.InnerException) { \$e = \$e.InnerException }
    if (\$e -is [System.Net.Sockets.SocketException]) {
      return 'refused:' + \$e.SocketErrorCode
    }
    return 'error:' + \$e.GetType().FullName + ':' + \$e.Message
  } finally {
    \$socket.Close()
  }
}

function Control(\$name, \$shared, \$exclusive) {
  \$first = [System.Net.Sockets.Socket]::new(\$loopback.AddressFamily, \$stream, \$tcp)
  try {
    \$first.ExclusiveAddressUse = \$exclusive
    if (\$shared) { \$first.SetSocketOption(\$level, \$reuse, \$true) }
    \$first.Bind([System.Net.IPEndPoint]::new(\$loopback, 0))
    \$first.Listen(1)
    \$taken = \$first.LocalEndPoint.Port
    \$outcome = Probe \$loopback \$taken
    Write-Output (\$name + '=' + \$outcome)
  } finally {
    \$first.Close()
  }
}

Control 'control-shared' \$true \$false
Control 'control-default' \$false \$false
Control 'control-exclusive' \$false \$true
\$outcome = Probe \$loopback $port
Write-Output ('target-ipv4=' + \$outcome)
${ipv6 ? """
\$outcome = Probe ([System.Net.IPAddress]::IPv6Loopback) $port
Write-Output ('target-ipv6=' + \$outcome)
""" : ''}
""";
