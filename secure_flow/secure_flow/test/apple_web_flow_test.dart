// AppleWebFlow against a fake Apple and a fake relay: the state grammar the relay depends on, the
// one delivery, the Origin of the relay, the checks of the ID token, and that nothing secret is in a
// URL or a toString.

@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:secure_flow/secure_flow.dart';
import 'package:test/test.dart' hide test;

import 'at_once.dart';
import 'browser.dart';

/// The state format of the relay (README, "Sign in with Apple through a relay").
final RegExp relayStateGrammar = RegExp(
  r'^\d{4,5}\.[A-Za-z0-9_-]{43}\.[A-Za-z0-9_-]{43}$',
);

const String servicesId = 'com.example.app.web';
const String relayOrigin = 'https://apple-relay.example.com';
final Uri returnUrl = Uri.parse('$relayOrigin/apple/return');
final AppleRelay relay = AppleRelay(
  servicesId: servicesId,
  returnUrl: returnUrl,
);
final String hashedNonce = 'ab' * 32;

String _b64(Object json) =>
    base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');

/// An ID token as Apple would make it (unsigned: the flow does not check signatures).
String appleToken({
  Object? iss = 'https://appleid.apple.com',
  Object? aud = servicesId,
  Object? nonce,
  Duration expiresIn = const Duration(minutes: 10),
  bool omitNonce = false,
  int? exp,
}) {
  final int now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  return '${_b64(<String, Object?>{'alg': 'RS256', 'kid': 'k1'})}.'
      '${_b64(<String, Object?>{'iss': iss, 'aud': aud, 'sub': '000123.abc', 'iat': now, 'exp': exp ?? now + expiresIn.inSeconds, if (!omitNonce) 'nonce': nonce ?? hashedNonce})}.'
      'c2lnbmF0dXJl';
}

/// What the fake relay got from the fake Apple: Apple's form fields.
typedef AppleAnswer = Map<String, String>;

/// The fake relay of the reference relay's rules: parses `state` (`P.R.S`), and posts the fields to
/// `http://127.0.0.1:P/R` with only `S` as state and the relay's Origin.
Future<Answer> relayForward(
  AppleAnswer apple, {
  String origin = relayOrigin,
  Map<String, String> extra = const <String, String>{},
}) {
  final Match match = RegExp(
    r'^(\d{4,5})\.([A-Za-z0-9_-]{43})\.([A-Za-z0-9_-]{43})$',
  ).firstMatch(apple['state']!)!;
  return postForm(
    Uri.parse('http://127.0.0.1:${match[1]}/${match[2]}'),
    <String, String>{
      'state': match[3]!,
      for (final String name in <String>['id_token', 'code', 'user', 'error'])
        if (apple[name] != null) name: apple[name]!,
      ...extra,
    },
    origin: origin,
  );
}

/// The fake Apple: the answer it posts for the authorization URL [url] once the person signed in.
AppleAnswer appleAnswer(
  Uri url, {
  String? idToken,
  String? user,
  String? code = 'c0de',
}) => <String, String>{
  'state': url.queryParameters['state']!,
  'id_token':
      idToken ??
      appleToken(
        aud: url.queryParameters['client_id'],
        nonce: url.queryParameters['nonce'],
      ),
  'code': ?code,
  'user': ?user,
};

/// Runs [flow] with a presenter whose "browser" is [browser]; returns once the browser is done too,
/// also when the run fails first.
Future<T> _run<T>(
  SecureFlow<T> flow,
  Future<void> Function(Uri url) browser, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  Future<void>? browsing;
  try {
    return await CallbackPresenter((Uri url) {
      browsing = launch(url).then(browser);
    }).run(flow, timeout: timeout);
  } finally {
    await browsing;
  }
}

Future<Object> _errorOf(Future<Object?> future) => future.then<Object>(
  (Object? value) => fail('expected an error, got $value'),
  onError: (Object e) => e,
);

AppleWebFlow _flow() => AppleWebFlow(relay: relay, hashedNonce: hashedNonce);

