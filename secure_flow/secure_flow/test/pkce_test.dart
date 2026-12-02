// PKCE (RFC 7636, S256): the SHA-256 it carries (FIPS 180-4 vectors), the challenge of RFC 7636's
// appendix B, the verifier rules, and what OAuthFlow adds to the authorization URL and returns on
// the redirect. No server: these run on the VM and on the web.

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
import 'package:secure_flow/secure_flow.dart';
import 'package:secure_flow/src/pkce.dart' show sha256Bytes;
import 'package:test/test.dart';

String _hex(List<int> bytes) =>
    bytes.map((int b) => b.toRadixString(16).padLeft(2, '0')).join();

SecureFlowSession _session() => SecureFlowSession(
  host: SecureFlowHost.loopbackIPv4,
  port: 4321,
  path: '/',
  state: 'st4te',
);

OAuthFlow _flow({
  bool pkce = true,
  Map<String, Object> extra = const <String, Object>{},
}) => OAuthFlow.authorization(
  providerId: 'oidc.fake',
  authorizationUrl: (String redirectUri) =>
      Uri.https('idp.example', '/authorize', <String, Object>{
        'redirect_uri': redirectUri,
        'scope': 'openid email',
        ...extra,
      }),
  state: 'client-state',
  pkce: pkce,
);

/// A flow with `pkce` whose authorization URL has exactly [query] as its query.
OAuthFlow _flowWithQuery(String query) => OAuthFlow.authorization(
  providerId: 'oidc.fake',
  authorizationUrl: (String redirectUri) =>
      Uri.parse('https://idp.example/authorize?$query'),
  state: 'client-state',
  pkce: true,
);

/// The flow of one run of [flow], as [SecureFlow.run] makes it before the server starts.
Future<OAuthFlow> _prepared(OAuthFlow flow) async =>
    await flow.prepare(cancel: Completer<void>().future) as OAuthFlow;

/// The URL of one run of [flow].
Future<Uri> _startOf(OAuthFlow flow) async =>
    (await _prepared(flow)).start(_session());

final RegExp _base64UrlNoPadding = RegExp(r'^[A-Za-z0-9_-]+$');

