/// @docImport 'package:secure_flow/src/discovery.dart';
/// @docImport 'package:secure_flow/src/flows/apple_web_flow.dart';
/// @docImport 'package:secure_flow/src/flows/facebook_device_flow.dart';
library;

/// Why a flow did not return a result: the run's own failures (timeout, cancel, refusal, no
/// presenter). A flow's own errors (thrown by its parser) are rethrown as they are.
///
/// Not every failure of a flow is one of these, so an `on SecureFlowException` clause alone does
/// not catch them all. These sit outside it, each an [Exception] of its own:
/// [FacebookDeviceFailure], [AppleWebFailure], [ProviderAppException], [RecaptchaFailure] and
/// [OidcDiscoveryException], and the errors of a flow's parser.
///
/// Adding a subtype is a breaking change and ships only in a major release.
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
///
/// Also what a run on the loopback server ends with when something else took part in it (see
/// `SecureFlow.run`), and when it requires the check of the account and the system cannot make
/// it ([accountCheckUnavailable]).
final class SecureFlowRefused extends SecureFlowException {
  /// A refusal.
  const SecureFlowRefused(
    super.message, {
    this.accountCheckUnavailable = false,
  });

  /// True when the run was started with `SecureFlowAccountCheck.runWithAccountCheck` on a system
  /// that cannot tell which account a connection to the loopback server belongs to. The run
  /// ended before anything was shown, and it ends the same way every time on this system:
  /// running it again does not help. False for every other refusal.
  final bool accountCheckUnavailable;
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
/// presenters outside this package extend it (a `base` class: they cannot implement it and miss
/// the default of [kind]), so that callers such as `firebase_auth_providers_dart` can map it
/// without knowing the presenter.
///
/// [message] must never contain a token, a nonce or an authorization code.
abstract base class ProviderAppException implements Exception {
  /// For subclasses.
  const ProviderAppException();

  /// The Firebase provider id of the sign-in (`apple.com`).
  String get providerId;

  /// What happened, for a person.
  String get message;

  /// What kind of failure it is; [ProviderAppExceptionKind.other] unless a subclass says more.
  ProviderAppExceptionKind get kind => ProviderAppExceptionKind.other;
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
