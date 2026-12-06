import 'package:_firebase_transport_dart/_firebase_transport_dart.dart'
    show isLoopbackHost;
import 'package:firebase_app_dart/internal.dart';

/// Warns, once for a Firestore instance, when its requests carry a token (the ID token or the App Check token) over a
/// connection without TLS to a host that is not this machine: a remote emulator or a proxy the app configured with
/// `sslEnabled: false`. An App Check session token can be replayed for its lifetime against every product of the
/// project. The request is not refused.
class ClearTextTokenWarning {
  ClearTextTokenWarning._();

  /// The warning for a connection to [host], or null when there is nothing to warn of: [sslEnabled] is true or [host]
  /// is this machine.
  static ClearTextTokenWarning? forConnection({
    required String host,
    required bool sslEnabled,
  }) => sslEnabled || isLoopbackHost(host) ? null : ClearTextTokenWarning._();

  /// The text of the warning. It names no host, no token and no error.
  static const String message =
      'Firestore sends the ID token and the App Check token in clear text to a host that is not this machine '
      '(sslEnabled is false).';

  bool _warned = false;

  /// Called when a request is about to carry a token; logs the warning the first time.
  void tokensSent() {
    if (!_warned) {
      _warned = true;
      Log.w('Firestore', message);
    }
  }
}
