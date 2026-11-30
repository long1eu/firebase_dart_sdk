// The constants of ProviderId, SignInMethod, FactorId and AuthErrorCode agree with the classes that use them.

import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:test/test.dart';

void main() {
  test(
    'ProviderId and SignInMethod match the credentials of the provider classes',
    () {
      final List<AuthCredential> credentials = <AuthCredential>[
        EmailAuthProvider.credential(email: 'a@example.com', password: 'p'),
        GoogleAuthProvider.credential(idToken: 'id'),
        AppleAuthProvider.credential('token'),
        FacebookAuthProvider.credential('token'),
        GithubAuthProvider.credential('token'),
        TwitterAuthProvider.credential(accessToken: 'token', secret: 's'),
        MicrosoftAuthProvider.credential(idToken: 'id'),
        YahooAuthProvider.credential('token'),
      ];
      expect(
        credentials.map((AuthCredential c) => c.providerId).toList(),
        <String>[
          ProviderId.password,
          ProviderId.google,
          ProviderId.apple,
          ProviderId.facebook,
          ProviderId.github,
          ProviderId.twitter,
          ProviderId.microsoft,
          ProviderId.yahoo,
        ],
      );
      expect(
        credentials.map((AuthCredential c) => c.signInMethod).toList(),
        <String>[
          SignInMethod.emailPassword,
          SignInMethod.google,
          SignInMethod.apple,
          SignInMethod.facebook,
          SignInMethod.github,
          SignInMethod.twitter,
          SignInMethod.microsoft,
          SignInMethod.yahoo,
        ],
      );
    },
  );

  test('FactorId matches MultiFactorInfo', () {
    expect(FactorId.phone, MultiFactorInfo.phoneFactorId);
    expect(FactorId.totp, MultiFactorInfo.totpFactorId);
  });

  test('AuthErrorCode holds the codes the server errors map to', () {
    for (final (String server, String code) in <(String, String)>[
      ('EMAIL_EXISTS', AuthErrorCode.emailAlreadyInUse),
      ('INVALID_LOGIN_CREDENTIALS', AuthErrorCode.invalidCredential),
      ('TOKEN_EXPIRED', AuthErrorCode.userTokenExpired),
      ('USER_DISABLED', AuthErrorCode.userDisabled),
      ('TOO_MANY_ATTEMPTS_TRY_LATER', AuthErrorCode.tooManyRequests),
      ('SECOND_FACTOR_EXISTS', AuthErrorCode.secondFactorAlreadyInUse),
      ('MISSING_CONTINUE_URI', AuthErrorCode.internalError),
    ]) {
      expect(
        FirebaseAuthException.fromServer(server, httpStatus: 400).code,
        code,
        reason: server,
      );
    }
    expect(
      AuthErrorCode.passwordDoesNotMeetRequirements,
      'password-does-not-meet-requirements',
    );
    expect(AuthErrorCode.cancelled, 'cancelled');
  });
}
