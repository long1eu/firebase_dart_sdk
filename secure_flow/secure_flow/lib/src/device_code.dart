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
    this.appName,
  });

  /// What to tell the person next to a code. A device code can be phished: someone else starts a
  /// sign-in and sends its code with the provider's real page (RFC 8628, section 5.4). Whoever
  /// approves that code signs the sender in to their account.
  static const String caution =
      'Enter a code only if you asked for it yourself, just now.';

  /// The short code the person types on [verificationUri].
  final String userCode;

  /// The page where the person types [userCode] (an `https` URL).
  final Uri verificationUri;

  /// How long the code stays valid after it was issued.
  final Duration expiresIn;

  /// The name of the app the person signs in to, as the app gave it to the flow
  /// (`FacebookDeviceFlow(appName:)`), or null. Show it next to the code: the provider's page
  /// names the app too, and the person can compare the two.
  final String? appName;

  /// [verificationUri] with the code in its `user_code` query parameter, for a QR code or a link:
  /// the person then only confirms. Facebook documents this form for its device page
  /// (`https://www.facebook.com/device?user_code=<code>`).
  Uri get verificationUriWithCode => verificationUri.replace(
    queryParameters: <String, String>{
      ...verificationUri.queryParameters,
      'user_code': userCode,
    },
  );

  /// The person's instruction: the page, the code, the app when there is an [appName], and
  /// always the [caution].
  @override
  String toString() => switch (appName) {
    null =>
      'Open $verificationUri on any device and enter the code $userCode. $caution',
    final String appName =>
      'Open $verificationUri on any device and enter the code $userCode to sign in to '
          '$appName. $caution',
  };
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
