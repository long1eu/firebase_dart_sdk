// The OAuth sign-in through a provider app (a fake ProviderAppPresenter that returns the
// provider's tokens itself, as Facebook's SDK or Google Credential Manager would), against the
// fake backend: no loopback server and no code exchange.

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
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
