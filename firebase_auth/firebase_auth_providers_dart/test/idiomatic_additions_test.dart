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
      // Every constant of AuthErrorCode, with the value of the same name. A new constant must be added here: the
      // length check below fails until it is.
      final List<(String, AuthErrorKind)> all = <(String, AuthErrorKind)>[
        (
          AuthErrorCode.accountExistsWithDifferentCredential,
          AuthErrorKind.accountExistsWithDifferentCredential,
        ),
        (
          AuthErrorCode.adminRestrictedOperation,
          AuthErrorKind.adminRestrictedOperation,
        ),
        (AuthErrorCode.alreadyInitialized, AuthErrorKind.alreadyInitialized),
        (AuthErrorCode.appDeleted, AuthErrorKind.appDeleted),
        (AuthErrorCode.appNotAuthorized, AuthErrorKind.appNotAuthorized),
        (AuthErrorCode.appNotInstalled, AuthErrorKind.appNotInstalled),
        (AuthErrorCode.argumentError, AuthErrorKind.argumentError),
        (
          AuthErrorCode.authDomainConfigRequired,
          AuthErrorKind.authDomainConfigRequired,
        ),
        (
          AuthErrorCode.cancelledPopupRequest,
          AuthErrorKind.cancelledPopupRequest,
        ),
        (AuthErrorCode.captchaCheckFailed, AuthErrorKind.captchaCheckFailed),
        (AuthErrorCode.codeExpired, AuthErrorKind.codeExpired),
        (AuthErrorCode.cordovaNotReady, AuthErrorKind.cordovaNotReady),
        (AuthErrorCode.corsUnsupported, AuthErrorKind.corsUnsupported),
        (
          AuthErrorCode.credentialAlreadyInUse,
          AuthErrorKind.credentialAlreadyInUse,
        ),
        (AuthErrorCode.customTokenMismatch, AuthErrorKind.customTokenMismatch),
        (
          AuthErrorCode.dependentSdkInitializedBeforeAuth,
          AuthErrorKind.dependentSdkInitializedBeforeAuth,
        ),
        (
          AuthErrorCode.dynamicLinkNotActivated,
          AuthErrorKind.dynamicLinkNotActivated,
        ),
        (AuthErrorCode.emailAlreadyInUse, AuthErrorKind.emailAlreadyInUse),
        (
          AuthErrorCode.emailChangeNeedsVerification,
          AuthErrorKind.emailChangeNeedsVerification,
        ),
        (
          AuthErrorCode.emulatorConfigFailed,
          AuthErrorKind.emulatorConfigFailed,
        ),
        (AuthErrorCode.expiredActionCode, AuthErrorKind.expiredActionCode),
        (AuthErrorCode.internalError, AuthErrorKind.internalError),
        (AuthErrorCode.invalidActionCode, AuthErrorKind.invalidActionCode),
        (AuthErrorCode.invalidApiKey, AuthErrorKind.invalidApiKey),
        (
          AuthErrorCode.invalidAppCredential,
          AuthErrorKind.invalidAppCredential,
        ),
        (AuthErrorCode.invalidAppId, AuthErrorKind.invalidAppId),
        (AuthErrorCode.invalidAuthEvent, AuthErrorKind.invalidAuthEvent),
        (AuthErrorCode.invalidCertHash, AuthErrorKind.invalidCertHash),
        (AuthErrorCode.invalidContinueUri, AuthErrorKind.invalidContinueUri),
        (
          AuthErrorCode.invalidCordovaConfiguration,
          AuthErrorKind.invalidCordovaConfiguration,
        ),
        (AuthErrorCode.invalidCredential, AuthErrorKind.invalidCredential),
        (AuthErrorCode.invalidCustomToken, AuthErrorKind.invalidCustomToken),
        (
          AuthErrorCode.invalidDynamicLinkDomain,
          AuthErrorKind.invalidDynamicLinkDomain,
        ),
        (AuthErrorCode.invalidEmail, AuthErrorKind.invalidEmail),
        (
          AuthErrorCode.invalidEmulatorScheme,
          AuthErrorKind.invalidEmulatorScheme,
        ),
        (
          AuthErrorCode.invalidHostingLinkDomain,
          AuthErrorKind.invalidHostingLinkDomain,
        ),
        (
          AuthErrorCode.invalidMessagePayload,
          AuthErrorKind.invalidMessagePayload,
        ),
        (
          AuthErrorCode.invalidMultiFactorSession,
          AuthErrorKind.invalidMultiFactorSession,
        ),
        (
          AuthErrorCode.invalidOauthClientId,
          AuthErrorKind.invalidOauthClientId,
        ),
        (
          AuthErrorCode.invalidOauthProvider,
          AuthErrorKind.invalidOauthProvider,
        ),
        (
          AuthErrorCode.invalidPersistenceType,
          AuthErrorKind.invalidPersistenceType,
        ),
        (AuthErrorCode.invalidPhoneNumber, AuthErrorKind.invalidPhoneNumber),
        (AuthErrorCode.invalidProviderId, AuthErrorKind.invalidProviderId),
        (
          AuthErrorCode.invalidRecaptchaAction,
          AuthErrorKind.invalidRecaptchaAction,
        ),
        (
          AuthErrorCode.invalidRecaptchaToken,
          AuthErrorKind.invalidRecaptchaToken,
        ),
        (
          AuthErrorCode.invalidRecaptchaVersion,
          AuthErrorKind.invalidRecaptchaVersion,
        ),
        (
          AuthErrorCode.invalidRecipientEmail,
          AuthErrorKind.invalidRecipientEmail,
        ),
        (AuthErrorCode.invalidReqType, AuthErrorKind.invalidReqType),
        (AuthErrorCode.invalidSender, AuthErrorKind.invalidSender),
        (AuthErrorCode.invalidTenantId, AuthErrorKind.invalidTenantId),
        (AuthErrorCode.invalidUserToken, AuthErrorKind.invalidUserToken),
        (
          AuthErrorCode.invalidVerificationCode,
          AuthErrorKind.invalidVerificationCode,
        ),
        (
          AuthErrorCode.invalidVerificationId,
          AuthErrorKind.invalidVerificationId,
        ),
        (
          AuthErrorCode.maximumSecondFactorCountExceeded,
          AuthErrorKind.maximumSecondFactorCountExceeded,
        ),
        (
          AuthErrorCode.missingAndroidPkgName,
          AuthErrorKind.missingAndroidPkgName,
        ),
        (
          AuthErrorCode.missingAppCredential,
          AuthErrorKind.missingAppCredential,
        ),
        (AuthErrorCode.missingClientType, AuthErrorKind.missingClientType),
        (AuthErrorCode.missingContinueUri, AuthErrorKind.missingContinueUri),
        (AuthErrorCode.missingIframeStart, AuthErrorKind.missingIframeStart),
        (AuthErrorCode.missingIosBundleId, AuthErrorKind.missingIosBundleId),
        (
          AuthErrorCode.missingMultiFactorInfo,
          AuthErrorKind.missingMultiFactorInfo,
        ),
        (
          AuthErrorCode.missingMultiFactorSession,
          AuthErrorKind.missingMultiFactorSession,
        ),
        (
          AuthErrorCode.missingOrInvalidNonce,
          AuthErrorKind.missingOrInvalidNonce,
        ),
        (AuthErrorCode.missingPassword, AuthErrorKind.missingPassword),
        (AuthErrorCode.missingPhoneNumber, AuthErrorKind.missingPhoneNumber),
        (
          AuthErrorCode.missingRecaptchaToken,
          AuthErrorKind.missingRecaptchaToken,
        ),
        (
          AuthErrorCode.missingRecaptchaVersion,
          AuthErrorKind.missingRecaptchaVersion,
        ),
        (
          AuthErrorCode.missingVerificationCode,
          AuthErrorKind.missingVerificationCode,
        ),
        (
          AuthErrorCode.missingVerificationId,
          AuthErrorKind.missingVerificationId,
        ),
        (
          AuthErrorCode.multiFactorAuthRequired,
          AuthErrorKind.multiFactorAuthRequired,
        ),
        (
          AuthErrorCode.multiFactorInfoNotFound,
          AuthErrorKind.multiFactorInfoNotFound,
        ),
        (
          AuthErrorCode.networkRequestFailed,
          AuthErrorKind.networkRequestFailed,
        ),
        (AuthErrorCode.noAuthEvent, AuthErrorKind.noAuthEvent),
        (AuthErrorCode.noSuchProvider, AuthErrorKind.noSuchProvider),
        (AuthErrorCode.nullUser, AuthErrorKind.nullUser),
        (AuthErrorCode.operationNotAllowed, AuthErrorKind.operationNotAllowed),
        (
          AuthErrorCode.operationNotSupportedInThisEnvironment,
          AuthErrorKind.operationNotSupportedInThisEnvironment,
        ),
        (AuthErrorCode.popupBlocked, AuthErrorKind.popupBlocked),
        (AuthErrorCode.popupClosedByUser, AuthErrorKind.popupClosedByUser),
        (
          AuthErrorCode.providerAlreadyLinked,
          AuthErrorKind.providerAlreadyLinked,
        ),
        (AuthErrorCode.quotaExceeded, AuthErrorKind.quotaExceeded),
        (AuthErrorCode.recaptchaNotEnabled, AuthErrorKind.recaptchaNotEnabled),
        (
          AuthErrorCode.redirectCancelledByUser,
          AuthErrorKind.redirectCancelledByUser,
        ),
        (
          AuthErrorCode.redirectOperationPending,
          AuthErrorKind.redirectOperationPending,
        ),
        (AuthErrorCode.rejectedCredential, AuthErrorKind.rejectedCredential),
        (AuthErrorCode.requiresRecentLogin, AuthErrorKind.requiresRecentLogin),
        (
          AuthErrorCode.secondFactorAlreadyInUse,
          AuthErrorKind.secondFactorAlreadyInUse,
        ),
        (AuthErrorCode.tenantIdMismatch, AuthErrorKind.tenantIdMismatch),
        (AuthErrorCode.timeout, AuthErrorKind.timeout),
        (AuthErrorCode.tooManyRequests, AuthErrorKind.tooManyRequests),
        (
          AuthErrorCode.unauthorizedContinueUri,
          AuthErrorKind.unauthorizedContinueUri,
        ),
        (AuthErrorCode.unauthorizedDomain, AuthErrorKind.unauthorizedDomain),
        (
          AuthErrorCode.unsupportedFirstFactor,
          AuthErrorKind.unsupportedFirstFactor,
        ),
        (
          AuthErrorCode.unsupportedPersistenceType,
          AuthErrorKind.unsupportedPersistenceType,
        ),
        (
          AuthErrorCode.unsupportedTenantOperation,
          AuthErrorKind.unsupportedTenantOperation,
        ),
        (AuthErrorCode.unverifiedEmail, AuthErrorKind.unverifiedEmail),
        (AuthErrorCode.userCancelled, AuthErrorKind.userCancelled),
        (AuthErrorCode.userDisabled, AuthErrorKind.userDisabled),
        (AuthErrorCode.userMismatch, AuthErrorKind.userMismatch),
        (AuthErrorCode.userNotFound, AuthErrorKind.userNotFound),
        (AuthErrorCode.userSignedOut, AuthErrorKind.userSignedOut),
        (AuthErrorCode.userTokenExpired, AuthErrorKind.userTokenExpired),
        (AuthErrorCode.weakPassword, AuthErrorKind.weakPassword),
        (
          AuthErrorCode.webStorageUnsupported,
          AuthErrorKind.webStorageUnsupported,
        ),
        (AuthErrorCode.wrongPassword, AuthErrorKind.wrongPassword),
        (AuthErrorCode.cancelled, AuthErrorKind.cancelled),
        (
          AuthErrorCode.invalidOauthResponse,
          AuthErrorKind.invalidOauthResponse,
        ),
        (AuthErrorCode.invalidRefreshToken, AuthErrorKind.invalidRefreshToken),
        (AuthErrorCode.loginBlocked, AuthErrorKind.loginBlocked),
        (
          AuthErrorCode.passwordDoesNotMeetRequirements,
          AuthErrorKind.passwordDoesNotMeetRequirements,
        ),
        (AuthErrorCode.sessionNotSaved, AuthErrorKind.sessionNotSaved),
        (
          AuthErrorCode.unsupportedPasswordPolicySchemaVersion,
          AuthErrorKind.unsupportedPasswordPolicySchemaVersion,
        ),
      ];
      expect(all, hasLength(AuthErrorKind.values.length - 1));
      expect(
        all.map(((String, AuthErrorKind) e) => e.$2).toSet(),
        hasLength(all.length),
      );
      for (final (String code, AuthErrorKind kind) in all) {
        expect(AuthErrorKind.fromCode(code), kind, reason: code);
        expect(kind.code, code);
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
