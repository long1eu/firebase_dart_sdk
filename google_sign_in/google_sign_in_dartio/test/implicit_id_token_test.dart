// The sign-in without an exchange endpoint hands the app the ID token the browser delivered.
// Its claims must say that it answers this sign-in. Loopback sockets and an in-memory fake only.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/sign_in_harness.dart';

void main() {
  setUp(() => HttpOverrides.global = null);

  final MockClient google = MockClient((http.Request request) async {
    expect(isUserinfo(request), isTrue);
    return userinfoOf(request);
  });

  /// Signs in with the ID token [idTokenFor] builds for the authorization URL, and returns the
  /// user or the failure.
  Future<Object?> signInWith(
    SignInHarness harness,
    String Function(Uri authUri) idTokenFor,
  ) async {
    final Future<Object?> signIn = harness.plugin
        .signIn()
        .then<Object?>((GoogleSignInUserData? user) => user)
        .catchError((Object error) => error);
    final Uri authUri = await harness.nextAuthUri();
    expect(authUri.queryParameters['nonce'], isNotEmpty);
    await browserGet(
      SignInHarness.tokenResponseUri(authUri, idToken: idTokenFor(authUri)),
    );
    return signIn;
  }

  test('an ID token with the nonce, audience and issuer of the sign-in is '
      'accepted', () {
    return http.runWithClient(() async {
      final SignInHarness harness = await SignInHarness.register();
      late String idToken;

      final Object? result = await signInWith(
        harness,
        (Uri authUri) => idToken = jwt(idTokenClaims(authUri)),
      );

      expect(result, isA<GoogleSignInUserData>());
      expect((result! as GoogleSignInUserData).idToken, idToken);
    }, () => google);
  });

  final Map<String, Map<String, Object?> Function(Map<String, Object?>)>
  refused = <String, Map<String, Object?> Function(Map<String, Object?>)>{
    'without a nonce': (Map<String, Object?> claims) => claims..remove('nonce'),
    'with the nonce of another sign-in': (Map<String, Object?> claims) =>
        claims..['nonce'] = 'another-nonce',
    'for another client': (Map<String, Object?> claims) => claims
      ..['aud'] = 'other.apps.googleusercontent.com'
      ..remove('azp'),
    'of another issuer': (Map<String, Object?> claims) =>
        claims..['iss'] = 'https://issuer.example',
    'authorized for another client': (Map<String, Object?> claims) =>
        claims..['azp'] = 'other.apps.googleusercontent.com',
    'without a subject': (Map<String, Object?> claims) => claims..remove('sub'),
  };

  refused.forEach((
    String description,
    Map<String, Object?> Function(Map<String, Object?>) change,
  ) {
    test('an ID token $description is refused and nothing is stored', () {
      return http.runWithClient(() async {
        final SignInHarness harness = await SignInHarness.register();

        final Object? result = await signInWith(
          harness,
          (Uri authUri) => jwt(change(idTokenClaims(authUri))),
        );

        expect(result, isA<PlatformException>());
        expect(harness.store.values, isEmpty);
      }, () => google);
    });
  });

  // The machine's clock can be wrong by hours. The token is seconds old when it arrives, so its
  // times are not a reason to refuse a sign-in; the nonce ties it to this one.
  final Map<String, Map<String, Object?> Function(Map<String, Object?>)>
  accepted = <String, Map<String, Object?> Function(Map<String, Object?>)>{
    'that expired an hour ago by a clock that runs ahead':
        (Map<String, Object?> claims) => claims
          ..['iat'] = (claims['iat']! as int) - 7200
          ..['exp'] = (claims['exp']! as int) - 7200,
    'issued a day ahead of a clock that runs behind':
        (Map<String, Object?> claims) => claims
          ..['iat'] = (claims['iat']! as int) + 86400
          ..['exp'] = (claims['exp']! as int) + 86400,
  };

  accepted.forEach((
    String description,
    Map<String, Object?> Function(Map<String, Object?>) change,
  ) {
    test('an ID token $description is accepted', () {
      return http.runWithClient(() async {
        final SignInHarness harness = await SignInHarness.register();

        final Object? result = await signInWith(
          harness,
          (Uri authUri) => jwt(change(idTokenClaims(authUri))),
        );

        expect(result, isA<GoogleSignInUserData>());
        expect((result! as GoogleSignInUserData).id, 'sub-A');
      }, () => google);
    });
  });

  test('a value that is not a JWT is refused and nothing is stored', () {
    return http.runWithClient(() async {
      final SignInHarness harness = await SignInHarness.register();

      final Object? result = await signInWith(harness, (_) => 'not-a-jwt');

      expect(result, isA<PlatformException>());
      expect(harness.store.values, isEmpty);
    }, () => google);
  });
}
