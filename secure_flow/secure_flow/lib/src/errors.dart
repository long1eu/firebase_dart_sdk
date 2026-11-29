/// @docImport 'package:secure_flow/src/flows/apple_web_flow.dart';
/// @docImport 'package:secure_flow/src/flows/facebook_device_flow.dart';
library;

/// Why a flow did not return a result: the run's own (timeout, cancel, refusal, no presenter), the
/// failures of the flows that talk to a provider ([FacebookDeviceFailure], [AppleWebFailure]) and
/// of provider apps ([ProviderAppException]). The errors a flow's parser throws are rethrown as
/// they are.
///
/// The messages never contain the state, the path, a token or a site key of the flow.
sealed class SecureFlowException implements Exception {
  const SecureFlowException(this.message);

  /// What happened, for a person.
  final String message;

  @override
  String toString() => '$runtimeType: $message';
}

/// No answer came back within the timeout of `SecureFlow.run`.
final class SecureFlowTimeout extends SecureFlowException {
  /// A timeout after [timeout]; [hint] says what may help (for example an `ssh -L` forward).
  const SecureFlowTimeout(super.message, {required this.timeout, this.hint});

  /// How long the presenter waited.
  final Duration timeout;

  /// What may help next time, or null. Already part of [message].
  final String? hint;
}

/// The flow was cancelled: the `cancel` future given to `SecureFlow.run` completed before an
/// answer came back, or the person cancelled in a provider app (closed the Sign in with Apple
/// sheet, for example), which the presenter reports with this error and its own message.
final class SecureFlowCancelled extends SecureFlowException {
  /// A cancelled flow.
  const SecureFlowCancelled([super.message = 'The app cancelled the flow.']);
}

/// The flow does not accept the presenter it was given: its kind is not one the flow ranks (a web
/// view for OAuth, which RFC 8252 forbids), or the flow cannot drive it (a provider app for another
/// provider). The caller decides what to do; nothing falls
/// back on its own.
final class SecureFlowRefused extends SecureFlowException {
  /// A refusal.
  const SecureFlowRefused(super.message);
}

/// No presenter of the environment fits the flow (see `SecureFlow.choosePresenter`): pass one.
final class SecureFlowNoPresenter extends SecureFlowException {
  /// No default presenter.
  const SecureFlowNoPresenter(super.message);
}

/// What kind of [ProviderAppException] happened, coarsely, for callers that map it to their own
/// errors without knowing the presenter. Callers may switch on it exhaustively: a new kind comes
/// only in a breaking version.
enum ProviderAppExceptionKind {
  /// The ID token does not carry the nonce of the request (or carries none).
  nonceMismatch,

  /// The request was not valid (no hashed nonce, a hash that does not match the raw nonce, a scope
  /// the provider does not know): a mistake of the caller.
  invalidRequest,

  /// Anything else.
  other,
}

/// An error of a provider app (a `ProviderAppPresenter`) that is neither a cancel nor a refusal:
/// presenters outside this package extend it (the one subtype of [SecureFlowException] that
/// others may extend), so that callers such as `firebase_auth_providers_dart` can map it
/// without knowing the presenter.
///
/// [message] must never contain a token, a nonce or an authorization code.
abstract class ProviderAppException extends SecureFlowException {
  /// For subclasses; [message] is what happened, for a person.
  const ProviderAppException(super.message);

  /// The Firebase provider id of the sign-in (`apple.com`).
  String get providerId;

  /// What kind of failure it is; [ProviderAppExceptionKind.other] unless a subclass says more.
  ProviderAppExceptionKind get kind => ProviderAppExceptionKind.other;
}

/// Why a [FacebookDeviceFailure] happened.
enum FacebookDeviceFailureReason {
  /// The request failed: no connection, TLS, a reset, a body that broke off, or no answer within
  /// [facebookDeviceRequestTimeout]. An [Error] of the HTTP layer (the [UnsupportedError] of the
  /// web without a `post`) is rethrown as it is.
  network,

  /// Facebook answered with an HTTP error status and no error object of its own.
  status,