void main() {
  group('SHA-256', () {
    test('the FIPS 180-4 examples', () {
      expect(
        _hex(sha256Bytes(const <int>[])),
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      );
      expect(
        _hex(sha256Bytes(ascii.encode('abc'))),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
      expect(
        _hex(
          sha256Bytes(
            ascii.encode(
              'abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq',
            ),
          ),
        ),
        '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1',
      );
      expect(
        _hex(sha256Bytes(List<int>.filled(1000000, 0x61))),
        'cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0',
      );
    });

    test('messages around the 55, 56 and 64 byte padding edges', () {
      // Lengths where the length field spills into a second block.
      for (final int length in <int>[55, 56, 63, 64, 65, 119, 120]) {
        final List<int> message = List<int>.filled(length, 0xff);
        expect(sha256Bytes(message), hasLength(32), reason: 'length $length');
      }
      expect(
        _hex(sha256Bytes(List<int>.filled(64, 0x61))),
        'ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb',
      );
    });
  });

  group('Pkce', () {
    test('the S256 challenge of RFC 7636 appendix B', () {
      expect(
        Pkce.challengeOf('dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk'),
        'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM',
      );
      expect(Pkce.method, 'S256');
    });

    test(
      'generate: a 43-character base64url verifier, its challenge, new each time',
      () {
        final Set<String> seen = <String>{};
        for (int i = 0; i < 200; i++) {
          final Pkce pkce = Pkce.generate();
          expect(pkce.verifier, hasLength(43));
          expect(pkce.verifier, matches(_base64UrlNoPadding));
          expect(pkce.challenge, hasLength(43));
          expect(pkce.challenge, matches(_base64UrlNoPadding));
          expect(pkce.challenge, Pkce.challengeOf(pkce.verifier));
          expect(seen.add(pkce.verifier), isTrue);
        }
      },
    );

    test('the SHA-256 is that of package:crypto for every length 0 to 300', () {
      final Random random = Random(20261129);
      for (int length = 0; length <= 300; length++) {
        final List<int> message = List<int>.generate(
          length,
          (_) => random.nextInt(256),
        );
        expect(
          _hex(sha256Bytes(message)),
          _hex(crypto.sha256.convert(message).bytes),
          reason: 'length $length',
        );
      }
    });

    test('a verifier is 32 bytes, and every byte value turns up', () {
      final Set<int> values = <int>{};
      final List<int> ones = List<int>.filled(8, 0);
      for (int i = 0; i < 4000; i++) {
        final List<int> bytes = base64Url.decode(
          base64Url.normalize(Pkce.generate().verifier),
        );
        expect(bytes, hasLength(32));
        values.addAll(bytes);
        for (final int byte in bytes) {
          for (int bit = 0; bit < 8; bit++) {
            ones[bit] += (byte >> bit) & 1;
          }
        }
      }
      expect(values, hasLength(256));
      // Each bit is set in about half of the 128,000 bytes (64,000; five sigma is under 900).
      for (int bit = 0; bit < 8; bit++) {
        expect(ones[bit], inInclusiveRange(62000, 66000), reason: 'bit $bit');
      }
    });

    test('toString shows the challenge, never the verifier', () {
      final Pkce pkce = Pkce.generate();
      expect(pkce.toString(), contains(pkce.challenge));
      expect(pkce.toString(), isNot(contains(pkce.verifier)));
    });

    test(
      'challengeOf refuses a verifier RFC 7636 does not allow, without repeating it',
      () {
        final String short = 'a' * 42;
        final String long = 'a' * 129;
        const String badChar = 'abcdefghijklmnopqrstuvwxyzabcdefghijklmnopq+';
        for (final String verifier in <String>[short, long, badChar, '']) {
          expect(
            () => Pkce.challengeOf(verifier),
            throwsA(
              isA<ArgumentError>().having(
                (ArgumentError e) => e.toString(),
                'text',
                verifier.isEmpty ? anything : isNot(contains(verifier)),
              ),
            ),
          );
        }
        expect(Pkce.challengeOf('a' * 43), hasLength(43));
        expect(Pkce.challengeOf('~' * 128), hasLength(43));
      },
    );
  });

  group('OAuthFlow with pkce', () {
    test(
      'the URL gains code_challenge and S256 and keeps the caller\'s parameters',
      () async {
        final Uri url = await _startOf(
          _flow(
            extra: <String, Object>{
              'prompt': <String>['consent', 'login'],
            },
          ),
        );
        final Map<String, List<String>> query = url.queryParametersAll;
        expect(query['code_challenge_method'], <String>['S256']);
        expect(query['code_challenge']!.single, hasLength(43));
        expect(query['redirect_uri'], <String>['http://127.0.0.1:4321']);
        expect(query['scope'], <String>['openid email']);
        expect(query['prompt'], <String>['consent', 'login']);
        expect(url.host, 'idp.example');
        expect(url.path, '/authorize');
      },
    );

    test(
      'the redirect returns the verifier whose challenge was in the URL; the URL and toString '
      'never show the verifier',
      () async {
        final OAuthFlow flow = await _prepared(_flow());
        final Uri url = flow.start(_session());
        final OAuthRedirect redirect = flow.parse(<String, String>{
          'code': 'the-code',
        }, _session());
        final String verifier = redirect.codeVerifier!;
        expect(verifier, hasLength(43));
        expect(
          url.queryParameters['code_challenge'],
          Pkce.challengeOf(verifier),
        );
        expect(url.toString(), isNot(contains(verifier)));
        expect(redirect.toString(), isNot(contains(verifier)));
        expect(redirect.toString(), contains('pkce: true'));
        expect(flow.toString(), isNot(contains(verifier)));
        // Within one run the pair is fixed: a second start shows the same URL.
        expect(flow.start(_session()), url);
        // An error redirect carries it too.
        expect(
          flow.parse(<String, String>{
            'error': 'access_denied',
          }, _session()).codeVerifier,
          verifier,
        );
      },
    );

    test('the pair is made for the run, not with the object, and a flow is prepared '
        'once', () async {
      final OAuthFlow first = _flow();
      final OAuthFlow second = _flow();
      final OAuthFlow firstRun = await _prepared(first);
      final OAuthFlow secondRun = await _prepared(second);
      // The flow that was made holds no pair, also after its run was prepared.
      expect(firstRun, isNot(same(first)));
      expect(() => first.start(_session()), throwsStateError);
      String challengeOf(OAuthFlow run) =>
          run.start(_session()).queryParameters['code_challenge']!;
      String verifierOf(OAuthFlow run) =>
          run.parse(<String, String>{'code': 'c'}, _session()).codeVerifier!;
      expect(challengeOf(firstRun), isNot(challengeOf(secondRun)));
      expect(verifierOf(firstRun), isNot(verifierOf(secondRun)));
      expect(Pkce.challengeOf(verifierOf(firstRun)), challengeOf(firstRun));
      expect(Pkce.challengeOf(verifierOf(secondRun)), challengeOf(secondRun));
      // A second run of the same object is refused: its state is fixed (see launch_test.dart).
      await expectLater(_prepared(first), throwsStateError);
    });

    test('a flow that was not prepared for a run has no pair to use', () {
      final OAuthFlow flow = _flow();
      expect(() => flow.start(_session()), throwsStateError);
      expect(
        () => flow.parse(<String, String>{'code': 'c'}, _session()),
        throwsStateError,
      );
    });

    test('two flows get different pairs', () async {
      expect(
        (await _startOf(_flow())).queryParameters['code_challenge'],
        isNot((await _startOf(_flow())).queryParameters['code_challenge']),
      );
    });

    test('without pkce, nothing is added and there is no verifier', () async {
      final OAuthFlow flow = _flow(pkce: false);
      // Nothing to prepare: the flow runs as it is.
      expect(await flow.prepare(cancel: Completer<void>().future), same(flow));
      final Uri url = flow.start(_session());
      expect(url.queryParameters, isNot(contains('code_challenge')));
      expect(url.queryParameters, isNot(contains('code_challenge_method')));
      expect(
        flow.parse(<String, String>{'code': 'c'}, _session()).codeVerifier,
        isNull,
      );
    });

    test(
      'the challenge is added at the end; the caller\'s query is sent as written',
      () async {
        for (final String query in <String>[
          'r=1&r=2&x=3&r=4',
          'login_hint=&flag',
          'q=a%20b+c',
          'a=1;b=2',
          // Escapes that are not UTF-8 pass, as they do without pkce.
          'n=caf%E9&m=%FF',
          'k=%2B',
        ]) {
          final Uri url = await _startOf(_flowWithQuery(query));
          expect(
            url.query,
            matches(
              RegExp(
                '^${RegExp.escape(query)}'
                r'&code_challenge=[A-Za-z0-9_-]{43}&code_challenge_method=S256$',
              ),
            ),
            reason: query,
          );
        }
        final Uri bare = (await _prepared(
          OAuthFlow.authorization(
            providerId: 'oidc.fake',
            authorizationUrl: (String redirectUri) =>
                Uri.parse('https://idp.example/authorize#part'),
            state: 'client-state',
            pkce: true,
          ),
        )).start(_session());
        expect(bare.query, startsWith('code_challenge='));
        expect(bare.fragment, 'part');
      },
    );

    test(
      'a URL that already sets code_challenge or its method is refused',
      () async {
        for (final String key in <String>[
          'code_challenge',
          'code_challenge_method',
        ]) {
          final OAuthFlow flow = await _prepared(
            _flow(extra: <String, Object>{key: 'x'}),
          );
          expect(
            () => flow.start(_session()),
            throwsA(
              isA<ArgumentError>().having(
                (ArgumentError e) => e.name,
                'name',
                'authorizationUrl',
              ),
            ),
            reason: key,
          );
        }
        // Without pkce the caller's own PKCE parameters pass through untouched.
        final Uri own = _flow(
          pkce: false,
          extra: <String, Object>{'code_challenge': 'mine'},
        ).start(_session());
        expect(own.queryParameters['code_challenge'], 'mine');
      },
    );

    test(
      'the refusal covers other letter cases, escaped names and names without a value, '
      'and shows neither the URL nor the state',
      () async {
        for (final String query in <String>[
          'state=SECRET-STATE-1234&Code_Challenge=mine',
          'state=SECRET-STATE-1234&CODE_CHALLENGE_METHOD=plain',
          'state=SECRET-STATE-1234&code%5Fchallenge=mine',
          'state=SECRET-STATE-1234&code_challenge',
        ]) {
          final OAuthFlow flow = await _prepared(_flowWithQuery(query));
          expect(
            () => flow.start(_session()),
            throwsA(
              isA<ArgumentError>().having(
                (ArgumentError e) => e.toString(),
                'text',
                allOf(
                  isNot(contains('SECRET-STATE-1234')),
                  isNot(contains('idp.example')),
                ),
              ),
            ),
            reason: query,
          );
        }
        // A name that only contains one of the two is the caller's own parameter.
        final Uri url = await _startOf(_flowWithQuery('my_code_challenge=1'));
        expect(url.queryParametersAll['code_challenge'], hasLength(1));
      },
    );

    test('toString of a discovery flow never shows the verifier', () async {
      final Uri issuer = Uri.parse('https://idp.example');
      final OAuthFlow flow = await _prepared(
        OAuthFlow.discovery(
          providerId: 'oidc.fake',
          issuer: issuer,
          authorizationUrl: (OidcConfiguration configuration, String uri) =>
              configuration.authorizationEndpoint,
          state: 'client-state',
          discovery: OidcDiscovery(
            httpGet:
                (
                  Uri url,
                  Map<String, String> headers,
                  Future<void> abort,
                ) async => OidcHttpResponse(
                  statusCode: 200,
                  headers: const <String, String>{},
                  body: Stream<List<int>>.value(
                    utf8.encode(
                      jsonEncode(<String, Object>{
                        'issuer': '$issuer',
                        'authorization_endpoint': '$issuer/authorize',
                        'token_endpoint': '$issuer/token',
                        'jwks_uri': '$issuer/keys',
                      }),
                    ),
                  ),
                ),
          ),
          pkce: true,
        ),
      );
      final String verifier = flow.parse(<String, String>{
        'code': 'c',
      }, _session()).codeVerifier!;
      expect(flow.toString(), contains('issuer'));
      expect(flow.toString(), isNot(contains(verifier)));
    });
  });
}
