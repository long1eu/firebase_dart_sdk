// The loopback listener of a sign-in: which request ends it, and that its port is free again
// afterwards. Loopback sockets and an in-memory fake of Google's endpoints only.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in_dartio/src/sign_in_timeout.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/sign_in_harness.dart';

void main() {
  setUp(() => HttpOverrides.global = null);
  tearDown(() => signInTimeoutOverride = null);

  group('without an exchange endpoint', () {
    final MockClient google = MockClient((http.Request request) async {
      expect(isUserinfo(request), isTrue);
      return userinfoOf(request);
    });

    test('a request without the state is refused and the sign-in goes on', () {
      return http.runWithClient(() async {
        final SignInHarness harness = await SignInHarness.register();
        final Future<GoogleSignInUserData?> signIn = harness.plugin.signIn();
        final Uri authUri = await harness.nextAuthUri();

        // Any page open in the browser can send these; none knows the state.
        final BrowserAnswer noState = await browserGet(
          SignInHarness.responseUri(authUri, <String, String>{}),
        );
        final BrowserAnswer wrongState = await browserGet(
          SignInHarness.responseUri(authUri, <String, String>{
            'state': 'guessed',
            'access_token': 'AT_B',
            'id_token': jwt(idTokenClaims(authUri, subject: 'sub-B')),
            'expires_in': '3600',
            'scope': 'openid',
          }),
        );
        expect(noState.status, HttpStatus.badRequest);
        expect(wrongState.status, HttpStatus.badRequest);

        // Google's redirect arrives afterwards.
        final BrowserAnswer redirect = await browserGet(
          SignInHarness.tokenResponseUri(authUri),
        );
        expect(redirect.status, HttpStatus.ok);
        expect((await signIn)!.id, 'sub-A');
      }, () => google);
    });

    test('the right state with an error ends the sign-in', () {
      return http.runWithClient(() async {
        final SignInHarness harness = await SignInHarness.register();
        final Future<GoogleSignInUserData?> signIn = harness.plugin.signIn();
        final Future<void> failed = expectLater(
          signIn,
          throwsA(
            isA<PlatformException>().having(
              (PlatformException e) => e.message,
              'message',
              contains('access_denied'),
            ),
          ),
        );
        final Uri authUri = await harness.nextAuthUri();

        final BrowserAnswer answer = await browserGet(
          SignInHarness.responseUri(authUri, <String, String>{
            'state': authUri.queryParameters['state']!,
            'error': 'access_denied',
          }),
        );

        expect(answer.status, HttpStatus.internalServerError);
        await failed;
      }, () => google);
    });

    test('after a timeout the fixed port is free for the next sign-in', () {
      return http.runWithClient(() async {
        final SignInHarness harness = await SignInHarness.register(
          port: await freePort(),
        );

        signInTimeoutOverride = const Duration(milliseconds: 200);
        final Future<GoogleSignInUserData?> first = harness.plugin.signIn();
        final Future<void> timedOut = expectLater(
          first,
          throwsA(isA<PlatformException>()),
        );
        await harness.nextAuthUri();
        await timedOut;
        signInTimeoutOverride = null;

        final Future<GoogleSignInUserData?> second = harness.plugin.signIn();
        final Uri authUri = await harness.nextAuthUri();
        await browserGet(SignInHarness.tokenResponseUri(authUri));
        expect((await second)!.id, 'sub-A');
      }, () => google);
    });
  });

  group('with an exchange endpoint', () {
    test('a request without the state is refused and the sign-in goes on', () {
      int exchanges = 0;
      final MockClient backend = MockClient((http.Request request) async {
        if (isUserinfo(request)) {
          return userinfoOf(request);
        }
        exchanges++;
        return http.Response(
          jsonEncode(<String, Object>{
            'access_token': 'AT_A',
            'id_token': 'IDT_A',
            'expires_in': 3600,
            'scope': 'openid',
          }),
          200,
        );
      });
      return http.runWithClient(() async {
        final SignInHarness harness = await SignInHarness.register(
          exchangeEndpoint: exchangeEndpoint,
        );
        final Future<GoogleSignInUserData?> signIn = harness.plugin.signIn();
        final Uri authUri = await harness.nextAuthUri();

        final BrowserAnswer noState = await browserGet(
          SignInHarness.responseUri(authUri, <String, String>{
            'code': 'code-of-another-account',
          }),
        );
        expect(noState.status, HttpStatus.badRequest);
        expect(exchanges, 0);

        final BrowserAnswer redirect = await browserGet(
          SignInHarness.codeResponseUri(authUri),
        );
        expect(redirect.status, HttpStatus.ok);
        expect((await signIn)!.id, 'sub-A');
        expect(exchanges, 1);
      }, () => backend);
    });

    test('the right state without a code ends the sign-in', () {
      final MockClient backend = MockClient((http.Request request) async {
        fail('no request is expected');
      });
      return http.runWithClient(() async {
        final SignInHarness harness = await SignInHarness.register(
          exchangeEndpoint: exchangeEndpoint,
        );
        final Future<GoogleSignInUserData?> signIn = harness.plugin.signIn();
        final Future<void> failed = expectLater(
          signIn,
          throwsA(
            isA<PlatformException>().having(
              (PlatformException e) => e.message,
              'message',
              contains('no code'),
            ),
          ),
        );
        final Uri authUri = await harness.nextAuthUri();

        final BrowserAnswer answer = await browserGet(
          SignInHarness.responseUri(authUri, <String, String>{
            'state': authUri.queryParameters['state']!,
          }),
        );

        expect(answer.status, HttpStatus.internalServerError);
        await failed;
      }, () => backend);
    });

    test('a second request with the state is refused; the code is exchanged '
        'once and the sign-in completes once', () {
      int exchanges = 0;
      final Completer<void> exchangeStarted = Completer<void>();
      final Completer<void> exchangeMayAnswer = Completer<void>();
      final MockClient backend = MockClient((http.Request request) async {
        if (isUserinfo(request)) {
          return userinfoOf(request);
        }
        exchanges++;
        if (!exchangeStarted.isCompleted) {
          exchangeStarted.complete();
        }
        await exchangeMayAnswer.future;
        return http.Response(
          jsonEncode(<String, Object>{
            'access_token': 'AT_A',
            'id_token': 'IDT_A',
            'expires_in': 3600,
            'scope': 'openid',
          }),
          200,
        );
      });
      return http.runWithClient(() async {
        final SignInHarness harness = await SignInHarness.register(
          exchangeEndpoint: exchangeEndpoint,
        );
        final Future<GoogleSignInUserData?> signIn = harness.plugin.signIn();
        final Uri authUri = await harness.nextAuthUri();

        final Future<BrowserAnswer> first = browserGet(
          SignInHarness.codeResponseUri(authUri),
        );
        await exchangeStarted.future;
        // The page is loaded again while the code is being exchanged.
        final BrowserAnswer second = await browserGet(
          SignInHarness.codeResponseUri(authUri),
        ).timeout(const Duration(seconds: 5));
        expect(second.status, HttpStatus.badRequest);

        exchangeMayAnswer.complete();
        expect((await first).status, HttpStatus.ok);
        expect((await signIn)!.id, 'sub-A');
        expect(exchanges, 1);
      }, () => backend);
    });
  });
}
