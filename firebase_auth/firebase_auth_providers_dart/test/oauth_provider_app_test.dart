// The OAuth sign-in through a provider app (a fake ProviderAppPresenter that returns the
// provider's tokens itself, as Facebook's SDK or Google Credential Manager would), against the
// fake backend: no loopback server and no code exchange.

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:secure_flow/secure_flow.dart'
    show ProviderAppException, ProviderAppExceptionKind;
import 'package:test/test.dart';

import 'harness.dart';

/// A provider app for [providers] that returns [result] for each request.
final class _FakeProviderApp implements ProviderAppPresenter {
  _FakeProviderApp(this.providers, this.result);

  final Set<String> providers;
  final OAuthResult Function(OAuthAppRequest request) result;
  final List<OAuthAppRequest> requests = <OAuthAppRequest>[];

  @override
  SecurePresenterKind get kind => SecurePresenterKind.providerApp;

  @override
  bool canSignIn(String providerId) => providers.contains(providerId);

  @override
  Future<OAuthResult> signIn(OAuthAppRequest request) async {
    requests.add(request);
    return result(request);
  }
}

/// An unsigned JWT with [claims] (the fake backend, like this client, does not check signatures).
String _jwt(Map<String, Object?> claims) {
  String part(Object value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  return '${part(<String, String>{'alg': 'none'})}.${part(claims)}.sig';
}

/// [token] with its payload padded with `=`, as base64 (not base64url of a JWT) writes it. The
/// claims are the same ones; a `pad` claim makes the length need padding.
String _padded(String token) {
  final List<String> parts = token.split('.');
  final Map<String, Object?> claims =
      jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))))
          as Map<String, Object?>;
  for (int i = 0; ; i++) {
    final String payload = base64Url.encode(
      utf8.encode(jsonEncode(<String, Object?>{...claims, 'pad': 'x' * i})),
    );
    if (payload.endsWith('=')) {
      return '${parts[0]}.$payload.${parts[2]}';
    }
  }
}

/// [token] with a header that is JSON but not an object.
String _withStringHeader(String token) {
  final List<String> parts = token.split('.');
  return '${base64Url.encode(utf8.encode(jsonEncode('RS256'))).replaceAll('=', '')}.${parts[1]}.${parts[2]}';
}

String _sha256Hex(String value) =>
    sha256.convert(utf8.encode(value)).toString();

OAuthLoopbackProvider _oidc() => OAuthLoopbackProvider.oidc(
  providerId: 'oidc.fake',
  authorizationEndpoint: Uri.parse('https://idp.example/authorize'),
  tokenEndpoint: Uri.parse('https://idp.example/token'),
  clientId: 'client-1',
  clientSecret: 'secret',
);

TypeMatcher<FirebaseAuthException> _authError(String code) =>
    isA<FirebaseAuthException>().having(
      (FirebaseAuthException e) => e.code,
      'code',
      code,
    );

