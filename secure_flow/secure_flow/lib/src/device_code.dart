import 'dart:async';

import 'package:secure_flow/src/presenter.dart';

/// What the person needs to approve a device sign-in on another device (a phone, a laptop): the
/// page to open and the code to type there. It holds nothing secret: the device code the app
/// polls with, and every token, stay inside the flow.
final class DeviceCode {
  /// A code to show.
  const DeviceCode({
    required this.userCode,
    required this.verificationUri,
    required this.expiresIn,
  });

  /// The short code the person types on [verificationUri].
  final String userCode;

  /// The page where the person types [userCode] (an `https` URL).
  final Uri verificationUri;

  /// How long the code stays valid after it was issued.
  final Duration expiresIn;

  /// [verificationUri] with the code in its `user_code` query parameter, for a QR code or a link:
  /// the person then only confirms. Facebook documents this form for its device page
  /// (`https://www.facebook.com/device?user_code=<code>`).
  Uri get verificationUriWithCode => verificationUri.replace(
    queryParameters: <String, String>{
      ...verificationUri.queryParameters,
      'user_code': userCode,
    },
  );

  /// The person's instruction: the page and the code.
  @override
  String toString() =>
      'Open $verificationUri on any device and enter the code $userCode.';
}

/// A presenter that shows a [DeviceCode] to the person; the flow polls the provider until the
/// person approves, the provider answers with an error, or the code expires. `ConsolePresenter`
/// is one (it writes one line to the terminal); [DeviceCodeCallbackPresenter] hands the code to
/// the app.
abstract interface class DeviceCodePresenter implements SecurePresenter {
  /// Shows [code]. Its errors end the flow and are rethrown by `SecureFlow.run`. It may return
  /// before the person is done; the flow waits for the provider.
  FutureOr<void> showDeviceCode(DeviceCode code);
}

/// Shows a [DeviceCode] with a function the app supplies (a dialog, a QR code, a line in a log
/// window). Kind [SecurePresenterKind.other]: the surface is the app's own.
final class DeviceCodeCallbackPresenter implements DeviceCodePresenter {
  /// A presenter that shows codes with [show].
  const DeviceCodeCallbackPresenter(
    FutureOr<void> Function(DeviceCode code) show,
  ) : _show = show;

  final FutureOr<void> Function(DeviceCode code) _show;

  @override
  SecurePresenterKind get kind => SecurePresenterKind.other;

  @override
  FutureOr<void> showDeviceCode(DeviceCode code) => _show(code);
}
