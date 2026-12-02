// Sign in with Apple: without a relay nothing is shown; with a fake relay and a fake Apple the ID
// token and the raw nonce reach signInWithIdp; a fake native sheet wins when there is one; the
// generic loopback provider refuses apple.com.

@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:secure_flow/src/loopback_settings.dart';
import 'package:test/test.dart' hide test;

import 'at_once.dart';
import 'harness.dart';
import 'launch.dart';

const String _servicesId = 'com.example.app.web';
const String _relayOrigin = 'https://apple-relay.example.com';
final AppleRelay _relay = AppleRelay(
  servicesId: _servicesId,
  returnUrl: Uri.parse('$_relayOrigin/apple'),
);

String _sha256Hex(String value) =>
    sha256.convert(utf8.encode(value)).toString();

String _b64(Object json) =>
    base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');

/// An unsigned Apple ID token (neither the client nor the fake backend checks signatures).
String _appleToken({required Object? nonce, Object? aud = _servicesId}) {
  final int now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  return '${_b64(<String, String>{'alg': 'RS256', 'kid': 'k'})}.'
      '${_b64(<String, Object?>{'iss': 'https://appleid.apple.com', 'aud': aud, 'sub': 'apple-user', 'exp': now + 600, 'nonce': nonce})}.c2ln';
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
  return '${_b64('RS256')}.${parts[1]}.${parts[2]}';
}

/// A browser that plays Apple and the relay: reads the authorization URL and posts [fields] (by
/// default a good ID token and a code) to the loopback listener with the relay's Origin.
CallbackPresenter _browser({
  Map<String, String> Function(Uri url)? fields,
  List<Uri>? opened,
}) => CallbackPresenter((Uri shown) async {
  final Uri url = await followLaunch(shown);
  opened?.add(url);
  final List<String> state = url.queryParameters['state']!.split('.');
  final Map<String, String> body =
      fields?.call(url) ??
      <String, String>{
        'id_token': _appleToken(nonce: url.queryParameters['nonce']),
        'code': 'apple-code',
      };
  final HttpClient client = HttpClient();
  try {
    final HttpClientRequest request = await client.postUrl(
      Uri.parse('http://127.0.0.1:${state[0]}/${state[1]}'),
    );
    request.headers
      ..contentType = ContentType('application', 'x-www-form-urlencoded')
      ..set('origin', _relayOrigin);
    request.write(
      Uri(queryParameters: <String, String>{'state': state[2], ...body}).query,
    );
    await (await request.close()).drain<void>();
  } finally {
    client.close(force: true);
  }
});

/// A native sheet: a provider app for apple.com that returns [idToken] for each request.
final class _FakeSheet implements ProviderAppPresenter {
  _FakeSheet(this.idToken);

  final String Function(OAuthAppRequest request) idToken;
  final List<OAuthAppRequest> requests = <OAuthAppRequest>[];

  @override
  SecurePresenterKind get kind => SecurePresenterKind.providerApp;

  @override
  bool canSignIn(String providerId) => providerId == 'apple.com';

  @override
  Future<OAuthResult> signIn(OAuthAppRequest request) async {
    requests.add(request);
    return OAuthTokens(idToken: idToken(request));
  }
}

TypeMatcher<FirebaseAuthException> _authError(String code) =>
    isA<FirebaseAuthException>().having(
      (FirebaseAuthException e) => e.code,
      'code',
      code,
    );

/// Linux with a display and a terminal: a system browser and a console are on offer.
const SecureEnvironment _desktop = SecureEnvironment(
  operatingSystem: 'linux',
  variables: <String, String>{'DISPLAY': ':0'},
  hasTerminal: true,
);

