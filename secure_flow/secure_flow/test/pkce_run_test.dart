// OAuthFlow with pkce through the loopback server: what a console presenter prints (the URL with
// the challenge, never the verifier) and what the run returns; and a provider app, which never sees
// the challenge, so its redirect has no verifier.

@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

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
    'a flow object runs once, and nothing of its run is good in the next: a new flow on the '
    'same port has a pair, a state and a launch address of its own, and the redirect of the '
    'first run is refused',
    () async {
      final ServerSocket probe = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final int port = probe.port;
      await probe.close();
      OAuthFlow flow(String state) => OAuthFlow.authorization(
        providerId: 'oidc.fake',
        authorizationUrl: (String redirectUri) => Uri.https(
          'idp.example',
          '/authorize',
          <String, String>{'redirect_uri': redirectUri, 'state': state},
        ),
        state: state,
        port: port,
        pkce: true,
      );
      Uri redirectOf(Uri authorize, String code) =>
          Uri.parse(authorize.queryParameters['redirect_uri']!).replace(
            path: '/',
            queryParameters: <String, String>{
              'code': code,
              'state': authorize.queryParameters['state']!,
            },
          );
      final List<Uri> launched = <Uri>[];
      final List<Uri> authorize = <Uri>[];
      Future<void> browser(Uri url) async {
        launched.add(url);
        authorize.add(await launch(url));
      }

      // Run 1: the browser is sent to the provider, and the run times out before the person is
      // done.
      final OAuthFlow first = flow('state-of-run-1');
      await expectLater(
        first.run(
          presenter: CallbackPresenter(browser),
          timeout: const Duration(seconds: 2),
        ),
        throwsA(isA<SecureFlowTimeout>()),
      );
      expect(authorize, hasLength(1));
      // The same object does not run again: its state is the one of run 1.
      await expectLater(
        first.run(
          presenter: CallbackPresenter(browser),
          timeout: const Duration(seconds: 10),
        ),
        throwsStateError,
      );
      expect(launched, hasLength(1));
      // Run 2: a new flow, on the same fixed port.
      final Future<OAuthResult> second = flow('state-of-run-2').run(
        presenter: CallbackPresenter(browser),
        timeout: const Duration(seconds: 10),
      );
      while (authorize.length < 2) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final String firstChallenge =
          authorize[0].queryParameters['code_challenge']!;
      final String secondChallenge =
          authorize[1].queryParameters['code_challenge']!;
      expect(secondChallenge, isNot(firstChallenge));
      expect(
        authorize[1].queryParameters['state'],
        isNot(authorize[0].queryParameters['state']),
      );
      expect(launched[1].path, isNot(launched[0].path));
      // The redirect the provider sends for run 1 is not taken by run 2.
      final Answer stale = await send(
        'GET',
        redirectOf(authorize[0], 'code-of-run-1'),
      );
      expect(stale.status, 400);
      expect(stale.headers.value('x-secure-flow-refusal'), 'state');
      // Its own is, with the verifier of run 2.
      final Answer answer = await send(
        'GET',
        redirectOf(authorize[1], 'code-of-run-2'),
      );
      expect(answer.status, 200);
      final OAuthRedirect result = await second as OAuthRedirect;
      expect(result.parameters, <String, String>{'code': 'code-of-run-2'});
      final String challengeOfResult = Pkce.challengeOf(result.codeVerifier!);
      expect(challengeOfResult, secondChallenge);
      expect(challengeOfResult, isNot(firstChallenge));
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
