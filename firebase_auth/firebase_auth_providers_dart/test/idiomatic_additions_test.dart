// The additive, idiomatic names: AuthErrorKind, credentialWithIdToken, const OAuthProvider.

import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:test/test.dart';

void main() {
  group('FirebaseAuthException.errorCode', () {
    test('maps a known code', () {
      const FirebaseAuthException e = FirebaseAuthException(
        code: 'wrong-password',
        message: 'm',
      );
      expect(e.errorCode, AuthErrorKind.wrongPassword);
      expect(e.errorCode.code, e.code);
    });

    test('maps a server error through fromServer', () {
      expect(
        FirebaseAuthException.fromServer('EMAIL_EXISTS').errorCode,
        AuthErrorKind.emailAlreadyInUse,
      );
    });

    test('an unlisted code is unknown and code keeps the string', () {
      const FirebaseAuthException e = FirebaseAuthException(
        code: 'some-new-backend-code',
        message: 'm',
      );
      expect(e.errorCode, AuthErrorKind.unknown);
      expect(e.code, 'some-new-backend-code');
    });

    test('every AuthErrorCode string has an AuthErrorKind with that code', () {
      for (final String code in <String>[
        AuthErrorCode.wrongPassword,
        AuthErrorCode.invalidCredential,
        AuthErrorCode.multiFactorAuthRequired,
        AuthErrorCode.loginBlocked,
        AuthErrorCode.weakPassword,
      ]) {
        expect(AuthErrorKind.fromCode(code).code, code);
      }
      expect(AuthErrorKind.fromCode('unknown'), AuthErrorKind.unknown);
    });

    test('the multi-factor exception has one too', () {
      expect(
        AuthErrorKind.fromCode(AuthErrorCode.multiFactorAuthRequired),
        AuthErrorKind.multiFactorAuthRequired,
      );
    });
  });

  group('names', () {
    test('credentialWithIdToken equals the deprecated spelling', () {
      final OAuthCredential a = AppleAuthProvider.credentialWithIdToken(
        'id',
        'nonce',
      );
      // ignore: deprecated_member_use_from_same_package
      final OAuthCredential b = AppleAuthProvider.credentialWithIDToken(
        'id',
        'nonce',
      );
      expect(a.toJson(), b.toJson());
      expect(a.providerId, ProviderId.apple);
      expect(a.rawNonce, 'nonce');
    });

    test('the deprecated constants equal ProviderId and SignInMethod', () {
      /* ignore_for_file: deprecated_member_use_from_same_package */
      expect(GoogleAuthProvider.PROVIDER_ID, ProviderId.google);
      expect(GoogleAuthProvider.GOOGLE_SIGN_IN_METHOD, SignInMethod.google);
      expect(EmailAuthProvider.PROVIDER_ID, ProviderId.password);
      expect(
        EmailAuthProvider.EMAIL_LINK_SIGN_IN_METHOD,
        SignInMethod.emailLink,
      );
      expect(PhoneAuthProvider.PROVIDER_ID, ProviderId.phone);
      expect(PhoneAuthProvider.PHONE_SIGN_IN_METHOD, SignInMethod.phone);
    });

    test('credentials of the email provider keep their sign-in method', () {
      expect(
        EmailAuthProvider.credential(
          email: 'a@b.c',
          password: 'p',
        ).signInMethod,
        SignInMethod.emailPassword,
      );
      expect(
        PhoneAuthProvider.credential(
          verificationId: 'v',
          verificationCode: '1',
        ).signInMethod,
        SignInMethod.phone,
      );
    });
  });

  group('OAuthProvider', () {
    test('is const', () {
      const OAuthProvider a = OAuthProvider('oidc.x');
      expect(a.providerId, 'oidc.x');
      expect(identical(a, const OAuthProvider('oidc.x')), isTrue);
    });

    test('credential builds once with the given sign-in method', () {
      const OAuthProvider p = OAuthProvider('oidc.x');
      final OAuthCredential plain = p.credential(idToken: 't');
      expect(plain.signInMethod, 'oidc.x');
      final OAuthCredential custom = p.credential(
        idToken: 't',
        accessToken: 'a',
        secret: 's',
        rawNonce: 'n',
        signInMethod: 'custom',
      );
      expect(custom.signInMethod, 'custom');
      expect(custom.providerId, 'oidc.x');
      expect(custom.idToken, 't');
      expect(custom.accessToken, 'a');
      expect(custom.secret, 's');
      expect(custom.rawNonce, 'n');
    });

    test('still throws without a token, with a sign-in method too', () {
      const OAuthProvider p = OAuthProvider('oidc.x');
      expect(() => p.credential(), throwsArgumentError);
      expect(() => p.credential(signInMethod: 'c'), throwsArgumentError);
    });
  });
}
