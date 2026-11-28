import 'package:secure_flow/secure_flow.dart'
    show ProviderAppException, ProviderAppExceptionKind;

/// Why a [ProviderAppSignInException] happened. Shared by the presenters of this package, so that a
/// new provider adds no new error type.
enum ProviderAppFailureReason {
  /// Another sign-in is still on screen: the native side shows one sign-in at a time, and the
  /// sheet of an earlier, cancelled sign-in may stay until the person closes it where the provider
  /// has no API to close it.
  busy,

  /// The app has no window to show the sign-in on.
  noWindow,

  /// The request was not valid: no hashed nonce, a value that is not a SHA-256 hash, or a scope the
  /// provider does not know.
  invalidRequest,

  /// The provider's answer was not usable: no ID token, or one that is not a JWT.
  invalidResponse,

  /// The ID token does not carry the hashed nonce of the request: it was not issued for this sign-in.
  nonceMismatch,

  /// The provider did not handle the request (for Apple, `ASAuthorizationError.notHandled`).
  notHandled,

  /// The provider's SDK reported a failure (for Apple, `ASAuthorizationError.failed`).
  failed,

  /// The request needed interaction the app did not allow (for Apple,
  /// `ASAuthorizationError.notInteractive`).
  notInteractive,

  /// The native side is missing (`MissingPluginException`): the app was not rebuilt after the
  /// package was added, or the platform has no implementation.
  missingPlugin,

  /// Anything else (for Apple, `ASAuthorizationError.unknown`, which is also what a missing
  /// entitlement or a device without an Apple Account gives).
  unknown,
}

/// A provider app of this package could not sign in. Not a `SecureFlowException`: it comes from the
/// presenter, and `SecureFlow.run` rethrows it as it is. It is a [ProviderAppException] whose
/// [kind] `firebase_auth_providers_dart` maps to a `FirebaseAuthException`
/// (`missing-or-invalid-nonce`, `argument-error` or `internal-error`). A cancel is a
/// `SecureFlowCancelled` instead, and a presenter that cannot run here is a `SecureFlowRefused`.
///
/// The message is written by this package from [reason]: it never contains a token, a nonce, an
/// authorization code or text of the native side.
final class ProviderAppSignInException extends ProviderAppException {
  /// A failure of the sign-in with [providerId] for [reason]. [nativeCode] is the numeric code of the
  /// native error, when there was one.
  ProviderAppSignInException(this.providerId, this.reason, {this.nativeCode})
    : message = _message(reason, nativeCode);

  /// The Firebase provider id (`apple.com`, ...).
  @override
  final String providerId;

  /// What went wrong.
  final ProviderAppFailureReason reason;

  /// The numeric code of the native error (an `ASAuthorizationError.Code` for Apple), or null.
  final int? nativeCode;

  /// [ProviderAppExceptionKind.nonceMismatch] and [ProviderAppExceptionKind.invalidRequest] for
  /// those reasons, [ProviderAppExceptionKind.other] for the rest.
  @override
  ProviderAppExceptionKind get kind => switch (reason) {
    ProviderAppFailureReason.nonceMismatch =>
      ProviderAppExceptionKind.nonceMismatch,
    ProviderAppFailureReason.invalidRequest =>
      ProviderAppExceptionKind.invalidRequest,
    _ => ProviderAppExceptionKind.other,
  };

  /// What happened, for a person.
  @override
  final String message;

  static String _message(ProviderAppFailureReason reason, int? nativeCode) {
    final String text = switch (reason) {
      ProviderAppFailureReason.busy =>
        'Another sign-in is still on screen; close it and try again.',
      ProviderAppFailureReason.noWindow =>
        'The app has no window to show the sign-in on.',
      ProviderAppFailureReason.invalidRequest =>
        'The sign-in request is not valid.',
      ProviderAppFailureReason.invalidResponse =>
        'The provider returned no usable ID token.',
      ProviderAppFailureReason.nonceMismatch =>
        'The ID token was not issued for this sign-in (its nonce does not match).',
      ProviderAppFailureReason.notHandled =>
        'The provider did not handle the sign-in.',
      ProviderAppFailureReason.failed => 'The provider reported a failure.',
      ProviderAppFailureReason.notInteractive =>
        'The sign-in needed interaction that was not allowed.',
      ProviderAppFailureReason.missingPlugin =>
        'The native part of secure_flow_flutter is missing: rebuild the app.',
      ProviderAppFailureReason.unknown =>
        'The sign-in failed. A missing capability or entitlement, or a device without an '
            'account of the provider, also ends here.',
    };
    return nativeCode == null ? text : '$text (native code $nativeCode)';
  }

  @override
  String toString() =>
      'ProviderAppSignInException($providerId, ${reason.name}): $message';
}
