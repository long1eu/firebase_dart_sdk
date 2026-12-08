// The typed view of FirebaseAuthException.code.
import 'auth_exception.dart';
import 'auth_constants.dart';

/// The codes of [FirebaseAuthException.code] as an enum, for a `switch` (see [FirebaseAuthException.errorCode]).
///
/// Each value has the same string as the constant of [AuthErrorCode] of that name. A code this enum does not list
/// (the backend can return any) is [unknown]; read [FirebaseAuthException.code] for it.
///
/// It is named `AuthErrorKind`, not `AuthErrorCode`, because [AuthErrorCode] is the existing class of string
/// constants for the same codes.
///
/// New values may be added in any minor release: a `switch` over this enum needs a `default` (or wildcard) branch.
///
/// ```dart
/// try {
///   await auth.signInWithEmailAndPassword(email: email, password: password);
/// } on FirebaseAuthException catch (e) {
///   switch (e.errorCode) {
///     case AuthErrorKind.wrongPassword || AuthErrorKind.invalidCredential:
///       print('The email address or the password is wrong.');
///     default:
///       print('Sign-in failed: ${e.message}');
///   }
/// }
/// ```
enum AuthErrorKind {
  /// `account-exists-with-different-credential`.
  accountExistsWithDifferentCredential(
    'account-exists-with-different-credential',
  ),

  /// `admin-restricted-operation`.
  adminRestrictedOperation('admin-restricted-operation'),

  /// `already-initialized`.
  alreadyInitialized('already-initialized'),

  /// `app-deleted`.
  appDeleted('app-deleted'),

  /// `app-not-authorized`.
  appNotAuthorized('app-not-authorized'),

  /// `app-not-installed`.
  appNotInstalled('app-not-installed'),

  /// `argument-error`.
  argumentError('argument-error'),

  /// `auth-domain-config-required`.
  authDomainConfigRequired('auth-domain-config-required'),

  /// `cancelled-popup-request`.
  cancelledPopupRequest('cancelled-popup-request'),

  /// `captcha-check-failed`.
  captchaCheckFailed('captcha-check-failed'),

  /// `code-expired`.
  codeExpired('code-expired'),

  /// `cordova-not-ready`.
  cordovaNotReady('cordova-not-ready'),

  /// `cors-unsupported`.
  corsUnsupported('cors-unsupported'),

  /// `credential-already-in-use`.
  credentialAlreadyInUse('credential-already-in-use'),

  /// `custom-token-mismatch`.
  customTokenMismatch('custom-token-mismatch'),

  /// `dependent-sdk-initialized-before-auth`.
  dependentSdkInitializedBeforeAuth('dependent-sdk-initialized-before-auth'),

  /// `dynamic-link-not-activated`.
  dynamicLinkNotActivated('dynamic-link-not-activated'),

  /// `email-already-in-use`.
  emailAlreadyInUse('email-already-in-use'),

  /// `email-change-needs-verification`.
  emailChangeNeedsVerification('email-change-needs-verification'),

  /// `emulator-config-failed`.
  emulatorConfigFailed('emulator-config-failed'),

  /// `expired-action-code`.
  expiredActionCode('expired-action-code'),

  /// `internal-error`.
  internalError('internal-error'),

  /// `invalid-action-code`.
  invalidActionCode('invalid-action-code'),

  /// `invalid-api-key`.
  invalidApiKey('invalid-api-key'),

  /// `invalid-app-credential`.
  invalidAppCredential('invalid-app-credential'),

  /// `invalid-app-id`.
  invalidAppId('invalid-app-id'),

  /// `invalid-auth-event`.
  invalidAuthEvent('invalid-auth-event'),

  /// `invalid-cert-hash`.
  invalidCertHash('invalid-cert-hash'),

  /// `invalid-continue-uri`.
  invalidContinueUri('invalid-continue-uri'),

  /// `invalid-cordova-configuration`.
  invalidCordovaConfiguration('invalid-cordova-configuration'),

  /// `invalid-credential`.
  invalidCredential('invalid-credential'),

  /// `invalid-custom-token`.
  invalidCustomToken('invalid-custom-token'),