  /// The answer is not a JSON object, is larger than [maxFacebookDeviceResponseBytes], or lacks a
  /// field the flow needs (a code, an access token, an `https` verification URL).
  response,

  /// Facebook answered "Invalid API method" (error code 3): Login from Devices is off. Turn on
  /// Facebook Login, Settings, Login from Devices in the Meta app dashboard.
  deviceLoginDisabled,

  /// Facebook refused the request with another error: a wrong app id or client token, a scope
  /// the app may not ask for, ... ([FacebookDeviceFailure.errorCode] and
  /// [FacebookDeviceFailure.errorSubcode] say which). Facebook documents no error for a person who
  /// declines; whatever it answers then lands here, or the code expires.
  refused,
}

/// A [FacebookDeviceFlow] could not get an access token. An expired code is a [SecureFlowTimeout]
/// and the app's cancel a [SecureFlowCancelled]; everything else is this.
///
/// The message never contains the client token, the device code, an access token, or the body of
/// an answer; it holds the HTTP status and Facebook's numeric error codes only.
final class FacebookDeviceFailure extends SecureFlowException {
  /// A failure for [reason], described by [message].
  const FacebookDeviceFailure(
    this.reason,
    super.message, {
    this.statusCode,
    this.errorCode,
    this.errorSubcode,
  });

  /// What went wrong.
  final FacebookDeviceFailureReason reason;

  /// The HTTP status of the answer, or null when none came.
  final int? statusCode;

  /// The `code` of Facebook's error object, or null.
  final int? errorCode;

  /// The `error_subcode` of Facebook's error object, or null.
  final int? errorSubcode;

  @override
  String toString() => 'FacebookDeviceFailure(${reason.name}): $message';
}

/// Why an [AppleWebFailure] happened.
enum AppleWebFailureReason {
  /// The answer has no ID token, or the ID token is not a JWT whose claims can be read.
  response,

  /// Apple answered with an error other than the person's cancel ([AppleWebFailure.serverCode]).
  refused,

  /// The ID token is not for this request: its issuer is not Apple's, its audience is not the
  /// Services ID, or it expired.
  claims,

  /// The ID token carries no nonce, or another one than the hashed nonce of this flow.
  nonceMismatch,
}

/// An [AppleWebFlow] got an answer it cannot use. The person's cancel is a [SecureFlowCancelled]
/// instead.
///
/// The message never contains a token, a code, a nonce or the body of the answer; it holds at most
/// Apple's short error code.
final class AppleWebFailure extends SecureFlowException {
  /// A failure for [reason], described by [message].
  const AppleWebFailure(this.reason, super.message, {this.serverCode});

  /// What went wrong.
  final AppleWebFailureReason reason;

  /// Apple's error code, when Apple answered with one that looks like a code; null otherwise.
  final String? serverCode;

  @override
  String toString() => 'AppleWebFailure(${reason.name}): $message';
}

/// Why a [RecaptchaFailure] happened.
enum RecaptchaFailureReason {
  /// Google's script did not load (blocked, offline, refused by the page's content security
  /// policy).
  scriptLoad,

  /// Google's script did not call back within the presenter's load timeout.
  loadTimeout,

  /// The widget reported an error (its `error-callback`; usually the network), or reCAPTCHA
  /// Enterprise refused to make a token.
  widget,

  /// The presenter returned an empty token.
  noToken,

  /// A newer check of the same presenter replaced this one while it waited.
  superseded,
}

/// A reCAPTCHA presenter could not produce a token. Not a [SecureFlowException]: it comes from the
/// presenter (a widget in the app's page), not from the run of the flow, and `SecureFlow.run`
/// rethrows it as it is.
///
/// The message never contains a site key or a token.
final class RecaptchaFailure implements Exception {
  /// A failure for [reason], described by [message].
  const RecaptchaFailure(this.reason, this.message);

  /// What went wrong.
  final RecaptchaFailureReason reason;

  /// What happened, for a person.
  final String message;

  @override
  String toString() => 'RecaptchaFailure(${reason.name}): $message';
}
