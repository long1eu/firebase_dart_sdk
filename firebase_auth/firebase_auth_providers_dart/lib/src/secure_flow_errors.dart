// How the errors of secure_flow become the errors of this package. Not exported.

import 'package:secure_flow/secure_flow.dart';
// The settings of the loopback server are not part of the public API of secure_flow.
// ignore: implementation_imports
import 'package:secure_flow/src/loopback_settings.dart';

import 'auth_exception.dart';

/// Runs [flow] with [presenter] (or the best presenter of [environment] when null, see
/// [SecureFlow.run]) and turns the errors of `secure_flow` into a [FirebaseAuthException]
/// ([secureFlowErrorsToAuth] with [timeoutMessage]).
Future<T> runSecureFlow<T>(
  SecureFlow<T> flow, {
  required SecurePresenter? presenter,
  required SecureEnvironment? environment,
  required Duration timeout,
  required String timeoutMessage,
  Future<void>? cancel,
}) => secureFlowErrorsToAuth(
  () => flow.run(
    presenter: presenter,
    environment: environment,
    timeout: timeout,
    cancel: cancel,
  ),
  timeoutMessage: timeoutMessage,
);

/// Runs [body] and turns the errors of `secure_flow` into a [FirebaseAuthException]:
///
/// * a timeout into `timeout`, with [timeoutMessage] (plus the presenter's hint);
/// * a cancel (by the app, or by the person in a provider app) into `user-cancelled`;
/// * a [SecureFlowNoPresenter] (no presenter of the environment fits the flow) into
///   `operation-not-supported-in-this-environment`, the code of the JS SDK for an operation the
///   environment cannot run;
/// * a [SecureFlowRefused] (the flow does not accept the presenter it was given) into
///   `argument-error`, the code of the JS SDK for an argument of the wrong kind (a provider that
///   is not an OAuth provider passed to `signInWithPopup`): the presenter is an argument of the
///   caller;
/// * a [RecaptchaFailure] of an in-page widget into the codes of the JS SDK's reCAPTCHA loader:
///   `internal-error` when Google's script did not load, `network-request-failed` when it did not
///   load in time or the widget reported an error, `missing-app-credential` for no token, and
///   `cancelled` for a check that a newer one of the same presenter replaced;
/// * a [ProviderAppException] (a provider app that failed, such as Sign in with Apple of
///   `secure_flow_flutter`) by its kind: a nonce mismatch into `missing-or-invalid-nonce`, an
///   invalid request into `argument-error` (as for the loopback flow), anything else into
///   `internal-error`; with the presenter's message;
/// * a [FacebookDeviceFailure] into `network-request-failed` (Facebook could not be reached) or
///   `invalid-oauth-response` (Facebook refused the request, Login from Devices is off, or the
///   answer is unusable; the message says which);
/// * an [AppleWebFailure] into `missing-or-invalid-nonce` (the ID token does not carry the nonce)
///   or `invalid-oauth-response` (no token, a token of another issuer or audience or an expired
///   one, or another error of Apple).
///
/// The last six keep the original error as [FirebaseAuthException.cause]. Other errors (of the
/// presenter itself) are rethrown as they are.
Future<T> secureFlowErrorsToAuth<T>(
  Future<T> Function() body, {
  String timeoutMessage = 'No reCAPTCHA token came back in time.',
}) async {
  try {
    return await body();
  } on SecureFlowTimeout catch (e) {
    final String? hint = e.hint;
    throw FirebaseAuthException(
      code: 'timeout',
      message: hint == null ? timeoutMessage : '$timeoutMessage $hint',
    );
  } on SecureFlowCancelled {
    throw const FirebaseAuthException(
      code: 'user-cancelled',
      message: 'The sign-in was cancelled.',
    );
  } on SecureFlowNoPresenter catch (e, stackTrace) {
    _rethrowAs(
      'operation-not-supported-in-this-environment',
      e.message,
      e,
      stackTrace,
    );
  } on SecureFlowRefused catch (e, stackTrace) {
    _rethrowAs('argument-error', e.message, e, stackTrace);
  } on ProviderAppException catch (e, stackTrace) {
    final String code = switch (e.kind) {
      ProviderAppExceptionKind.nonceMismatch => 'missing-or-invalid-nonce',
      ProviderAppExceptionKind.invalidRequest => 'argument-error',
      // `other`, and a kind added in a later secure_flow.
      _ => 'internal-error',
    };
    _rethrowAs(code, e.message, e, stackTrace);
  } on RecaptchaFailure catch (e, stackTrace) {
    final String code = switch (e.reason) {
      RecaptchaFailureReason.loadTimeout ||
      RecaptchaFailureReason.widget => 'network-request-failed',
      RecaptchaFailureReason.noToken => 'missing-app-credential',
      RecaptchaFailureReason.superseded => 'cancelled',
      // scriptLoad, and a reason added in a later secure_flow.
      _ => 'internal-error',
    };
    _rethrowAs(code, e.message, e, stackTrace);
  } on FacebookDeviceFailure catch (e, stackTrace) {
    final String code = switch (e.reason) {
      FacebookDeviceFailureReason.network => 'network-request-failed',
      // status, response, deviceLoginDisabled, refused, and a reason added in a later secure_flow.
      _ => 'invalid-oauth-response',
    };
    _rethrowAs(code, e.message, e, stackTrace);
  } on AppleWebFailure catch (e, stackTrace) {
    final String code = switch (e.reason) {
      AppleWebFailureReason.nonceMismatch => 'missing-or-invalid-nonce',
      // response, refused, claims, and a reason added in a later secure_flow.
      _ => 'invalid-oauth-response',
    };
    _rethrowAs(code, e.message, e, stackTrace);
  }
}

