import 'dart:io';

import 'package:firebase_admin_sdk/app_check.dart';
import 'package:firebase_admin_sdk/auth.dart';
import 'package:firebase_admin_sdk/firebase_admin_sdk.dart';

/// Who sent a request, as far as its tokens prove.
final class Caller {
  /// A caller with the app id of its App Check token and the uid of its ID token.
  const Caller({this.appId, this.uid});

  /// The Firebase app id from the App Check token, or null when the request had none.
  final String? appId;

  /// The uid from the Firebase ID token, or null when nobody was signed in.
  final String? uid;

  @override
  String toString() => 'Caller(appId: $appId, uid: $uid)';
}

/// Thrown by a [CallerVerifier] when a token is not valid. [reason] is for the log of the relay: never send it
/// back to the caller.
final class CallerRejected implements Exception {
  /// A refusal for [reason].
  const CallerRejected(this.reason);

  /// Why the token was refused.
  final String reason;

  @override
  String toString() => 'CallerRejected: $reason';
}

/// Checks the tokens of a request.
abstract interface class CallerVerifier {
  /// The Firebase app id of a valid App Check [token]. Throws [CallerRejected] when it is not valid.
  Future<String> appIdOf(String token);

  /// The uid of a valid Firebase ID [token]. Throws [CallerRejected] when it is not valid.
  Future<String> uidOf(String token);
}

/// A [CallerVerifier] on Google's `firebase_admin_sdk`: `verifyToken` of `AppCheck` and `verifyIdToken` of
/// `Auth`.
///
/// Checking tokens needs no credential: the keys are public. A `FirebaseApp` with only a `projectId` in its
/// `AppOptions` works. [projectNumber] makes the App Check check exact: the issuer must be that project number
/// and the audience must hold `projects/<projectNumber>` (`firebase_admin_sdk` checks only the project id).
/// With [checkRevoked] the ID token check also looks the user up, which needs a credential with access to
/// Firebase Auth.
///
/// Each check is bounded by [timeout] (10 seconds): `firebase_admin_sdk` fetches the public keys without a
/// time limit, and a check that runs out of time is the relay's failure (503), not the caller's.
final class AdminCallerVerifier implements CallerVerifier {
  /// A verifier for the project of [app].
  ///
  /// `firebase_admin_sdk` skips the signature of ID tokens whenever `FIREBASE_AUTH_EMULATOR_HOST` is set in
  /// the environment, which would let anyone choose the user of a request: with it set, this throws an
  /// [ArgumentError] unless [allowEmulator] is set (for tests against the Auth emulator). [environment] stands
  /// for `Platform.environment` in tests. A [projectNumber] that is not a number throws too.
  AdminCallerVerifier(
    this.app, {
    this.projectNumber,
    this.checkRevoked = false,
    this.timeout = const Duration(seconds: 10),
    bool allowEmulator = false,
    Map<String, String>? environment,
  }) {
    if ((environment ?? Platform.environment)[_emulatorVariable] != null &&
        !allowEmulator) {
      throw ArgumentError(
        '$_emulatorVariable is set: firebase_admin_sdk then accepts unsigned ID tokens; pass '
        'allowEmulator: true only in tests.',
      );
    }
    final String? number = projectNumber;
    if (number != null && !RegExp(r'^\d{1,30}$').hasMatch(number)) {
      throw ArgumentError.value(
        number,
        'projectNumber',
        'Not a project number',
      );
    }
  }

  /// The app whose project the tokens must belong to.
  final FirebaseApp app;

  /// The project number, when known.
  final String? projectNumber;

  /// Whether ID tokens of revoked sessions and disabled users are refused (one more request per check).
  final bool checkRevoked;

  /// How long one token check may take, the fetch of the keys included.
  final Duration timeout;

  static const String _emulatorVariable = 'FIREBASE_AUTH_EMULATOR_HOST';

  @override
  Future<String> appIdOf(String token) async {
    final VerifyAppCheckTokenResponse response;
    try {
      response = await app.appCheck().verifyToken(token).timeout(timeout);
    } on FirebaseAppCheckException catch (e) {
      // The token's own faults; anything else (keys that cannot be fetched, a timeout) is the relay's: 503.
      // `code` is prefixed with the service: `app-check/invalid-argument`.
      if (_appCheckVerdicts.contains(
        e.code.substring(e.code.indexOf('/') + 1),
      )) {
        throw CallerRejected('App Check: ${e.code}');
      }
      rethrow;
    }
    final String? number = projectNumber;
    if (number != null &&
        (response.token.iss != '$_appCheckIssuer$number' ||
            !response.token.aud.contains('projects/$number'))) {
      throw const CallerRejected('App Check: wrong project number');
    }
    return response.appId;
  }

  @override
  Future<String> uidOf(String token) async {
    try {
      return (await app
              .auth()
              .verifyIdToken(token, checkRevoked: checkRevoked)
              .timeout(timeout))
          .uid;
    } on FirebaseAuthAdminException catch (e) {
      // Only verdicts about the token or the user are the caller's fault; anything else (keys, quota, the
      // permission of the relay's credential with checkRevoked) is the relay's, and becomes 503.
      if (_idTokenVerdicts.contains(e.errorCode)) {
        throw CallerRejected('ID token: ${e.code}');
      }
      rethrow;
    }
  }

  static const String _appCheckIssuer =
      'https://firebaseappcheck.googleapis.com/';

  static final Set<String> _appCheckVerdicts = <String>{
    AppCheckErrorCode.invalidArgument.code,
    AppCheckErrorCode.appCheckTokenExpired.code,
  };

  static const Set<AuthClientErrorCode> _idTokenVerdicts =
      <AuthClientErrorCode>{
        AuthClientErrorCode.invalidArgument,
        AuthClientErrorCode.idTokenExpired,
        AuthClientErrorCode.idTokenRevoked,
        AuthClientErrorCode.userDisabled,
        AuthClientErrorCode.userNotFound,
      };
}