void main() {
  test(
    'tokens of a provider app go to signInWithIdp with the raw nonce; the ID token holds its hash',
    () async {
      final FakeBackend backend = FakeBackend();
      final FirebaseUserAuth auth = backend.create();
      addTearDown(auth.dispose);
      final _FakeProviderApp app = _FakeProviderApp(
        <String>{'oidc.fake'},
        (OAuthAppRequest request) => OAuthTokens(
          idToken: _jwt(<String, Object?>{
            'sub': 'idp-user',
            'nonce': request.hashedNonce,
          }),
          accessToken: 'app-access-token',
        ),
      );
      Map<String, String>? post;
      backend.on('accounts:signInWithIdp', (Map<String, Object?> body) {
        post = Uri.splitQueryString(body['postBody']! as String);
        return jsonResponse(<String, Object?>{
          'providerId': 'oidc.fake',
          'isNewUser': true,
          ...backend.tokensFor('idp-user', provider: 'oidc.fake'),
        });
      });

      // No presenter: the flow picks the provider app the environment offers, ahead of the
      // system browser.
      final UserCredential result = await auth.signInWithOAuthLoopback(
        _oidc(),
        environment: SecureEnvironment(
          operatingSystem: 'macos',
          registered: <SecurePresenter>[app],
        ),
      );

      expect(result.user!.uid, 'idp-user');
      final OAuthAppRequest request = app.requests.single;
      expect(request.providerId, 'oidc.fake');
      expect(request.scopes, <String>['openid', 'email', 'profile']);
      expect(request.rawNonce, hasLength(43));
      expect(request.hashedNonce, _sha256Hex(request.rawNonce!));
      expect(post!['providerId'], 'oidc.fake');
      expect(post!['id_token'], startsWith('eyJ'));
      expect(post!['access_token'], 'app-access-token');
      expect(post!['nonce'], request.rawNonce);
    },
  );

  test(
    'facebook(): the Limited Login ID token goes to signInWithIdp with the raw nonce',
    () async {
      final FakeBackend backend = FakeBackend();
      final FirebaseUserAuth auth = backend.create();
      addTearDown(auth.dispose);
      final _FakeProviderApp app = _FakeProviderApp(
        <String>{'facebook.com'},
        (OAuthAppRequest request) => OAuthTokens(
          idToken: _jwt(<String, Object?>{
            'iss': 'https://www.facebook.com',
            'sub': 'fb-user',
            'nonce': request.hashedNonce,
          }),
        ),
      );
      Map<String, String>? post;
      backend.on('accounts:signInWithIdp', (Map<String, Object?> body) {
        post = Uri.splitQueryString(body['postBody']! as String);
        return jsonResponse(<String, Object?>{
          'providerId': 'facebook.com',
          'isNewUser': true,
          ...backend.tokensFor('fb-user', provider: 'facebook.com'),
        });
      });

      final UserCredential result = await auth.signInWithOAuthLoopback(
        OAuthLoopbackProvider.facebook(clientId: '000000000000000'),
        presenter: app,
      );

      expect(result.user!.uid, 'fb-user');
      final OAuthAppRequest request = app.requests.single;
      expect(request.scopes, <String>['openid', 'public_profile', 'email']);
      expect(request.hashedNonce, _sha256Hex(request.rawNonce!));
      expect(post!['providerId'], 'facebook.com');
      expect(post!['id_token'], startsWith('eyJ'));
      expect(post!['nonce'], request.rawNonce);
      expect(post!.containsKey('access_token'), isFalse);
    },
  );

  test(
    'facebook(acceptAccessTokenOnly: true): the Android access token goes alone',
    () async {
      final FakeBackend backend = FakeBackend();
      final FirebaseUserAuth auth = backend.create();
      addTearDown(auth.dispose);
      Map<String, String>? post;
      backend.on('accounts:signInWithIdp', (Map<String, Object?> body) {
        post = Uri.splitQueryString(body['postBody']! as String);
        return jsonResponse(<String, Object?>{
          'providerId': 'facebook.com',
          ...backend.tokensFor('fb-user', provider: 'facebook.com'),
        });
      });
      await auth.signInWithOAuthLoopback(
        OAuthLoopbackProvider.facebook(
          clientId: '000000000000000',
          acceptAccessTokenOnly: true,
        ),
        presenter: _FakeProviderApp(<String>{
          'facebook.com',
        }, (_) => OAuthTokens(accessToken: 'fb-access-token')),
      );
      expect(post!['providerId'], 'facebook.com');
      expect(post!['access_token'], 'fb-access-token');
      expect(post!.containsKey('id_token'), isFalse);
      // The nonce belongs to an ID token: an access token alone goes without it.
      expect(post!.containsKey('nonce'), isFalse);
    },
  );

  test(
    'facebook() without acceptAccessTokenOnly refuses the Android access token',
    () async {
      final FakeBackend backend = FakeBackend();
      final FirebaseUserAuth auth = backend.create();
      addTearDown(auth.dispose);
      await expectLater(
        auth.signInWithOAuthLoopback(
          OAuthLoopbackProvider.facebook(clientId: '000000000000000'),
          presenter: _FakeProviderApp(<String>{
            'facebook.com',
          }, (_) => OAuthTokens(accessToken: 'fb-access-token')),
        ),
        throwsA(_authError('invalid-oauth-response')),
      );
      expect(backend.methods, isNot(contains('accounts:signInWithIdp')));
    },
  );

  test(
    'facebook(): a Limited Login ID token without the nonce of the request is refused',
    () async {
      final FakeBackend backend = FakeBackend();
      final FirebaseUserAuth auth = backend.create();
      addTearDown(auth.dispose);
      for (final Object? nonce in <Object?>[null, 'f' * 64]) {
        await expectLater(
          auth.signInWithOAuthLoopback(
            OAuthLoopbackProvider.facebook(clientId: '000000000000000'),
            presenter: _FakeProviderApp(<String>{'facebook.com'}, (_) {
              return OAuthTokens(
                idToken: _jwt(<String, Object?>{'sub': 'fb', 'nonce': ?nonce}),
              );
            }),
          ),
          throwsA(_authError('missing-or-invalid-nonce')),
        );
      }
      expect(backend.methods, isNot(contains('accounts:signInWithIdp')));
    },
  );

  test(
    'an ID token is refused when the raw nonce for Firebase is missing (fail closed)',
    () async {
      final FakeBackend backend = FakeBackend();
      final FirebaseUserAuth auth = backend.create();
      addTearDown(auth.dispose);
      // A provider that sends the nonce to Firebase but makes none: no raw nonce exists.
      final OAuthLoopbackProvider provider = OAuthLoopbackProvider(
        providerId: 'oidc.fake',
        authorizationEndpoint: Uri.parse('https://idp.example/authorize'),
        tokenEndpoint: Uri.parse('https://idp.example/token'),
        clientId: 'client-1',
        useNonce: false,
        sendNonceToFirebase: true,
      );
      final _FakeProviderApp app = _FakeProviderApp(<String>{
        'oidc.fake',
      }, (_) => OAuthTokens(idToken: _jwt(<String, Object?>{'sub': 'fb'})));
      await expectLater(
        auth.signInWithOAuthLoopback(provider, presenter: app),
        throwsA(_authError('missing-or-invalid-nonce')),
      );
      expect(app.requests.single.rawNonce, isNull);
      expect(backend.methods, isNot(contains('accounts:signInWithIdp')));
    },
  );

  group('a generic facebook.com provider needs exchangeCode', () {
    OAuthLoopbackProvider generic({
      String? clientSecret,
      OAuthCodeExchange? exchangeCode,
    }) => OAuthLoopbackProvider(
      providerId: 'facebook.com',
      authorizationEndpoint: Uri.parse('https://www.facebook.com/dialog/oauth'),
      tokenEndpoint: Uri.parse('https://graph.facebook.com/oauth/access_token'),
      clientId: '000000000000000',
      clientSecret: clientSecret,
      exchangeCode: exchangeCode,
    );

    Future<Map<String, Object?>> serverExchange(
      OAuthAuthorizationCode _,
    ) async => <String, Object?>{'access_token': 'from-the-server'};

    test('without exchangeCode it throws, with or without a client secret', () {
      for (final String? secret in <String?>[null, 'app-secret']) {
        expect(
          () => generic(clientSecret: secret),
          throwsA(
            isA<ArgumentError>()
                .having((ArgumentError e) => e.name, 'name', 'providerId')
                .having(
                  (ArgumentError e) => e.message.toString(),
                  'message',
                  allOf(
                    contains('OAuthLoopbackProvider.facebook()'),
                    contains('signInWithFacebookDevice'),
                    contains('exchangeCode'),
                  ),
                ),
          ),
          reason: 'clientSecret: $secret',
        );
      }
    });

    test(
      'with exchangeCode it is allowed, and copyWith keeps exchangeCode',
      () {
        final OAuthLoopbackProvider provider = generic(
          exchangeCode: serverExchange,
        );
        expect(provider.exchangeCode, isNotNull);
        final OAuthLoopbackProvider copy = provider.copyWith(
          scopes: <String>['public_profile'],
        );
        expect(copy.exchangeCode, same(provider.exchangeCode));
        expect(copy.scopes, <String>['public_profile']);
      },
    );

    test('the provider id is compared without regard to case', () {
      for (final String providerId in <String>[
        'Facebook.com',
        'FACEBOOK.COM',
      ]) {
        expect(
          () => OAuthLoopbackProvider(
            providerId: providerId,
            authorizationEndpoint: Uri.parse(
              'https://www.facebook.com/dialog/oauth',
            ),
            tokenEndpoint: Uri.parse(
              'https://graph.facebook.com/oauth/access_token',
            ),
            clientId: '000000000000000',
            clientSecret: 'app-secret',
          ),
          throwsA(
            isA<ArgumentError>().having(
              (ArgumentError e) => e.name,
              'name',
              'providerId',
            ),
          ),
          reason: providerId,
        );
      }
    });

    test('the check is on the whole provider id', () {
      // Another provider id needs no exchangeCode.
      expect(
        OAuthLoopbackProvider(
          providerId: 'oidc.facebook',
          authorizationEndpoint: Uri.parse('https://idp.example/authorize'),
          tokenEndpoint: Uri.parse('https://idp.example/token'),
          clientId: 'client-1',
        ).providerId,
        'oidc.facebook',
      );
    });

    test(
      'facebook() and its copies are allowed and stay provider-app only',
      () async {
        final OAuthLoopbackProvider provider = OAuthLoopbackProvider.facebook(
          clientId: '000000000000000',
        );
        final OAuthLoopbackProvider copy = provider.copyWith(
          customParameters: <String, String>{'auth_type': 'rerequest'},
        );
        expect(provider.exchangeCode, isNull);
        expect(copy.exchangeCode, isNull);
        expect(copy.providerId, 'facebook.com');

        // Still refused without a provider app: the mark survived the copy.
        final FakeBackend backend = FakeBackend();
        final FirebaseUserAuth auth = backend.create();
        addTearDown(auth.dispose);
        final List<Uri> opened = <Uri>[];
        await expectLater(
          auth.signInWithOAuthLoopback(
            copy,
            presenter: CallbackPresenter((Uri url) => opened.add(url)),
            timeout: const Duration(seconds: 5),
          ),
          throwsA(_authError('operation-not-allowed')),
        );
        expect(opened, isEmpty);
      },
    );
  });

  group('facebook() signs in through a provider app only', () {
    test(
      'no presenter and none registered: operation-not-allowed before anything is shown',
      () async {
        final FakeBackend backend = FakeBackend();
        final FirebaseUserAuth auth = backend.create();
        addTearDown(auth.dispose);
        // The environment offers a browser that only records: a regression must not open a real one.
        final List<Uri> opened = <Uri>[];
        await expectLater(
          auth.signInWithOAuthLoopback(
            OAuthLoopbackProvider.facebook(clientId: '000000000000000'),
            environment: SecureEnvironment(
              operatingSystem: 'macos',
              registered: <SecurePresenter>[
                CallbackPresenter((Uri url) => opened.add(url)),
              ],
            ),
            timeout: const Duration(seconds: 5),
          ),
          throwsA(_authError('operation-not-allowed')),
        );
        expect(opened, isEmpty);
        expect(backend.methods, isEmpty);
      },
    );

    test(
      'a browser presenter, or a provider app for another provider: refused, nothing opened',
      () async {
        final FakeBackend backend = FakeBackend();
        final FirebaseUserAuth auth = backend.create();
        addTearDown(auth.dispose);
        final List<Uri> opened = <Uri>[];
        final _FakeProviderApp other = _FakeProviderApp(<String>{
          'apple.com',
        }, (_) => OAuthTokens(accessToken: 'x'));
        for (final SecurePresenter presenter in <SecurePresenter>[
          CallbackPresenter((Uri url) => opened.add(url)),
          other,
        ]) {
          await expectLater(
            auth.signInWithOAuthLoopback(
              OAuthLoopbackProvider.facebook(clientId: '000000000000000'),
              presenter: presenter,
            ),
            throwsA(_authError('operation-not-allowed')),
          );
        }
        expect(opened, isEmpty);
        expect(other.requests, isEmpty);
        expect(backend.methods, isEmpty);
      },
    );

    test(
      'a provider app that returns a redirect: refused before any code exchange',
      () async {
        final FakeBackend backend = FakeBackend();
        final FirebaseUserAuth auth = backend.create();
        addTearDown(auth.dispose);
        final List<http.BaseRequest> sent = <http.BaseRequest>[];
        final MockClient exchange = MockClient((http.Request request) async {
          sent.add(request);
          throw StateError('No request may leave: ${request.url}');
        });
        // A ProviderAppPresenter may return an app redirect with the state of the request.
        final _FakeProviderApp app = _FakeProviderApp(
          <String>{'facebook.com'},
          (OAuthAppRequest request) => OAuthRedirect(
            parameters: <String, String>{
              'code': 'authorization-code',
              'state': request.state,
            },
            redirectUri: 'fb000000000000000://authorize',
          ),
        );
        await expectLater(
          auth.signInWithOAuthLoopback(
            OAuthLoopbackProvider.facebook(clientId: '000000000000000'),
            presenter: app,
            httpClient: exchange,
          ),
          throwsA(_authError('operation-not-allowed')),
        );
        expect(app.requests, hasLength(1));
        expect(sent, isEmpty);
        expect(backend.methods, isNot(contains('accounts:signInWithIdp')));
      },
    );

    test('copyWith keeps the refusal', () async {
      final FakeBackend backend = FakeBackend();
      final FirebaseUserAuth auth = backend.create();
      addTearDown(auth.dispose);
      final List<Uri> opened = <Uri>[];
      await expectLater(
        auth.signInWithOAuthLoopback(
          OAuthLoopbackProvider.facebook(
            clientId: '000000000000000',
          ).copyWith(scopes: <String>['public_profile']),
          presenter: CallbackPresenter((Uri url) => opened.add(url)),
        ),
        throwsA(_authError('operation-not-allowed')),
      );
      expect(opened, isEmpty);
    });

    test('a provider app registered in the environment is used', () async {
      final FakeBackend backend = FakeBackend();
      final FirebaseUserAuth auth = backend.create();
      addTearDown(auth.dispose);
      backend.on('accounts:signInWithIdp', (Map<String, Object?> body) {
        return jsonResponse(<String, Object?>{
          'providerId': 'facebook.com',
          ...backend.tokensFor('fb-user', provider: 'facebook.com'),
        });
      });
      final _FakeProviderApp app = _FakeProviderApp(
        <String>{'facebook.com'},
        (OAuthAppRequest request) => OAuthTokens(
          idToken: _jwt(<String, Object?>{
            'sub': 'fb-user',
            'nonce': request.hashedNonce,
          }),
        ),
      );
      final UserCredential result = await auth.signInWithOAuthLoopback(
        OAuthLoopbackProvider.facebook(clientId: '000000000000000'),
        environment: SecureEnvironment(
          operatingSystem: 'macos',
          registered: <SecurePresenter>[app],
        ),
      );
      expect(result.user!.uid, 'fb-user');
      expect(app.requests, hasLength(1));
    });
  });

  test(
    'an access token alone is refused unless the provider accepts it',
    () async {
      final FakeBackend backend = FakeBackend();
      final FirebaseUserAuth auth = backend.create();
      addTearDown(auth.dispose);
      await expectLater(
        auth.signInWithOAuthLoopback(
          _oidc(),
          presenter: _FakeProviderApp(<String>{
            'oidc.fake',
          }, (_) => OAuthTokens(accessToken: 'only-access')),
        ),
        throwsA(
          _authError('invalid-oauth-response').having(
            (FirebaseAuthException e) => e.message,
            'message',
            contains('acceptAccessTokenOnly'),
          ),
        ),
      );
      expect(backend.methods, isNot(contains('accounts:signInWithIdp')));
    },
  );

  test('with acceptAccessTokenOnly an access token alone is enough', () async {
    final FakeBackend backend = FakeBackend();
    final FirebaseUserAuth auth = backend.create();
    addTearDown(auth.dispose);
    backend.on('accounts:signInWithIdp', (Map<String, Object?> body) {
      final Map<String, String> post = Uri.splitQueryString(
        body['postBody']! as String,
      );
      expect(post['access_token'], 'only-access');
      expect(post.containsKey('id_token'), isFalse);
      return jsonResponse(<String, Object?>{
        'providerId': 'oidc.fake',
        ...backend.tokensFor('u2', provider: 'oidc.fake'),
      });
    });
    final UserCredential result = await auth.signInWithOAuthLoopback(
      OAuthLoopbackProvider(
        providerId: 'oidc.fake',
        authorizationEndpoint: Uri.parse('https://idp.example/authorize'),
        tokenEndpoint: Uri.parse('https://idp.example/token'),
        clientId: 'client-1',
        acceptAccessTokenOnly: true,
      ),
      presenter: _FakeProviderApp(<String>{
        'oidc.fake',
      }, (_) => OAuthTokens(accessToken: 'only-access')),
    );
    expect(result.user!.uid, 'u2');
  });

  test('acceptAccessTokenOnly survives copyWith', () {
    final OAuthLoopbackProvider provider = OAuthLoopbackProvider(
      providerId: 'oidc.fake',
      authorizationEndpoint: Uri.parse('https://idp.example/authorize'),
      tokenEndpoint: Uri.parse('https://idp.example/token'),
      clientId: 'client-1',
      acceptAccessTokenOnly: true,
    );
    expect(_oidc().acceptAccessTokenOnly, isFalse);
    expect(
      provider.copyWith(scopes: <String>['openid']).acceptAccessTokenOnly,
      isTrue,
    );
  });

  test(
    'an ID token without a nonce claim is refused when a nonce was sent, even with an access '
    'token',
    () async {
      final FakeBackend backend = FakeBackend();
      final FirebaseUserAuth auth = backend.create();
      addTearDown(auth.dispose);
      await expectLater(
        auth.signInWithOAuthLoopback(
          _oidc(),
          presenter: _FakeProviderApp(
            <String>{'oidc.fake'},
            (_) => OAuthTokens(
              idToken: _jwt(<String, Object?>{'sub': 'idp-user'}),
              accessToken: 'app-access-token',
            ),
          ),
        ),
        throwsA(_authError('missing-or-invalid-nonce')),
      );
      expect(backend.methods, isNot(contains('accounts:signInWithIdp')));
    },
  );

  test(
    'without a nonce (useNonce: false) an ID token without the claim passes',
    () async {
      final OAuthLoopbackResult result = await authorizeWithOAuthLoopback(
        OAuthLoopbackProvider(
          providerId: 'oidc.fake',
          authorizationEndpoint: Uri.parse('https://idp.example/authorize'),
          tokenEndpoint: Uri.parse('https://idp.example/token'),
          clientId: 'client-1',
          useNonce: false,
        ),
        presenter: _FakeProviderApp(<String>{'oidc.fake'}, (OAuthAppRequest r) {
          expect(r.hashedNonce, isNull);
          return OAuthTokens(idToken: _jwt(<String, Object?>{'sub': 'u'}));
        }),
      );
      expect(result.idToken, isNotNull);
      expect(result.rawNonce, isNull);
    },
  );

  test(
    "a provider app's failure is internal-error with its message, and a cancel is user-cancelled",
    () async {
      final FakeBackend backend = FakeBackend();
      final FirebaseUserAuth auth = backend.create();
      addTearDown(auth.dispose);
      const _AppFailure failure = _AppFailure();
      await expectLater(
        auth.signInWithOAuthLoopback(
          _oidc(),
          presenter: _FakeProviderApp(<String>{
            'oidc.fake',
          }, (_) => throw failure),
        ),
        throwsA(
          _authError('internal-error')
              .having(
                (FirebaseAuthException e) => e.message,
                'message',
                failure.message,
              )
              .having((FirebaseAuthException e) => e.cause, 'cause', failure),
        ),
      );
      await expectLater(
        auth.signInWithOAuthLoopback(
          _oidc(),
          presenter: _FakeProviderApp(<String>{
            'oidc.fake',
          }, (_) => throw const SecureFlowCancelled('The person cancelled.')),
        ),
        throwsA(
          _authError('user-cancelled').having(
            (FirebaseAuthException e) => e.message,
            'message',
            'The sign-in was cancelled.',
          ),
        ),
      );
      expect(backend.methods, isNot(contains('accounts:signInWithIdp')));
    },
  );

  test(
    "a provider app's failure maps by its kind: nonce, request, other",
    () async {
      final FakeBackend backend = FakeBackend();
      final FirebaseUserAuth auth = backend.create();
      addTearDown(auth.dispose);
      final Map<ProviderAppException, String> expected =
          <ProviderAppException, String>{
            const _AppFailure(ProviderAppExceptionKind.nonceMismatch):
                'missing-or-invalid-nonce',
            const _AppFailure(ProviderAppExceptionKind.invalidRequest):
                'argument-error',
            const _AppFailure(ProviderAppExceptionKind.other): 'internal-error',
            const _AppFailure(): 'internal-error',
          };
      for (final MapEntry<ProviderAppException, String> entry
          in expected.entries) {
        await expectLater(
          auth.signInWithOAuthLoopback(
            _oidc(),
            presenter: _FakeProviderApp(<String>{
              'oidc.fake',
            }, (_) => throw entry.key),
          ),
          throwsA(
            _authError(entry.value)
                .having(
                  (FirebaseAuthException e) => e.cause,
                  'cause',
                  same(entry.key),
                )
                .having(
                  (FirebaseAuthException e) => e.message,
                  'message',
                  entry.key.message,
                ),
          ),
          reason: entry.key.kind.name,
        );
      }
      expect(const _AppFailure().kind, ProviderAppExceptionKind.other);
      expect(backend.methods, isNot(contains('accounts:signInWithIdp')));
    },
  );

  test(
    'an ID token with another nonce is refused by the client before Firebase is called',
    () async {
      final FakeBackend backend = FakeBackend();
      final FirebaseUserAuth auth = backend.create();
      addTearDown(auth.dispose);
      await expectLater(
        auth.signInWithOAuthLoopback(
          _oidc(),
          presenter: _FakeProviderApp(
            <String>{'oidc.fake'},
            (_) => OAuthTokens(
              idToken: _jwt(<String, Object?>{'nonce': 'replayed'}),
            ),
          ),
        ),
        throwsA(_authError('missing-or-invalid-nonce')),
      );
      expect(backend.methods, isNot(contains('accounts:signInWithIdp')));
    },
  );

  // The nonce is the right one in both: only the strict reading of
  // package:secure_flow/crypto.dart refuses them.
  test('an ID token of a provider app that cannot be read (padded base64, or '
      'a header that is no JSON object) is refused although it carries the '
      'nonce', () async {
    for (final String Function(String token) spoil in <String Function(String)>[
      _padded,
      _withStringHeader,
    ]) {
      await expectLater(
        authorizeWithOAuthLoopback(
          OAuthLoopbackProvider.google(clientId: 'id', clientSecret: 'secret'),
          presenter: _FakeProviderApp(
            <String>{'google.com'},
            (OAuthAppRequest r) => OAuthTokens(
              idToken: spoil(_jwt(<String, Object?>{'nonce': r.hashedNonce})),
            ),
          ),
        ),
        throwsA(_authError('missing-or-invalid-nonce')),
      );
    }
  });

  test(
    'authorizeWithOAuthLoopback returns the tokens and a Google credential without the nonce',
    () async {
      final OAuthLoopbackResult result = await authorizeWithOAuthLoopback(
        OAuthLoopbackProvider.google(clientId: 'id', clientSecret: 'secret'),
        presenter: _FakeProviderApp(
          <String>{'google.com'},
          (OAuthAppRequest r) => OAuthTokens(
            idToken: _jwt(<String, Object?>{'nonce': r.hashedNonce}),
          ),
        ),
      );
      expect(result.credential.providerId, 'google.com');
      expect(result.idToken, isNotNull);
      expect(result.refreshToken, isNull);
      expect(result.rawNonce, isNotNull);
    },
  );

  test(
    'a provider app for another provider is refused, not replaced by the browser',
    () async {
      await expectLater(
        authorizeWithOAuthLoopback(
          _oidc(),
          presenter: _FakeProviderApp(<String>{
            'facebook.com',
          }, (_) => OAuthTokens(idToken: 'x')),
        ),
        throwsA(
          _authError('argument-error').having(
            (FirebaseAuthException e) => e.cause,
            'cause',
            isA<SecureFlowRefused>(),
          ),
        ),
      );
    },
  );

  test(
    'a web view is refused: argument-error with the SecureFlowRefused as the cause',
    () async {
      await expectLater(
        authorizeWithOAuthLoopback(
          _oidc(),
          presenter: CallbackPresenter(
            (Uri url) => fail('a web view must not be shown $url'),
            kind: SecurePresenterKind.embeddedWebView,
          ),
        ),
        throwsA(
          _authError('argument-error').having(
            (FirebaseAuthException e) => e.cause,
            'cause',
            isA<SecureFlowRefused>(),
          ),
        ),
      );
    },
  );

  test(
    'no presenter in the environment (Android): operation-not-supported-in-this-environment with the '
    'SecureFlowNoPresenter as the cause',
    () async {
      final FakeBackend backend = FakeBackend();
      final FirebaseUserAuth auth = backend.create();
      addTearDown(auth.dispose);
      await expectLater(
        auth.signInWithOAuthLoopback(
          _oidc(),
          environment: const SecureEnvironment(operatingSystem: 'android'),
        ),
        throwsA(
          _authError('operation-not-supported-in-this-environment')
              .having(
                (FirebaseAuthException e) => e.cause,
                'cause',
                isA<SecureFlowNoPresenter>(),
              )
              .having(
                (FirebaseAuthException e) =>
                    e.message == (e.cause! as SecureFlowNoPresenter).message,
                'message is the cause\'s',
                isTrue,
              ),
        ),
      );
    },
  );
}

final class _AppFailure extends ProviderAppException {
  const _AppFailure([this._kind]);

  final ProviderAppExceptionKind? _kind;

  @override
  String get providerId => 'oidc.fake';

  @override
  String get message => 'The provider reported a failure.';

  /// The default of the base class unless a kind is given.
  @override
  ProviderAppExceptionKind get kind => _kind ?? super.kind;
}
