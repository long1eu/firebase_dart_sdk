// What a failed sign-in passes on: the `error` code of the endpoint's answer at most, never its
// body, to the exception and to the page in the browser. Loopback sockets and an in-memory fake
// only.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/sign_in_harness.dart';

/// What a failed sign-in showed: the message of the exception and the page in the browser.
class _Failure {
  _Failure(this.message, this.page);

  final String message;
  final BrowserAnswer page;
}

void main() {
  setUp(() => HttpOverrides.global = null);

  /// A sign-in whose code exchange is answered with [exchangeAnswer].
  Future<_Failure> failedExchange(http.Response exchangeAnswer) {
    final MockClient backend = MockClient((http.Request request) async {
      expect(isExchange(request), isTrue);
      return exchangeAnswer;
    });
    return http.runWithClient(() async {
      final SignInHarness harness = await SignInHarness.register(
        exchangeEndpoint: exchangeEndpoint,
      );
      final Future<Object> signIn = harness.plugin.signIn().then<Object>(
        (GoogleSignInUserData? user) => fail('the sign-in succeeded'),
        onError: (Object error) => error,
      );
      final Uri authUri = await harness.nextAuthUri();
      final BrowserAnswer page = await browserGet(
        SignInHarness.codeResponseUri(authUri),
      );
      final Object error = await signIn;
      expect(error, isA<PlatformException>());
      return _Failure((error as PlatformException).message!, page);
    }, () => backend);
  }

  test('an OAuth error answer passes on its error code only', () async {
    final _Failure failure = await failedExchange(
      http.Response(
        '{"error": "invalid_grant", "error_description": "DESCRIPTION", '
        '"refresh_token": "RT_LEAK"}',
        400,
      ),
    );

    for (final String text in <String>[failure.message, failure.page.body]) {
      expect(text, contains('invalid_grant'));
      expect(text, isNot(contains('DESCRIPTION')));
      expect(text, isNot(contains('RT_LEAK')));
    }
  });

  test('an error in another form is a failure without a code', () async {
    final _Failure failure = await failedExchange(
      http.Response(
        '<script>alert(1)</script> {"error": "invalid_grant"} AT_LEAK',
        500,
      ),
    );

    for (final String text in <String>[failure.message, failure.page.body]) {
      expect(text, isNot(contains('<')));
      expect(text, isNot(contains('invalid_grant')));
      expect(text, isNot(contains('AT_LEAK')));
    }
  });

  test('an error code that is not a code is not passed on', () async {
    final _Failure failure = await failedExchange(
      http.Response('{"error": "<img src=x onerror=alert(1)>"}', 400),
    );

    for (final String text in <String>[failure.message, failure.page.body]) {
      expect(text, isNot(contains('<')));
      expect(text, isNot(contains('onerror')));
    }
  });

  test('a 200 answer that is not JSON is not quoted', () async {
    final _Failure failure = await failedExchange(
      http.Response('AT_LEAK is not JSON', 200),
    );

    for (final String text in <String>[failure.message, failure.page.body]) {
      expect(text, isNot(contains('AT_LEAK')));
    }
  });

  test(
    'the error page is plain text that the browser must not sniff',
    () async {
      final _Failure failure = await failedExchange(
        http.Response('{"error": "invalid_grant"}', 400),
      );

      expect(failure.page.status, HttpStatus.internalServerError);
      expect(failure.page.contentType, startsWith('text/plain'));
      expect(failure.page.noSniff, 'nosniff');
    },
  );

  test('the error parameter of the redirect is passed on as a code only', () {
    final MockClient backend = MockClient((http.Request request) async {
      fail('no request is expected');
    });
    return http.runWithClient(() async {
      final SignInHarness harness = await SignInHarness.register(
        exchangeEndpoint: exchangeEndpoint,
      );
      final Future<Object> signIn = harness.plugin.signIn().then<Object>(
        (GoogleSignInUserData? user) => fail('the sign-in succeeded'),
        onError: (Object error) => error,
      );
      final Uri authUri = await harness.nextAuthUri();

      final BrowserAnswer page = await browserGet(
        SignInHarness.responseUri(authUri, <String, String>{
          'state': authUri.queryParameters['state']!,
          'error': '<script>alert(1)</script>',
        }),
      );

      final String message = ((await signIn) as PlatformException).message!;
      expect(page.body, isNot(contains('<')));
      expect(page.body, contains('Authorization failed'));
      expect(message, isNot(contains('<')));
      expect(message, contains('Authorization failed'));
    }, () => backend);
  });
}
