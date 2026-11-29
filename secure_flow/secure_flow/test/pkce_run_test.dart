// OAuthFlow with pkce through the loopback server: what a console presenter prints (the URL with
// the challenge, never the verifier) and what the run returns; and a provider app, which never sees
// the challenge, so its redirect has no verifier.

@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:secure_flow/secure_flow.dart';
import 'package:test/test.dart';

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
    'a console run prints the challenge, never the verifier, and returns the verifier',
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
      final Uri shown = Uri.parse(printed.toString().trim());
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
      expect(result.parameters, <String, String>{'code': 'the-code'});
    },
  );

  test('a flow run again makes a new pair: the redirect of the first run, taken by the second, '
      'comes with a verifier its code was not issued for', () async {
    final ServerSocket probe = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final int port = probe.port;
    await probe.close();
    final OAuthFlow flow = OAuthFlow.authorization(
      providerId: 'oidc.fake',
      authorizationUrl: (String redirectUri) => Uri.https(
        'idp.example',
        '/authorize',
        <String, String>{'redirect_uri': redirectUri, 'state': 'the-state'},
      ),
      state: 'the-state',
      port: port,
      pkce: true,
    );
    final List<Uri> shown = <Uri>[];
    // Run 1: the URL is shown, and the run times out before the person is done.
    await expectLater(
      flow.run(
        presenter: CallbackPresenter(shown.add),
        timeout: const Duration(milliseconds: 200),
      ),
      throwsA(isA<SecureFlowTimeout>()),
    );
    // Run 2 of the same flow object, on the same fixed port.
    final Future<OAuthResult> second = flow.run(
      presenter: CallbackPresenter(shown.add),
      timeout: const Duration(seconds: 10),
    );
    while (shown.length < 2) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    final String firstChallenge = shown[0].queryParameters['code_challenge']!;
    final String secondChallenge = shown[1].queryParameters['code_challenge']!;
    expect(secondChallenge, isNot(firstChallenge));
    // The redirect the provider sends for run 1: its code is bound to run 1's challenge.
    final Answer answer = await send(
      'GET',
      Uri.parse(shown[0].queryParameters['redirect_uri']!).replace(
        path: '/',
        queryParameters: <String, String>{
          'code': 'code-of-run-1',
          'state': 'the-state',
        },
      ),
    );
    expect(answer.status, 200);
    final OAuthRedirect result = await second as OAuthRedirect;
    final String challengeOfResult = Pkce.challengeOf(result.codeVerifier!);
    // The provider compares this with the challenge of run 1 and refuses the exchange.
    expect(challengeOfResult, secondChallenge);
    expect(challengeOfResult, isNot(firstChallenge));
  });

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
