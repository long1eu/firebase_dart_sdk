// How the loopback server treats the connections of a run. Pure Dart, so that a package that
// compiles on the web can name it; not exported.

import 'dart:async';

/// The account behind a connection to the loopback server, as far as the system tells.
enum PeerOwner {
  /// This program's own account (its effective user id), the administrator (user id 0, who owns
  /// the machine anyway), or a system on which another account cannot read the launch address
  /// (Windows, Android, iOS).
  own,

  /// Another account, a connection the system does not list for this account, or a connection
  /// that does not come from a loopback address ([isLoopbackPeer]).
  foreign,

  /// The system could not tell (no `/proc/net`, no working `lsof`, another system).
  unknown,
}

/// Looks up the owner of the client end of a connection: [peer] and [peerPort] are the client's
/// address (as text: `127.0.0.1`, `::1`) and port, [localPort] is the port of the loopback
/// server.
typedef PeerOwnerLookup =
    Future<PeerOwner> Function(String peer, int peerPort, int localPort);

/// The message of the `SecureFlowRefused` a run ends with, before anything is shown, when it
/// requires the check of the account (`SecureFlow.run` with `requireAccountCheck`) and the system
/// cannot make it. That error has `SecureFlowRefused.accountCheckUnavailable` set.
const String peerCheckUnavailableMessage =
    'This system cannot tell which account a connection to the loopback server belongs to, '
    'and this flow runs only where it can.';

/// Whether [address] (as text) is a loopback address a client of the loopback server connects
/// from: exactly `127.0.0.1`, `::1` or the IPv4-mapped `::ffff:127.0.0.1`, compared by value, so
/// in any spelling.
///
/// The server listens on 127.0.0.1 and ::1 only, and a browser that opens one of them connects
/// from the same address. A client can choose another source address of the machine (its LAN
/// address; on Linux anything in 127.0.0.0/8) and still reach the server; the tables the account
/// is read from are then searched in vain, so such a connection counts as another account's
/// before any lookup.
bool isLoopbackPeer(String address) {
  final List<int>? bytes = _addressBytes(address);
  if (bytes == null) {
    return false;
  }
  if (bytes.length == 4) {
    return bytes[0] == 127 && bytes[1] == 0 && bytes[2] == 0 && bytes[3] == 1;
  }
  for (int i = 0; i < 10; i++) {
    if (bytes[i] != 0) {
      return false;
    }
  }
  if (bytes[10] == 0 && bytes[11] == 0) {
    return bytes[12] == 0 && bytes[13] == 0 && bytes[14] == 0 && bytes[15] == 1;
  }
  return bytes[10] == 0xff &&
      bytes[11] == 0xff &&
      bytes[12] == 127 &&
      bytes[13] == 0 &&
      bytes[14] == 0 &&
      bytes[15] == 1;
}

/// The 4 or 16 bytes of the numeric address [text], or null when it is not one. A zone
/// (`::1%lo0`) is not accepted: the loopback addresses have none.
List<int>? _addressBytes(String text) {
  try {
    return text.contains(':')
        ? Uri.parseIPv6Address(text)
        : Uri.parseIPv4Address(text);
  } on FormatException {
    return null;
  }
}

/// Settings of the runs on the loopback server that start inside [run]. They travel in the zone,
/// so that no public API carries them: the tests replace the lookup and the times.
final class LoopbackSettings {
  /// Settings; what is left out keeps the value of the settings around it.
  const LoopbackSettings({this.peerOwner, this.launchGrace, this.launchHold});

  /// The settings of the current zone; empty ones outside every [run].
  static LoopbackSettings get current =>
      Zone.current[_zoneKey] as LoopbackSettings? ?? const LoopbackSettings();

  static final Object _zoneKey = Object();

  /// For the tests of a whole file, which answer at once and would wait out the hold in every
  /// run: replaces the default of [launchHold] where no settings of a zone give one. Never set
  /// in an app.
  static Duration? launchHoldOfTests;

  /// Tells which account a connection belongs to; null for the lookup of the system.
  final PeerOwnerLookup? peerOwner;

  /// How long an answer is held when the account of a connection is unknown; null for the
  /// default.
  final Duration? launchGrace;

  /// How long an answer is held in every run, whatever the account of its connections; null
  /// for the default.
  final Duration? launchHold;

  /// Runs [body] with these settings on top of the current ones.
  R run<R>(R Function() body) {
    final LoopbackSettings outer = current;
    return runZoned(
      body,
      zoneValues: <Object, Object>{
        _zoneKey: LoopbackSettings(
          peerOwner: peerOwner ?? outer.peerOwner,
          launchGrace: launchGrace ?? outer.launchGrace,
          launchHold: launchHold ?? outer.launchHold,
        ),
      },
    );
  }
}
