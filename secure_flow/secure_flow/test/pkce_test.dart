// PKCE (RFC 7636, S256): the SHA-256 it carries (FIPS 180-4 vectors), the challenge of RFC 7636's
// appendix B, the verifier rules, and what OAuthFlow adds to the authorization URL and returns on
// the redirect. No server: these run on the VM and on the web.

import 'dart:convert';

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
      () {
        final OAuthFlow flow = _flow(
          extra: <String, Object>{
            'prompt': <String>['consent', 'login'],
          },
        );
        final Uri url = flow.start(_session());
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
      () {
        final OAuthFlow flow = _flow();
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
        // One pair per flow: the URL of a second start carries the same challenge.
        expect(flow.start(_session()), url);
      },
    );

    test('two flows get different pairs', () {
      expect(
        _flow().start(_session()).queryParameters['code_challenge'],
        isNot(_flow().start(_session()).queryParameters['code_challenge']),
      );
    });

    test('without pkce, nothing is added and there is no verifier', () {
      final OAuthFlow flow = _flow(pkce: false);
      final Uri url = flow.start(_session());
      expect(url.queryParameters, isNot(contains('code_challenge')));
      expect(url.queryParameters, isNot(contains('code_challenge_method')));
      expect(
        flow.parse(<String, String>{'code': 'c'}, _session()).codeVerifier,
        isNull,
      );
    });

    test('a URL that already sets code_challenge or its method is refused', () {
      for (final String key in <String>[
        'code_challenge',
        'code_challenge_method',
      ]) {
        expect(
          () => _flow(extra: <String, Object>{key: 'x'}).start(_session()),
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
    });
  });
}