Never _rethrowAs(
  String code,
  String message,
  Object cause,
  StackTrace stackTrace,
) => Error.throwWithStackTrace(
  FirebaseAuthException(code: code, message: message, cause: cause),
  stackTrace,
);

/// The message of the `operation-not-supported-in-this-environment` a link through the loopback
/// server ends with where the account of a connection cannot be checked.
const String linkNeedsConnectionCheckMessage =
    'Linking through the browser is refused on this system: it cannot be verified that the '
    'connection to the local sign-in server comes from your own account, so another account of '
    'this computer could link its identity to yours. Sign in with the provider first, then link '
    'from a session where the check works (macOS with /usr/sbin/lsof, Linux with a readable '
    '/proc/net) or is not needed (Windows, Android, iOS).';

/// Runs [body], a link of a provider to the signed-in user, so that a flow on the loopback
/// server inside it starts only where the system tells which account a connection belongs to,
/// and accepts connections of this program's own account only.
///
/// A sign-in that another account of the computer completes signs the app in to that account's
/// identity, which the person sees. A link it completes adds its identity to the person's
/// account, for good and without a sign. So where the check cannot be made (the loopback server
/// would only hold the answer for a time), the link throws
/// `operation-not-supported-in-this-environment` with [linkNeedsConnectionCheckMessage] before
/// anything is shown. A flow that does not use the loopback server (a provider app) is not
/// affected.
Future<T> withCheckedLoopbackConnections<T>(Future<T> Function() body) async {
  try {
    return await const LoopbackSettings(requirePeerCheck: true).run(body);
  } on FirebaseAuthException catch (e, stackTrace) {
    final Object? cause = e.cause;
    if (cause is SecureFlowRefused &&
        cause.message == peerCheckUnavailableMessage) {
      Error.throwWithStackTrace(
        const FirebaseAuthException(
          code: 'operation-not-supported-in-this-environment',
          message: linkNeedsConnectionCheckMessage,
        ),
        stackTrace,
      );
    }
    rethrow;
  }
}
