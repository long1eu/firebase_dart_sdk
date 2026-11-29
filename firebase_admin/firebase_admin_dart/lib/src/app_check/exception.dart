import '../exception.dart';

/// Why `FirebaseAppCheckAdmin.verifyToken` refused a token, see [InvalidAppCheckTokenException.reason].
///
/// New values may be added in any minor release: a `switch` over this enum needs a `default` (or wildcard)
/// branch.
enum InvalidAppCheckTokenReason {
  /// The token is empty or too long, is not a JWT, or its parts are not well-formed.
  malformed,

  /// The token has no signature (`alg: none`).
  unsigned,

  /// The algorithm is not RS256, the type is not JWT, or there is no `kid`.
  badHeader,

  /// The `kid` matches no current App Check public key.
  unknownKey,

  /// The signature does not match.
  badSignature,

  /// The `iss` is not the App Check issuer of the project.
  wrongIssuer,

  /// The `aud` does not hold the project.
  wrongAudience,

  /// The `sub` (the app id) is missing or empty.
  missingSubject,

  /// `exp`, `iat` or `nbf` is not a time, or `exp` is not after `iat`.
  badTimes,

  /// The token was issued in the future or is not valid yet.
  notYetValid,
}

/// Thrown when `FirebaseAppCheckAdmin.verifyToken` refuses a token or cannot check it.
///
/// It extends [FirebaseAdminException] with the [plugin] `app-check`: it prints as
/// `[app-check/app-check-token-expired] ...`. It is sealed, so a `switch` over the three kinds is exhaustive:
///
/// | Kind | Code | Meaning |
/// | --- | --- | --- |
/// | [InvalidAppCheckTokenException] | `invalid-argument` | the token is not valid, see its `reason` |
/// | [ExpiredAppCheckTokenException] | `app-check-token-expired` | the token has expired |
/// | [AppCheckKeysUnavailableException] | `internal-error` | the public keys could not be fetched or read |
///
/// ```dart
/// import 'package:firebase_admin_dart/app_check.dart';
///
/// Future<bool> accepts(FirebaseAdminApp app, String token) async {
///   try {
///     await app.appCheck().verifyToken(token);
///     return true;
///   } on FirebaseAppCheckAdminException catch (e) {
///     return switch (e) {
///       InvalidAppCheckTokenException() => false,
///       ExpiredAppCheckTokenException() => false,
///       AppCheckKeysUnavailableException() => throw e, // not the caller's fault: answer 5xx
///     };
///   }
/// }
/// ```
///
/// [message] never contains the token.
///
/// Adding a subtype is a breaking change and ships only in a major release.
sealed class FirebaseAppCheckAdminException extends FirebaseAdminException {
  const FirebaseAppCheckAdminException._({
    required super.code,
    required super.message,
    super.httpStatus,
  }) : super(plugin: 'app-check');
}

/// The token is not valid (code `invalid-argument`): [reason] says which check failed.
final class InvalidAppCheckTokenException
    extends FirebaseAppCheckAdminException {
  /// Creates an exception for [reason] with [message]. The package creates them; you need this only in tests.
  const InvalidAppCheckTokenException({
    required this.reason,
    required super.message,
  }) : super._(code: 'invalid-argument');

  /// The check that failed.
  final InvalidAppCheckTokenReason reason;
}

/// The token has expired (code `app-check-token-expired`).
final class ExpiredAppCheckTokenException
    extends FirebaseAppCheckAdminException {
  /// Creates the exception. The package creates them; you need this only in tests.
  const ExpiredAppCheckTokenException()
    : super._(
        code: 'app-check-token-expired',
        message: 'The App Check token has expired.',
      );
}

/// The App Check public keys could not be fetched or read (code `internal-error`): not the caller's fault.
final class AppCheckKeysUnavailableException
    extends FirebaseAppCheckAdminException {
  /// Creates an exception with [message] and the [httpStatus] of the answer, if there was one. The package
  /// creates them; you need this only in tests.
  const AppCheckKeysUnavailableException({
    required super.message,
    super.httpStatus,
  }) : super._(code: 'internal-error');
}