  /// `invalid-dynamic-link-domain`.
  invalidDynamicLinkDomain('invalid-dynamic-link-domain'),

  /// `invalid-email`.
  invalidEmail('invalid-email'),

  /// `invalid-emulator-scheme`.
  invalidEmulatorScheme('invalid-emulator-scheme'),

  /// `invalid-hosting-link-domain`.
  invalidHostingLinkDomain('invalid-hosting-link-domain'),

  /// `invalid-message-payload`.
  invalidMessagePayload('invalid-message-payload'),

  /// `invalid-multi-factor-session`.
  invalidMultiFactorSession('invalid-multi-factor-session'),

  /// `invalid-oauth-client-id`.
  invalidOauthClientId('invalid-oauth-client-id'),

  /// `invalid-oauth-provider`.
  invalidOauthProvider('invalid-oauth-provider'),

  /// `invalid-persistence-type`.
  invalidPersistenceType('invalid-persistence-type'),

  /// `invalid-phone-number`.
  invalidPhoneNumber('invalid-phone-number'),

  /// `invalid-provider-id`.
  invalidProviderId('invalid-provider-id'),

  /// `invalid-recaptcha-action`.
  invalidRecaptchaAction('invalid-recaptcha-action'),

  /// `invalid-recaptcha-token`.
  invalidRecaptchaToken('invalid-recaptcha-token'),

  /// `invalid-recaptcha-version`.
  invalidRecaptchaVersion('invalid-recaptcha-version'),

  /// `invalid-recipient-email`.
  invalidRecipientEmail('invalid-recipient-email'),

  /// `invalid-req-type`.
  invalidReqType('invalid-req-type'),

  /// `invalid-sender`.
  invalidSender('invalid-sender'),

  /// `invalid-tenant-id`.
  invalidTenantId('invalid-tenant-id'),

  /// `invalid-user-token`.
  invalidUserToken('invalid-user-token'),

  /// `invalid-verification-code`.
  invalidVerificationCode('invalid-verification-code'),

  /// `invalid-verification-id`.
  invalidVerificationId('invalid-verification-id'),

  /// `maximum-second-factor-count-exceeded`.
  maximumSecondFactorCountExceeded('maximum-second-factor-count-exceeded'),

  /// `missing-android-pkg-name`.
  missingAndroidPkgName('missing-android-pkg-name'),

  /// `missing-app-credential`.
  missingAppCredential('missing-app-credential'),

  /// `missing-client-type`.
  missingClientType('missing-client-type'),

  /// `missing-continue-uri`.
  missingContinueUri('missing-continue-uri'),

  /// `missing-iframe-start`.
  missingIframeStart('missing-iframe-start'),

  /// `missing-ios-bundle-id`.
  missingIosBundleId('missing-ios-bundle-id'),

  /// `missing-multi-factor-info`.
  missingMultiFactorInfo('missing-multi-factor-info'),

  /// `missing-multi-factor-session`.
  missingMultiFactorSession('missing-multi-factor-session'),

  /// `missing-or-invalid-nonce`.
  missingOrInvalidNonce('missing-or-invalid-nonce'),

  /// `missing-password`.
  missingPassword('missing-password'),

  /// `missing-phone-number`.
  missingPhoneNumber('missing-phone-number'),

  /// `missing-recaptcha-token`.
  missingRecaptchaToken('missing-recaptcha-token'),

  /// `missing-recaptcha-version`.
  missingRecaptchaVersion('missing-recaptcha-version'),

  /// `missing-verification-code`.
  missingVerificationCode('missing-verification-code'),

  /// `missing-verification-id`.
  missingVerificationId('missing-verification-id'),

  /// `multi-factor-auth-required`.
  multiFactorAuthRequired('multi-factor-auth-required'),

  /// `multi-factor-info-not-found`.
  multiFactorInfoNotFound('multi-factor-info-not-found'),

  /// `network-request-failed`.
  networkRequestFailed('network-request-failed'),

  /// `no-auth-event`.
  noAuthEvent('no-auth-event'),

