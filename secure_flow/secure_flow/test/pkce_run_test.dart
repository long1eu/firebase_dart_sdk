// OAuthFlow with pkce through the loopback server: what a console presenter prints (the URL with
// the challenge, never the verifier) and what the run returns; and a provider app, which never sees
// the challenge, so its redirect has no verifier.

@TestOn('vm')
library;

import 'dart:async';

import 'package:secure_flow/secure_flow.dart';
import 'package:test/test.dart' hide test;

import 'at_once.dart';
import 'browser.dart';

/// A provider app that answers with a redirect (as an app returning a code would), even with a
/// verifier of its own, which the flow must not pass on.
final class _RedirectApp implements ProviderAppPresenter {
  @override
  SecurePresenterKind get kind => SecurePresenterKind.providerApp;

  @override
  bool canSignIn(String providerId) => true;

  @override
  Future<OAuthResult> signIn(OAuthAppRequest request) async => OAuthRedirect(
    parameters: <String, String>{'code': 'app-code', 'state': request.state},
    redirectUri: 'com.example.app:/oauth',
    codeVerifier: 'not-ours-not-ours-not-ours-not-ours-not-ours',
  );
}

OAuthFlow _flow() => OAuthFlow.authorization(
  providerId: 'oidc.fake',
  authorizationUrl: (String redirectUri) => Uri.https(
    'idp.example',
    '/authorize',
    <String, String>{'redirect_uri': redirectUri, 'state': 'the-state'},
  ),
  state: 'the-state',
  pkce: true,
);

void main() {
  test(
    'a console run sends the challenge, never prints the verifier, and returns the verifier',
    () async {
      final StringBuffer printed = StringBuffer();
      final Future<OAuthResult> run = _flow().run(
        presenter: ConsolePresenter(
          sink: printed,
          input: const Stream<String>.empty(),
        ),
        timeout: const Duration(seconds: 10),
      );
      while (printed.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final Uri shown = await launch(Uri.parse(printed.toString().trim()));
      final Uri redirect = Uri.parse(shown.queryParameters['redirect_uri']!);
      await send(
        'GET',
        redirect.replace(
          path: '/',
          queryParameters: <String, String>{
            'code': 'the-code',
            'state': 'the-state',
          },
        ),
      );
      final OAuthRedirect result = await run as OAuthRedirect;
      final String verifier = result.codeVerifier!;
      expect(shown.queryParameters['code_challenge_method'], 'S256');
      expect(
        shown.queryParameters['code_challenge'],
        Pkce.challengeOf(verifier),
      );
      expect(printed.toString(), isNot(contains(verifier)));
      // The terminal shows the launch address only, not even the challenge.
      expect(
        printed.toString(),
        isNot(contains(shown.queryParameters['code_challenge']!)),
      );
      expect(result.parameters, <String, String>{'code': 'the-code'});
    },
  );

  test(
    'a provider app\'s redirect has no verifier, even with pkce and one of its own',
    () async {
      final OAuthResult result = await _flow().run(
        presenter: _RedirectApp(),
        timeout: const Duration(seconds: 10),
      );
      final OAuthRedirect redirect = result as OAuthRedirect;
      expect(redirect.codeVerifier, isNull);
      expect(redirect.parameters, <String, String>{'code': 'app-code'});
    },
  );
}