void main() {
  group('without a relay', () {
    test(
      'canSignInWithApple is false on a desktop with a browser and a terminal',
      () {
        expect(canSignInWithApple(environment: _desktop), isFalse);
        expect(
          canSignInWithApple(presenter: CallbackPresenter((Uri _) {})),
          isFalse,
        );
        expect(
          canSignInWithApple(relay: _relay, environment: _desktop),
          isTrue,
        );
        expect(
          canSignInWithApple(
            relay: _relay,
            presenter: CallbackPresenter(
              (Uri _) {},
              kind: SecurePresenterKind.embeddedWebView,
            ),
          ),
          isFalse,
        );
        expect(
          canSignInWithApple(
            relay: _relay,
            environment: const SecureEnvironment(operatingSystem: 'linux'),
          ),
          isFalse,
        );
        expect(canSignInWithApple(presenter: _FakeSheet((_) => 'x')), isTrue);
      },
    );

    test(
      'every entry point fails with operation-not-supported before anything is shown',
      () async {
        final FakeBackend backend = FakeBackend();
        final FirebaseUserAuth auth = backend.create();
        addTearDown(auth.dispose);
        final List<Uri> opened = <Uri>[];
        final CallbackPresenter browser = _browser(opened: opened);
        await expectLater(
          authorizeWithApple(presenter: browser),
          throwsA(_authError('operation-not-supported-in-this-environment')),
        );
        await expectLater(
          authorizeWithApple(environment: _desktop),
          throwsA(
            _authError('operation-not-supported-in-this-environment').having(
              (FirebaseAuthException e) => e.message,
              'message',
              contains('AppleRelay'),
            ),
          ),
        );
        await expectLater(
          auth.signInWithApple(presenter: browser),
          throwsA(_authError('operation-not-supported-in-this-environment')),
        );
        await expectLater(
          auth.signInWithApple(environment: _desktop),
          throwsA(_authError('operation-not-supported-in-this-environment')),
        );
        await auth.signInAnonymously();
        backend.requests.clear();
        await expectLater(
          auth.linkWithApple(presenter: browser),
          throwsA(_authError('operation-not-supported-in-this-environment')),
        );
        await expectLater(
          auth.reauthenticateWithApple(environment: _desktop),
          throwsA(_authError('operation-not-supported-in-this-environment')),
        );
        expect(opened, isEmpty);
        expect(backend.methods, isEmpty);
      },
    );

    test('link and reauthenticate need a user first', () async {
      final FakeBackend backend = FakeBackend();
      final FirebaseUserAuth auth = backend.create();
      addTearDown(auth.dispose);
      final List<Uri> opened = <Uri>[];
      await expectLater(
        auth.linkWithApple(
          relay: _relay,
          presenter: _browser(opened: opened),
        ),
        throwsA(_authError('null-user')),
      );
      await expectLater(
        auth.reauthenticateWithApple(
          relay: _relay,
          presenter: _browser(opened: opened),
        ),
        throwsA(_authError('null-user')),
      );
      expect(opened, isEmpty);
    });
  });

  group('through a relay', () {
    test(
      'linkWithApple is refused where the account of a connection cannot be checked; '
      'signInWithApple goes on',
      () async {
        Future<PeerOwner> unknown(String _, int _, int _) async =>
            PeerOwner.unknown;
        final FakeBackend backend = FakeBackend();
        final FirebaseUserAuth auth = backend.create();
        addTearDown(auth.dispose);
        await auth.signInAnonymously();
        final List<Uri> opened = <Uri>[];
        final Object error = await LoopbackSettings(peerOwner: unknown)
            .run(
              () => auth.linkWithApple(
                relay: _relay,
                presenter: _browser(opened: opened),
              ),
            )
            .then<Object>((_) => fail('linked'), onError: (Object e) => e);
        expect(
          error,
          _authError('operation-not-supported-in-this-environment').having(
            (FirebaseAuthException e) => e.message,
            'message',
            contains('Linking through the browser is refused'),
          ),
        );
        expect(
          (error as FirebaseAuthException).cause,
          isA<SecureFlowRefused>().having(
            (SecureFlowRefused e) => e.accountCheckUnavailable,
            'accountCheckUnavailable',
            isTrue,
          ),
        );
        expect(opened, isEmpty);

        // The same for a link in two steps, when it asks for the check.
        await expectLater(
          LoopbackSettings(peerOwner: unknown).run(
            () => authorizeWithApple(
              relay: _relay,
              presenter: _browser(opened: opened),
              requireAccountCheck: true,
            ),
          ),
          throwsA(
            _authError('operation-not-supported-in-this-environment').having(
              (FirebaseAuthException e) => e.message,
              'message',
              contains('Linking through the browser is refused'),
            ),
          ),
        );
        expect(opened, isEmpty);

        backend.on(
          'accounts:signInWithIdp',
          (Map<String, Object?> body) => jsonResponse(<String, Object?>{
            'providerId': 'apple.com',
            ...backend.tokensFor('apple-user', provider: 'apple.com'),
          }),
        );
        final UserCredential result =
            await LoopbackSettings(
              peerOwner: unknown,
              launchGrace: const Duration(milliseconds: 300),
            ).run(
              () => auth.signInWithApple(
                relay: _relay,
                presenter: _browser(opened: opened),
              ),
            );
        expect(result.user!.uid, 'apple-user');
        expect(opened, hasLength(1));
      },
    );

    test(
      'linkWithApple runs where the check works; the native sheet needs no check',
      () async {
        Future<PeerOwner> own(String _, int _, int _) async => PeerOwner.own;
        Future<PeerOwner> unknown(String _, int _, int _) async =>
            PeerOwner.unknown;
        for (final bool sheet in <bool>[false, true]) {
          final FakeBackend backend = FakeBackend();
          final FirebaseUserAuth auth = backend.create();
          addTearDown(auth.dispose);
          final AuthUser anonymous = (await auth.signInAnonymously()).user!;
          backend.on(
            'accounts:signInWithIdp',
            (Map<String, Object?> body) => jsonResponse(<String, Object?>{
              'providerId': 'apple.com',
              ...backend.tokensFor(anonymous.uid, provider: 'apple.com'),
            }),
          );
          final UserCredential result =
              await LoopbackSettings(peerOwner: sheet ? unknown : own).run(
                () => sheet
                    ? auth.linkWithApple(
                        presenter: _FakeSheet(
                          (OAuthAppRequest r) =>
                              _appleToken(nonce: r.hashedNonce),
                        ),
                      )
                    : auth.linkWithApple(relay: _relay, presenter: _browser()),
              );
          expect(result.user!.uid, anonymous.uid, reason: 'sheet: $sheet');
        }
      },
    );

    test('each call makes its own raw nonce', () async {
      final Set<String> nonces = <String>{};
      for (int i = 0; i < 3; i++) {
        final AppleSignInResult result = await authorizeWithApple(
          relay: _relay,
          presenter: _browser(),
        );
        nonces.add(result.rawNonce);
      }
      expect(nonces, hasLength(3));
    });

    test('linkWithApple sends the ID token of the signed-in user', () async {
      final FakeBackend backend = FakeBackend();
      final FirebaseUserAuth auth = backend.create();
      addTearDown(auth.dispose);
      final AuthUser user = (await auth.signInAnonymously()).user!;
      Map<String, Object?>? sent;
      backend.on('accounts:signInWithIdp', (Map<String, Object?> body) {
        sent = body;
        return jsonResponse(<String, Object?>{
          'providerId': 'apple.com',
          ...backend.tokensFor(user.uid, provider: 'apple.com'),
        });
      });
      await auth.linkWithApple(
        presenter: _FakeSheet(
          (OAuthAppRequest r) => _appleToken(nonce: r.hashedNonce),
        ),
      );
      expect(sent!['idToken'], isNotNull);
    });

    test('reauthenticateWithApple refuses another account', () async {
      for (final bool same in <bool>[true, false]) {
        final FakeBackend backend = FakeBackend();
        final FirebaseUserAuth auth = backend.create();
        addTearDown(auth.dispose);
        final AuthUser user = (await auth.signInAnonymously()).user!;
        backend.on(
          'accounts:signInWithIdp',
          (Map<String, Object?> _) => jsonResponse(<String, Object?>{
            'providerId': 'apple.com',
            ...backend.tokensFor(
              same ? user.uid : 'someone-else',
              provider: 'apple.com',
            ),
          }),
        );
        final Future<UserCredential> result = auth.reauthenticateWithApple(
          presenter: _FakeSheet(
            (OAuthAppRequest r) => _appleToken(nonce: r.hashedNonce),
          ),
        );
        if (same) {
          expect((await result).user!.uid, user.uid);
        } else {
          await expectLater(result, throwsA(_authError('user-mismatch')));
        }
        expect(auth.currentUser!.uid, user.uid);
      }
    });

    test(
      'the ID token and the raw nonce go to signInWithIdp; the token holds its hash',
      () async {
        final FakeBackend backend = FakeBackend();
        final FirebaseUserAuth auth = backend.create();
        addTearDown(auth.dispose);
        Map<String, String>? post;
        backend.on('accounts:signInWithIdp', (Map<String, Object?> body) {
          post = Uri.splitQueryString(body['postBody']! as String);
          return jsonResponse(<String, Object?>{
            'providerId': 'apple.com',
            'isNewUser': true,
            ...backend.tokensFor('apple-user', provider: 'apple.com'),
          });
        });
        final List<Uri> opened = <Uri>[];
        final UserCredential result = await auth.signInWithApple(
          relay: _relay,
          presenter: _browser(opened: opened),
        );
        expect(result.user!.uid, 'apple-user');
        final Uri url = opened.single;
        expect(url.host, 'appleid.apple.com');
        expect(url.queryParameters['client_id'], _servicesId);
        expect(post!['providerId'], 'apple.com');
        expect(post!['id_token'], startsWith('eyJ'));
        expect(_sha256Hex(post!['nonce']!), url.queryParameters['nonce']);
        expect(url.toString(), isNot(contains(post!['nonce']!)));
      },
    );

    test(
      'authorizeWithApple returns the code and the relay\'s return URL',
      () async {
        final AppleSignInResult result = await authorizeWithApple(
          relay: _relay,
          presenter: _browser(
            fields: (Uri url) => <String, String>{
              'id_token': _appleToken(nonce: url.queryParameters['nonce']),
              'code': 'apple-code',
              'user': jsonEncode(<String, Object?>{
                'name': <String, String>{'firstName': 'Ada', 'lastName': 'L'},
              }),
            },
          ),
        );
        expect(result.authorizationCode, 'apple-code');
        expect(result.redirectUri, _relay.returnUrl);
        expect(result.user?.firstName, 'Ada');
        expect(result.credential.appleFullPersonName?.givenName, 'Ada');
        expect(result.credential.providerId, 'apple.com');
        expect(result.providerAppTokens, isNull);
        expect(result.toString(), isNot(contains('apple-code')));
        expect(result.toString(), isNot(contains(result.idToken)));
        expect(result.toString(), isNot(contains(result.rawNonce)));
      },
    );

    for (final ({
          String name,
          Map<String, String> Function(Uri) fields,
          String code,
        })
        c
        in <
          ({String name, Map<String, String> Function(Uri) fields, String code})
        >[
          (
            name: 'the person cancels',
            fields: (Uri _) => <String, String>{
              'error': 'user_cancelled_authorize',
            },
            code: 'user-cancelled',
          ),
          (
            name: 'another Apple error',
            fields: (Uri _) => <String, String>{'error': 'invalid_request'},
            code: 'invalid-oauth-response',
          ),
          (
            name: 'a token of another nonce',
            fields: (Uri _) => <String, String>{
              'id_token': _appleToken(nonce: 'cd' * 32),
            },
            code: 'missing-or-invalid-nonce',
          ),
          (
            name: 'a token for another audience',
            fields: (Uri url) => <String, String>{
              'id_token': _appleToken(
                nonce: url.queryParameters['nonce'],
                aud: 'com.example.other',
              ),
            },
            code: 'invalid-oauth-response',
          ),
          (
            name: 'no token',
            fields: (Uri _) => <String, String>{'code': 'c'},
            code: 'invalid-oauth-response',
          ),
        ]) {
      test('${c.name}: ${c.code}, and nothing goes to Firebase', () async {
        final FakeBackend backend = FakeBackend();
        final FirebaseUserAuth auth = backend.create();
        addTearDown(auth.dispose);
        await expectLater(
          auth.signInWithApple(
            relay: _relay,
            presenter: _browser(fields: c.fields),
          ),
          throwsA(_authError(c.code)),
        );
        expect(backend.methods, isEmpty);
      });
    }

    test(
      'a scope Apple does not know is an argument-error, before anything is shown',
      () async {
        final List<Uri> opened = <Uri>[];
        await expectLater(
          authorizeWithApple(
            relay: _relay,
            scopes: const <String>['openid'],
            presenter: _browser(opened: opened),
          ),
          throwsA(_authError('argument-error')),
        );
        expect(opened, isEmpty);
      },
    );
  });

  group('the native sheet', () {
    test(
      'wins over the relay, and needs none; the raw nonce goes to Firebase',
      () async {
        final FakeBackend backend = FakeBackend();
        final FirebaseUserAuth auth = backend.create();
        addTearDown(auth.dispose);
        Map<String, String>? post;
        backend.on('accounts:signInWithIdp', (Map<String, Object?> body) {
          post = Uri.splitQueryString(body['postBody']! as String);
          return jsonResponse(<String, Object?>{
            'providerId': 'apple.com',
            ...backend.tokensFor('apple-user', provider: 'apple.com'),
          });
        });
        final _FakeSheet sheet = _FakeSheet(
          (OAuthAppRequest r) => _appleToken(nonce: r.hashedNonce),
        );
        final List<Uri> opened = <Uri>[];
        for (final AppleRelay? relay in <AppleRelay?>[null, _relay]) {
          await auth.signInWithApple(
            relay: relay,
            environment: SecureEnvironment(
              operatingSystem: 'macos',
              registered: <SecurePresenter>[
                sheet,
                _browser(opened: opened),
              ],
            ),
          );
          final OAuthAppRequest request = sheet.requests.last;
          expect(request.providerId, 'apple.com');
          expect(request.hashedNonce, _sha256Hex(request.rawNonce!));
          expect(post!['nonce'], request.rawNonce);
        }
        expect(opened, isEmpty);
      },
    );

    test('a token without the nonce: missing-or-invalid-nonce', () async {
      await expectLater(
        authorizeWithApple(
          presenter: _FakeSheet((_) => _appleToken(nonce: null)),
        ),
        throwsA(_authError('missing-or-invalid-nonce')),
      );
    });

    // The presenter of secure_flow_flutter checks the claim itself; another provider app for
    // apple.com may not, so this layer must refuse a token minted for another sign-in.
    test('a token with the nonce of another sign-in: '
        'missing-or-invalid-nonce', () async {
      await expectLater(
        authorizeWithApple(
          presenter: _FakeSheet((_) => _appleToken(nonce: 'cd' * 32)),
        ),
        throwsA(_authError('missing-or-invalid-nonce')),
      );
    });

    // The nonce is the right one in both: only the strict reading of
    // package:secure_flow/crypto.dart refuses them.
    test('a token that cannot be read (padded base64, or a header that is no '
        'JSON object) is refused although it carries the nonce', () async {
      for (final String Function(String token) spoil
          in <String Function(String)>[_padded, _withStringHeader]) {
        await expectLater(
          authorizeWithApple(
            presenter: _FakeSheet(
              (OAuthAppRequest r) => spoil(_appleToken(nonce: r.hashedNonce)),
            ),
          ),
          throwsA(_authError('missing-or-invalid-nonce')),
        );
      }
    });

    test(
      'a token whose nonce is not a string: missing-or-invalid-nonce',
      () async {
        await expectLater(
          authorizeWithApple(
            presenter: _FakeSheet((_) => _appleToken(nonce: 42)),
          ),
          throwsA(_authError('missing-or-invalid-nonce')),
        );
      },
    );

    test(
      'the tokens of the sheet are in the result, for AppleOAuthTokens.details',
      () async {
        final AppleSignInResult result = await authorizeWithApple(
          presenter: _FakeSheet(
            (OAuthAppRequest r) => _appleToken(nonce: r.hashedNonce),
          ),
        );
        expect(result.providerAppTokens, isNotNull);
        expect(result.authorizationCode, isNull);
        expect(result.redirectUri, isNull);
      },
    );
  });

  test('discover refuses apple.com before it fetches anything', () async {
    int requests = 0;
    final http.Client client = MockClient((http.Request _) async {
      requests++;
      return http.Response('{}', 200);
    });
    await expectLater(
      OAuthLoopbackProvider.discover(
        issuer: Uri.parse('https://appleid.apple.com'),
        providerId: 'apple.com',
        clientId: _servicesId,
        httpClient: client,
      ),
      throwsArgumentError,
    );
    expect(requests, 0);
  });

  test('a generic OAuthLoopbackProvider refuses apple.com', () {
    expect(
      () => OAuthLoopbackProvider(
        providerId: 'apple.com',
        authorizationEndpoint: Uri.parse(
          'https://appleid.apple.com/auth/authorize',
        ),
        tokenEndpoint: Uri.parse('https://appleid.apple.com/auth/token'),
        clientId: _servicesId,
      ),
      throwsA(
        isA<ArgumentError>().having(
          (ArgumentError e) => e.message,
          'message',
          contains('signInWithApple'),
        ),
      ),
    );
    expect(
      () => OAuthLoopbackProvider.oidc(
        providerId: 'apple.com',
        authorizationEndpoint: Uri.parse(
          'https://appleid.apple.com/auth/authorize',
        ),
        tokenEndpoint: Uri.parse('https://appleid.apple.com/auth/token'),
        clientId: _servicesId,
        exchangeCode: (_) => <String, Object?>{},
      ),
      throwsArgumentError,
    );
  });
}