  /// `no-such-provider`.
  noSuchProvider('no-such-provider'),

  /// `null-user`.
  nullUser('null-user'),

  /// `operation-not-allowed`.
  operationNotAllowed('operation-not-allowed'),

  /// `operation-not-supported-in-this-environment`.
  operationNotSupportedInThisEnvironment(
    'operation-not-supported-in-this-environment',
  ),

  /// `popup-blocked`.
  popupBlocked('popup-blocked'),

  /// `popup-closed-by-user`.
  popupClosedByUser('popup-closed-by-user'),

  /// `provider-already-linked`.
  providerAlreadyLinked('provider-already-linked'),

  /// `quota-exceeded`.
  quotaExceeded('quota-exceeded'),

  /// `recaptcha-not-enabled`.
  recaptchaNotEnabled('recaptcha-not-enabled'),

  /// `redirect-cancelled-by-user`.
  redirectCancelledByUser('redirect-cancelled-by-user'),

  /// `redirect-operation-pending`.
  redirectOperationPending('redirect-operation-pending'),

  /// `rejected-credential`.
  rejectedCredential('rejected-credential'),

  /// `requires-recent-login`.
  requiresRecentLogin('requires-recent-login'),

  /// `second-factor-already-in-use`.
  secondFactorAlreadyInUse('second-factor-already-in-use'),

  /// `tenant-id-mismatch`.
  tenantIdMismatch('tenant-id-mismatch'),

  /// `timeout`.
  timeout('timeout'),

  /// `too-many-requests`.
  tooManyRequests('too-many-requests'),

  /// `unauthorized-continue-uri`.
  unauthorizedContinueUri('unauthorized-continue-uri'),

  /// `unauthorized-domain`.
  unauthorizedDomain('unauthorized-domain'),

  /// `unsupported-first-factor`.
  unsupportedFirstFactor('unsupported-first-factor'),

  /// `unsupported-persistence-type`.
  unsupportedPersistenceType('unsupported-persistence-type'),

  /// `unsupported-tenant-operation`.
  unsupportedTenantOperation('unsupported-tenant-operation'),

  /// `unverified-email`.
  unverifiedEmail('unverified-email'),

  /// `user-cancelled`.
  userCancelled('user-cancelled'),

  /// `user-disabled`.
  userDisabled('user-disabled'),

  /// `user-mismatch`.
  userMismatch('user-mismatch'),

  /// `user-not-found`.
  userNotFound('user-not-found'),

  /// `user-signed-out`.
  userSignedOut('user-signed-out'),

  /// `user-token-expired`.
  userTokenExpired('user-token-expired'),

  /// `weak-password`.
  weakPassword('weak-password'),

  /// `web-storage-unsupported`.
  webStorageUnsupported('web-storage-unsupported'),

  /// `wrong-password`.
  wrongPassword('wrong-password'),

  /// `cancelled`.
  cancelled('cancelled'),

  /// `invalid-oauth-response`.
  invalidOauthResponse('invalid-oauth-response'),

  /// `invalid-refresh-token`.
  invalidRefreshToken('invalid-refresh-token'),

  /// `login-blocked`.
  loginBlocked('login-blocked'),

  /// `password-does-not-meet-requirements`.
  passwordDoesNotMeetRequirements('password-does-not-meet-requirements'),

  /// `session-not-saved`.
  sessionNotSaved('session-not-saved'),

  /// `unsupported-password-policy-schema-version`.
  unsupportedPasswordPolicySchemaVersion(
    'unsupported-password-policy-schema-version',
  ),

  /// Any code this enum does not list; [FirebaseAuthException.code] has the string.
  unknown('unknown');

  const AuthErrorKind(this.code);

  /// The string of the code, as in [FirebaseAuthException.code].
  final String code;

  static final Map<String, AuthErrorKind> _byCode = <String, AuthErrorKind>{
    for (final AuthErrorKind kind in values)
      if (kind != unknown) kind.code: kind,
  };

  /// The value of [code], or [unknown] when this enum has none for it.
  static AuthErrorKind fromCode(String code) => _byCode[code] ?? unknown;
}