/// A token that is good but for its `exp`: [exp] as it is, or no `exp` at all when null.
String _tokenWithExp(Object? exp) =>
    '${_b64(<String, Object?>{'alg': 'RS256', 'kid': 'k1'})}.'
    '${_b64(<String, Object?>{'iss': 'https://appleid.apple.com', 'aud': servicesId, 'sub': '000123.abc', 'exp': ?exp, 'nonce': hashedNonce})}.'
    'c2lnbmF0dXJl';

void main() {
  group('the state the relay reads', () {
    test(
      'every state matches the relay grammar, over many flows and ports',
      () {
        final Random random = Random(1);
        final Set<String> seen = <String>{};
        for (int i = 0; i < 5000; i++) {
          final AppleWebFlow flow = _flow();
          final int port = 1024 + random.nextInt(65535 - 1024 + 1);
          final SecureFlowSession session = SecureFlowSession(
            host: flow.host,
            port: port,
            path: flow.answer.path!,
            state: flow.state,
          );
          final String state = flow.start(session).queryParameters['state']!;
          expect(state, matches(relayStateGrammar), reason: state);
          final List<String> parts = state.split('.');
          expect(parts[0], '$port');
          expect('/${parts[1]}', flow.answer.path);
          expect(parts[2], flow.state);
          expect(parts[1], isNot(parts[2]));
          expect(seen.add(parts[1]) && seen.add(parts[2]), isTrue);
        }
      },
    );

    test(
      'a run binds a port the relay accepts, and the state matches',
      () async {
        late Uri presented;
        await _run(_flow(), (Uri url) async {
          presented = url;
          await relayForward(appleAnswer(url));
        });
        expect(presented.queryParameters['state'], matches(relayStateGrammar));
      },
    );
  });

  group('the authorization URL', () {
    test('Apple\'s endpoint, form_post, the nonce hash, no token', () {
      final AppleWebFlow flow = _flow();
      final Uri url = flow.start(
        SecureFlowSession(
          host: flow.host,
          port: 54321,
          path: flow.answer.path!,
          state: flow.state,
        ),
      );
      expect(url.origin, 'https://appleid.apple.com');
      expect(url.path, '/auth/authorize');
      expect(url.queryParameters, <String, String>{
        'client_id': servicesId,
        'redirect_uri': returnUrl.toString(),
        'response_type': 'code id_token',
        'response_mode': 'form_post',
        'scope': 'name email',
        'state': url.queryParameters['state']!,
        'nonce': hashedNonce,
      });
      expect(url.query, contains('response_type=code%20id_token'));
      expect(url.query, contains('scope=name%20email'));
    });

    test(
      'without scopes: no scope parameter, still response_mode=form_post',
      () {
        final AppleWebFlow flow = AppleWebFlow(
          relay: relay,
          hashedNonce: hashedNonce,
          scopes: const <String>[],
        );
        final Uri url = flow.start(
          SecureFlowSession(
            host: flow.host,
            port: 4000,
            path: flow.answer.path!,
            state: flow.state,
          ),
        );
        expect(url.queryParameters.containsKey('scope'), isFalse);
        expect(url.queryParameters['response_mode'], 'form_post');
      },
    );
  });

  group('a sign-in through the relay', () {
    test('the token, the code, the user and the redirect URI', () async {
      late Answer page;
      final AppleWebResult result = await _run(_flow(), (Uri url) async {
        page = await relayForward(
          appleAnswer(
            url,
            user: jsonEncode(<String, Object?>{
              'name': <String, String>{'firstName': 'Ada', 'lastName': 'L'},
              'email': 'ada@privaterelay.example',
            }),
          ),
        );
      });
      expect(page.status, HttpStatus.ok);
      expect(page.headers.value(HttpHeaders.cacheControlHeader), 'no-store');
      expect(page.headers.value('referrer-policy'), 'no-referrer');
      expect(result.idToken.split('.'), hasLength(3));
      expect(result.authorizationCode, 'c0de');
      expect(result.redirectUri, returnUrl);
      expect(result.user?.firstName, 'Ada');
      expect(result.user?.lastName, 'L');
      expect(result.user?.email, 'ada@privaterelay.example');
      expect(
        result.toString(),
        'AppleWebResult(idToken: present, authorizationCode: present, user: present)',
      );
      expect(result.user.toString(), isNot(contains('Ada')));
    });

    test('without a code or a user', () async {
      final AppleWebResult result = await _run(_flow(), (Uri url) async {
        await relayForward(appleAnswer(url, code: null));
      });
      expect(result.authorizationCode, isNull);
      expect(result.user, isNull);
    });

    test(
      'a user field that is too long or has control characters is dropped',
      () async {
        final AppleWebResult result = await _run(_flow(), (Uri url) async {
          await relayForward(
            appleAnswer(
              url,
              user: jsonEncode(<String, Object?>{
                'name': <String, String>{
                  'firstName': 'x' * 257,
                  'lastName': 'a\nb',
                },
                'email': 'e@example.com',
              }),
            ),
          );
        });
        expect(result.user?.firstName, isNull);
        expect(result.user?.lastName, isNull);
        expect(result.user?.email, 'e@example.com');
      },
    );

    test('a user that is not JSON is no user', () async {
      final AppleWebResult result = await _run(_flow(), (Uri url) async {
        await relayForward(appleAnswer(url, user: '{not json'));
      });
      expect(result.user, isNull);
    });
  });

  group('the one delivery', () {
    test(
      'after the answer every request gets a 404 or a closed port',
      () async {
        late Object second;
        await _run(_flow(), (Uri url) async {
          final AppleAnswer answer = appleAnswer(url);
          expect((await relayForward(answer)).status, HttpStatus.ok);
          second = await relayForward(answer).then<Object>(
            (Answer a) => a.status,
            onError: (Object _) => 'closed',
          );
        });
        expect(second, anyOf(HttpStatus.notFound, 'closed'));
      },
    );

    test(
      'a first delivery without a token ends the run; a good one after it is not taken',
      () async {
        late Object second;
        late int first;
        final Object error = await _errorOf(
          _run(_flow(), (Uri url) async {
            final AppleAnswer good = appleAnswer(url);
            first = (await relayForward(<String, String>{
              'state': good['state']!,
            })).status;
            second = await relayForward(good).then<Object>(
              (Answer a) => a.status,
              onError: (Object _) => 'closed',
            );
          }),
        );
        expect(first, HttpStatus.badRequest);
        expect(second, anyOf(HttpStatus.notFound, 'closed'));
        expect(
          error,
          isA<AppleWebFailure>().having(
            (AppleWebFailure f) => f.reason,
            'reason',
            AppleWebFailureReason.response,
          ),
        );
      },
    );

    test(
      'a first delivery with a token of another nonce ends the run',
      () async {
        late Object second;
        final Object error = await _errorOf(
          _run(_flow(), (Uri url) async {
            final AppleAnswer good = appleAnswer(url);
            await relayForward(<String, String>{
              ...good,
              'id_token': appleToken(nonce: 'cd' * 32),
            });
            second = await relayForward(good).then<Object>(
              (Answer a) => a.status,
              onError: (Object _) => 'closed',
            );
          }),
        );
        expect(second, anyOf(HttpStatus.notFound, 'closed'));
        expect(
          error,
          isA<AppleWebFailure>().having(
            (AppleWebFailure f) => f.reason,
            'reason',
            AppleWebFailureReason.nonceMismatch,
          ),
        );
      },
    );

    test('of two deliveries at once, one is taken', () async {
      final List<Object> outcomes = <Object>[];
      await _run(_flow(), (Uri url) async {
        final AppleAnswer answer = appleAnswer(url);
        outcomes.addAll(
          await Future.wait(<Future<Object>>[
            for (int i = 0; i < 4; i++)
              relayForward(answer).then<Object>(
                (Answer a) => a.status,
                onError: (Object _) => 'closed',
              ),
          ]),
        );
      });
      expect(outcomes.where((Object o) => o == HttpStatus.ok), hasLength(1));
      expect(
        outcomes.where((Object o) => o != HttpStatus.ok),
        everyElement(anyOf(HttpStatus.notFound, 'closed')),
      );
    });

    test(
      'two deliveries whose bodies come late: the second gets a 404 once the first is taken',
      () async {
        late String first;
        late String second;
        final Completer<void> release = Completer<void>();
        // The first answer is held in map until the second has its page.
        final AppleWebResult result = await _run(
          _flow().map((AppleWebResult r) async {
            await release.future;
            return r;
          }),
          (Uri url) async {
            final AppleAnswer answer = appleAnswer(url);
            final List<String> parts = answer['state']!.split('.');
            final Uri target = Uri.parse(
              'http://127.0.0.1:${parts[0]}/${parts[1]}',
            );
            final String body = Uri(
              queryParameters: <String, String>{
                'state': parts[2],
                'id_token': answer['id_token']!,
              },
            ).query;
            // Both requests are dispatched before either body arrives.
            final _RawPost a = await _RawPost.open(target, body);
            final _RawPost b = await _RawPost.open(target, body);
            await Future<void>.delayed(const Duration(milliseconds: 100));
            a.sendBody();
            await Future<void>.delayed(const Duration(milliseconds: 100));
            b.sendBody();
            second = await b.response();
            release.complete();
            first = await a.response();
          },
        );
        expect(result.idToken, isNotEmpty);
        expect(first, startsWith('HTTP/1.1 200'));
        expect(second, startsWith('HTTP/1.1 404'));
      },
    );

    test('a flow runs once', () async {
      final AppleWebFlow flow = _flow();
      await _run(flow, (Uri url) => relayForward(appleAnswer(url)));
      final Object error = await _errorOf(
        _run(flow, (Uri url) async => fail('a second run showed $url')),
      );
      expect(error, isA<StateError>());
    });

    test('also after a run that sent a browser to Apple and then timed '
        'out', () async {
      final AppleWebFlow flow = _flow();
      expect(
        await _errorOf(
          _run(flow, (Uri url) async {}, timeout: const Duration(seconds: 1)),
        ),
        isA<SecureFlowTimeout>(),
      );
      expect(
        await _errorOf(
          _run(flow, (Uri url) async => fail('a second run showed $url')),
        ),
        isA<StateError>(),
      );
    });

    test('a run that gave nothing away does not use the flow up: a presenter '
        'that fails, a launch address nobody fetched', () async {
      final AppleWebFlow flow = _flow();
      expect(
        await _errorOf(
          CallbackPresenter(
            (Uri url) => throw StateError('no browser'),
          ).run(flow),
        ),
        isA<StateError>().having(
          (StateError e) => e.message,
          'message',
          'no browser',
        ),
      );
      expect(
        await _errorOf(
          CallbackPresenter(
            (Uri url) {},
          ).run(flow, timeout: const Duration(milliseconds: 200)),
        ),
        isA<SecureFlowTimeout>(),
      );
      final AppleWebResult result = await _run(
        flow,
        (Uri url) => relayForward(appleAnswer(url)),
      );
      expect(result.idToken, isNotEmpty);
      expect(
        await _errorOf(
          _run(flow, (Uri url) async => fail('a second run showed $url')),
        ),
        isA<StateError>(),
      );
    });
  });

  group('what the listener refuses without ending the wait', () {
    test(
      'another origin, an opaque origin, http, a wrong state or host, a path or a secret that '
      'only starts right',
      () async {
        final List<int> statuses = <int>[];
        final List<String?> refusals = <String?>[];
        void note(Answer a) {
          statuses.add(a.status);
          refusals.add(a.headers.value('x-secure-flow-refusal'));
        }

        final AppleWebResult result = await _run(_flow(), (Uri url) async {
          final AppleAnswer answer = appleAnswer(url);
          for (final String origin in <String>[
            'https://evil.example',
            'null',
            'http://apple-relay.example.com',
            'https://apple-relay.example.com:8443',
            'https://example.com',
            'https://sub.apple-relay.example.com',
          ]) {
            note(await relayForward(answer, origin: origin));
          }
          final Match match = RegExp(
            r'^(\d+)\.([^.]+)\.([^.]+)$',
          ).firstMatch(answer['state']!)!;
          final Uri target = Uri.parse(
            'http://127.0.0.1:${match[1]}/${match[2]}',
          );
          note(
            await postForm(target, <String, String>{
              'state': 'x' * 43,
              'id_token': answer['id_token']!,
            }, origin: relayOrigin),
          );
          // A path or a secret that only starts with the right one.
          note(
            await postForm(
              target.replace(path: '${target.path}x'),
              <String, String>{
                'state': match[3]!,
                'id_token': answer['id_token']!,
              },
              origin: relayOrigin,
            ),
          );
          note(
            await postForm(target, <String, String>{
              'state': '${match[3]!}x',
              'id_token': answer['id_token']!,
            }, origin: relayOrigin),
          );
          note(
            await postForm(
              target,
              <String, String>{
                'state': match[3]!,
                'id_token': answer['id_token']!,
              },
              origin: relayOrigin,
              hostHeader: 'localhost:${match[1]}',
            ),
          );
          note(await send('GET', target));
          note(
            await postForm(
              target,
              <String, String>{
                'state': match[3]!,
                'id_token': answer['id_token']!,
              },
              origin: relayOrigin,
              contentType: 'text/plain',
            ),
          );
          // The relay's origin, written in capitals, is the same origin.
          await relayForward(answer, origin: 'https://Apple-Relay.Example.com');
        });
        expect(statuses, <int>[
          400,
          400,
          400,
          400,
          400,
          400,
          400,
          404,
          400,
          400,
          400,
          400,
        ]);
        // Which check refused each: never a value of the request or of the run.
        expect(refusals, <String?>[
          'origin',
          'origin',
          'origin',
          'origin',
          'origin',
          'origin',
          'state',
          null,
          'state',
          'host',
          // A GET without the state: refused before the flow is asked for a page.
          'state',
          'content-type',
        ]);
        expect(result.idToken, isNotEmpty);
      },
    );

    test('no Origin header is taken (the state binds it)', () async {
      final AppleWebResult result = await _run(_flow(), (Uri url) async {
        final AppleAnswer answer = appleAnswer(url);
        final Match match = RegExp(
          r'^(\d+)\.([^.]+)\.([^.]+)$',
        ).firstMatch(answer['state']!)!;
        await postForm(
          Uri.parse('http://127.0.0.1:${match[1]}/${match[2]}'),
          <String, String>{'state': match[3]!, 'id_token': answer['id_token']!},
        );
      });
      expect(result.idToken, isNotEmpty);
    });
  });

  group('the answer', () {
    Future<Object> failureFor(Map<String, String> Function(Uri url) fields) =>
        _errorOf(
          _run(_flow(), (Uri url) async {
            await relayForward(fields(url));
          }),
        );

    test('the person\'s cancel is a SecureFlowCancelled', () async {
      final Object error = await failureFor(
        (Uri url) => <String, String>{
          'state': url.queryParameters['state']!,
          'error': 'user_cancelled_authorize',
        },
      );
      expect(error, isA<SecureFlowCancelled>());
    });

    test('another error is refused, with a short code only', () async {
      final Object error = await failureFor(
        (Uri url) => <String, String>{
          'state': url.queryParameters['state']!,
          'error': 'invalid_request',
        },
      );
      expect(
        error,
        isA<AppleWebFailure>()
            .having(
              (AppleWebFailure f) => f.reason,
              'reason',
              AppleWebFailureReason.refused,
            )
            .having(
              (AppleWebFailure f) => f.serverCode,
              'serverCode',
              'invalid_request',
            ),
      );
      final Object long = await failureFor(
        (Uri url) => <String, String>{
          'state': url.queryParameters['state']!,
          'error': '<script>${'x' * 100}',
        },
      );
      expect((long as AppleWebFailure).serverCode, isNull);
      expect(long.message, isNot(contains('script')));
    });

    for (final ({String name, String token, AppleWebFailureReason reason}) c
        in <({String name, String token, AppleWebFailureReason reason})>[
          (
            name: 'not a JWT',
            token: 'abc',
            reason: AppleWebFailureReason.response,
          ),
          (
            name: 'another issuer',
            token: appleToken(iss: 'https://evil.example'),
            reason: AppleWebFailureReason.claims,
          ),
          (
            name: 'another audience',
            token: appleToken(aud: 'com.example.other'),
            reason: AppleWebFailureReason.claims,
          ),
          (
            name: 'an audience list',
            token: appleToken(aud: <String>[servicesId]),
            reason: AppleWebFailureReason.claims,
          ),
          (
            name: 'expired beyond the skew',
            token: appleToken(expiresIn: const Duration(seconds: -120)),
            reason: AppleWebFailureReason.claims,
          ),
          (
            name: 'no exp',
            token: _tokenWithExp(null),
            reason: AppleWebFailureReason.claims,
          ),
          (
            name: 'an exp that is a string',
            token: _tokenWithExp('99999999999'),
            reason: AppleWebFailureReason.claims,
          ),
          (
            name: 'no nonce',
            token: appleToken(omitNonce: true),
            reason: AppleWebFailureReason.nonceMismatch,
          ),
          (
            name: 'another nonce',
            token: appleToken(nonce: 'cd' * 32),
            reason: AppleWebFailureReason.nonceMismatch,
          ),
          (
            name: 'the raw nonce instead of its hash',
            token: appleToken(nonce: 'raw-nonce'),
            reason: AppleWebFailureReason.nonceMismatch,
          ),
        ]) {
      test('an ID token with ${c.name} is refused', () async {
        final Object error = await failureFor(
          (Uri url) => <String, String>{
            'state': url.queryParameters['state']!,
            'id_token': c.token,
          },
        );
        expect(
          error,
          isA<AppleWebFailure>().having(
            (AppleWebFailure f) => f.reason,
            'reason',
            c.reason,
          ),
        );
        expect(error.toString(), isNot(contains(c.token)));
        expect(error.toString(), isNot(contains(hashedNonce)));
      });
    }

    test('an error next to a good ID token wins: no result', () async {
      final Object error = await failureFor(
        (Uri url) => <String, String>{...appleAnswer(url), 'error': 'nope'},
      );
      expect(
        error,
        isA<AppleWebFailure>().having(
          (AppleWebFailure f) => f.reason,
          'reason',
          AppleWebFailureReason.refused,
        ),
      );
    });

    test('a huge exp does not overflow into the past', () async {
      // 2^62 seconds: exp * 1000 would wrap on the VM; compared in seconds it is in the future.
      final AppleWebResult result = await _run(_flow(), (Uri url) async {
        await relayForward(<String, String>{
          ...appleAnswer(url),
          'id_token': appleToken(exp: 4611686018427387904),
        });
      });
      expect(result.idToken, isNotEmpty);
    });

    test('an ID token that expired within the skew is taken', () async {
      final AppleWebResult result = await _run(_flow(), (Uri url) async {
        await relayForward(<String, String>{
          ...appleAnswer(url),
          'id_token': appleToken(expiresIn: const Duration(seconds: -20)),
        });
      });
      expect(result.idToken, isNotEmpty);
    });
  });

  group('construction', () {
    test('AppleRelay refuses what Apple cannot redirect to', () {
      for (final String url in <String>[
        'http://apple-relay.example.com/r',
        'https://127.0.0.1/r',
        'https://[::1]/r',
        'https://localhost/r',
        'https://relay.localhost/r',
        'https://intranet/r',
        'https://user@apple-relay.example.com/r',
        'https://apple-relay.example.com/r?x=1',
        'https://apple-relay.example.com/r#f',
        'apple-relay.example.com/r',
        // Not ASCII: the browser's Origin would be the xn-- form and never match.
        'https://b\u00fccher.example/r',
        // An underscore where no registered domain has one.
        'https://apple_relay.com/r',
        'https://relay.apple_relay.com/r',
        'https://relay.example.c_m/r',
        'https://relay.example_.com/r',
      ]) {
        expect(
          () => AppleRelay(servicesId: servicesId, returnUrl: Uri.parse(url)),
          throwsArgumentError,
          reason: url,
        );
      }
      for (final String id in <String>[
        '',
        ' com.x',
        'com.x\n',
        'com/x',
        '-x',
      ]) {
        expect(
          () => AppleRelay(servicesId: id, returnUrl: returnUrl),
          throwsArgumentError,
          reason: id,
        );
      }
      expect(relay.origin, relayOrigin);
      // In a subdomain a real host can have an underscore.
      expect(
        AppleRelay(
          servicesId: servicesId,
          returnUrl: Uri.parse('https://my_app.a_b.pages.example/r'),
        ).origin,
        'https://my_app.a_b.pages.example',
      );
    });

    test(
      'AppleWebFlow refuses a nonce that is not a hex SHA-256, and other scopes',
      () {
        for (final String nonce in <String>[
          '',
          'AB' * 32,
          'ab' * 31,
          'zz' * 32,
          'raw',
        ]) {
          expect(
            () => AppleWebFlow(relay: relay, hashedNonce: nonce),
            throwsArgumentError,
            reason: nonce,
          );
        }
        expect(
          () => AppleWebFlow(
            relay: relay,
            hashedNonce: hashedNonce,
            scopes: const <String>['openid'],
          ),
          throwsArgumentError,
        );
      },
    );

    test('toString leaves out the state, the path and the nonce', () {
      final AppleWebFlow flow = _flow();
      final String text = flow.toString();
      expect(text, isNot(contains(flow.state)));
      expect(text, isNot(contains(flow.answer.path!.substring(1))));
      expect(text, isNot(contains(hashedNonce)));
    });

    test('the system browser and the console only', () {
      expect(_flow().presenterKinds, <SecurePresenterKind>[
        SecurePresenterKind.systemBrowser,
        SecurePresenterKind.console,
      ]);
      expect(
        () => CallbackPresenter(
          (Uri _) {},
          kind: SecurePresenterKind.embeddedWebView,
        ).run(_flow()),
        throwsA(isA<SecureFlowRefused>()),
      );
    });
  });

  group('SecureAnswer.crossOriginForm', () {
    test('keeps the origin as Uri.origin', () {
      expect(
        SecureAnswer.crossOriginForm(
          allowedOrigin: Uri.parse('https://Relay.Example.com:443/'),
        ).allowedOrigin,
        'https://relay.example.com',
      );
      expect(
        SecureAnswer.crossOriginForm(
          allowedOrigin: Uri.parse('https://relay.example.com:8443'),
        ).allowedOrigin,
        'https://relay.example.com:8443',
      );
      expect(const SecureAnswer.form().allowedOrigin, isNull);
    });

    test('refuses anything that is not an https origin', () {
      for (final String origin in <String>[
        'null',
        '',
        'http://relay.example.com',
        'ftp://relay.example.com',
        'file:///etc',
        'https://relay.example.com/path',
        'https://relay.example.com?q',
        'https://relay.example.com#f',
        'https://user@relay.example.com',
        'relay.example.com',
        'https://',
      ]) {
        expect(
          () => SecureAnswer.crossOriginForm(allowedOrigin: Uri.parse(origin)),
          throwsArgumentError,
          reason: origin,
        );
      }
    });
  });
}

/// A form POST whose headers go out at once and whose body comes when [sendBody] is called.
final class _RawPost {
  _RawPost._(this._socket, this._body);

  final Socket _socket;
  final String _body;

  static Future<_RawPost> open(Uri url, String body) async {
    final Socket socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      url.port,
    );
    socket.write(
      'POST ${url.path} HTTP/1.1\r\n'
      'Host: ${url.host}:${url.port}\r\n'
      'Origin: $relayOrigin\r\n'
      'Content-Type: application/x-www-form-urlencoded\r\n'
      'Content-Length: ${body.length}\r\n'
      'Connection: close\r\n\r\n',
    );
    await socket.flush();
    return _RawPost._(socket, body);
  }

  void sendBody() => _socket.write(_body);

  Future<String> response() async {
    await _socket.flush();
    final String text = await utf8.decoder.bind(_socket).join();
    await _socket.close();
    return text;
  }
}
