// How the loopback server treats the connections of a run. Pure Dart, so that a package that
// compiles on the web can name it; not exported.

import 'dart:async';

/// The account behind a connection to the loopback server, as far as the system tells.
enum PeerOwner {
  /// This program's own account (its effective user id), or a system on which another account
  /// cannot read the launch address (Windows, Android, iOS).
  own,

  /// Another account, or a connection the system does not list for this account.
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
/// requires the check of the account ([LoopbackSettings.requirePeerCheck]) and the system cannot
/// make it.
const String peerCheckUnavailableMessage =
    'This system cannot tell which account a connection to the loopback server belongs to, '
    'and this flow runs only where it can.';

/// Settings of the runs on the loopback server that start inside [run]. They travel in the zone,
/// so that no public API carries them: the tests replace the lookup and the time, and a caller
/// whose flow must not complete on an unchecked connection (a link of an account) requires the
/// check.
final class LoopbackSettings {
  /// Settings; what is left out keeps the value of the settings around it.
  const LoopbackSettings({
    this.peerOwner,
    this.launchGrace,
    this.requirePeerCheck,
  });

  /// The settings of the current zone; empty ones outside every [run].
  static LoopbackSettings get current =>
      Zone.current[_zoneKey] as LoopbackSettings? ?? const LoopbackSettings();

  static final Object _zoneKey = Object();

  /// Tells which account a connection belongs to; null for the lookup of the system.
  final PeerOwnerLookup? peerOwner;

  /// How long an answer is held when the account of a connection is unknown; null for the
  /// default.
  final Duration? launchGrace;

  /// When true, a run does not start unless a connection of this program itself is recognised
  /// as its own (it fails with [peerCheckUnavailableMessage] before anything is shown), and a
  /// connection whose account is unknown ends the run instead of being held.
  final bool? requirePeerCheck;

  /// Runs [body] with these settings on top of the current ones.
  R run<R>(R Function() body) {
    final LoopbackSettings outer = current;
    return runZoned(
      body,
      zoneValues: <Object, Object>{
        _zoneKey: LoopbackSettings(
          peerOwner: peerOwner ?? outer.peerOwner,
          launchGrace: launchGrace ?? outer.launchGrace,
          requirePeerCheck: requirePeerCheck ?? outer.requirePeerCheck,
        ),
      },
    );
  }
}
