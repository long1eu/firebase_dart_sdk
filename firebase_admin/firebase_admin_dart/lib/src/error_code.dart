/// The codes of `FirebaseAdminException` as an enum, for a `switch` the analyzer can check.
///
/// Every code the package throws has a value; a code it does not know maps to [unknown]. [code] is the string
/// of the Firebase Admin SDK for Node.js, without the service prefix.
///
/// ```dart
/// import 'package:firebase_admin_dart/firebase_admin_dart.dart';
///
/// bool isMissingUser(FirebaseAdminException e) =>
///     e.errorCode == FirebaseAdminErrorCode.userNotFound;
/// ```
///
/// New values may be added in any minor release: a `switch` over this enum needs a `default` (or wildcard)
/// branch.
enum FirebaseAdminErrorCode {
  /// `app-check-token-expired`.
  appCheckTokenExpired('app-check-token-expired'),

  /// `argument-error`.
  argumentError('argument-error'),

  /// `billing-not-enabled`.
  billingNotEnabled('billing-not-enabled'),

  /// `claims-too-large`.
  claimsTooLarge('claims-too-large'),

  /// `email-already-exists`.
  emailAlreadyExists('email-already-exists'),

  /// `email-not-found`.
  emailNotFound('email-not-found'),

  /// `forbidden-claim`.
  forbiddenClaim('forbidden-claim'),

  /// `id-token-expired`.
  idTokenExpired('id-token-expired'),

  /// `id-token-revoked`.
  idTokenRevoked('id-token-revoked'),

  /// `insufficient-permission`.
  insufficientPermission('insufficient-permission'),

  /// `internal-error`.
  internalError('internal-error'),

  /// `invalid-argument`.
  invalidArgument('invalid-argument'),

  /// `invalid-claims`.
  invalidClaims('invalid-claims'),

  /// `invalid-credential`.
  invalidCredential('invalid-credential'),

  /// `invalid-display-name`.
  invalidDisplayName('invalid-display-name'),

  /// `invalid-email`.
  invalidEmail('invalid-email'),

  /// `invalid-id-token`.
  invalidIdToken('invalid-id-token'),

  /// `invalid-page-token`.
  invalidPageToken('invalid-page-token'),

  /// `invalid-password`.
  invalidPassword('invalid-password'),

  /// `invalid-phone-number`.
  invalidPhoneNumber('invalid-phone-number'),

  /// `invalid-photo-url`.
  invalidPhotoUrl('invalid-photo-url'),

  /// `invalid-project-id`.
  invalidProjectId('invalid-project-id'),

  /// `invalid-service-account`.
  invalidServiceAccount('invalid-service-account'),

  /// `invalid-tenant-id`.
  invalidTenantId('invalid-tenant-id'),

  /// `invalid-uid`.
  invalidUid('invalid-uid'),

  /// `mismatching-tenant-id`.
  mismatchingTenantId('mismatching-tenant-id'),

  /// `missing-uid`.
  missingUid('missing-uid'),

  /// `network-error`.
  networkError('network-error'),

  /// `operation-not-allowed`.
  operationNotAllowed('operation-not-allowed'),

  /// `phone-number-already-exists`.
  phoneNumberAlreadyExists('phone-number-already-exists'),

  /// `project-not-found`.
  projectNotFound('project-not-found'),

  /// `quota-exceeded`.
  quotaExceeded('quota-exceeded'),

  /// `tenant-not-found`.
  tenantNotFound('tenant-not-found'),

  /// `uid-already-exists`.
  uidAlreadyExists('uid-already-exists'),

  /// `unauthorized-continue-uri`.
  unauthorizedContinueUri('unauthorized-continue-uri'),

  /// `user-disabled`.
  userDisabled('user-disabled'),

  /// `user-not-found`.
  userNotFound('user-not-found'),

  /// A code this version of the package does not list.
  unknown('unknown');

  const FirebaseAdminErrorCode(this.code);

  /// The code string, as in `FirebaseAdminException.code`.
  final String code;

  /// The value for the string [code], or [unknown].
  static FirebaseAdminErrorCode fromCode(String code) {
    for (final FirebaseAdminErrorCode value in values) {
      if (value.code == code) {
        return value;
      }
    }
    return unknown;
  }
}
