// Which account owns the other end of a connection to the loopback server. Needs dart:io; not
// exported.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:secure_flow/src/loopback_settings.dart';

/// The lookup of this system.
///
/// * A [peerAddress] that is not a loopback address ([isLoopbackPeer]) is [PeerOwner.foreign] on
///   every system, before any lookup.
/// * Linux: the row of the client's socket in `/proc/net/tcp` or `/proc/net/tcp6` ([procNetOwner]),
///   compared with the effective user id of `/proc/self/status`.
/// * macOS: `/usr/sbin/lsof` on the client's port ([lsofOwner]), compared with the output of
///   `/usr/bin/id -u`.
/// * Windows: [PeerOwner.own] without a lookup. An account there cannot read the arguments of
///   another account's processes without administrator rights, so the launch address stays with
///   the person.
/// * Android and iOS: [PeerOwner.own] without a lookup. The browser is opened through the system
///   (an intent, `UIApplication`, an authentication session), not by a process with the address
///   in its arguments, and each app runs in a sandbox of its own: there is no list of processes
///   for another app or person to read the launch address from. (Android has no readable
///   `/proc/net` for an app since Android 10, and neither system has `lsof`.)
/// * Elsewhere (Fuchsia, a system this package does not know): [PeerOwner.unknown].
///
/// A lookup that fails is [PeerOwner.unknown]: a file that cannot be read, a user id that cannot
/// be read, an `lsof` that cannot be started, exits with an error or takes longer than
/// [lookupTimeout] (it is killed).
///
/// [operatingSystem] is [Platform.operatingSystem] by default; tests pass another, and replace
/// [lsof] and [lookupTimeout].
Future<PeerOwner> systemPeerOwner(
  String peerAddress,
  int peerPort,
  int localPort, {
  String? operatingSystem,
  String lsof = '/usr/sbin/lsof',
  Duration lookupTimeout = defaultLookupTimeout,
}) async {
  try {
    if (!isLoopbackPeer(peerAddress)) {
      return PeerOwner.foreign;
    }
    final InternetAddress peer = InternetAddress(peerAddress);
    switch (operatingSystem ?? Platform.operatingSystem) {
      case 'windows' || 'android' || 'ios':
        return PeerOwner.own;
      case 'linux':
        final int? uid = _linuxUid ??= effectiveUidOf(
          await File('/proc/self/status').readAsString(),
        );
        if (uid == null) {
          return PeerOwner.unknown;
        }
        final String tcp = await File('/proc/net/tcp').readAsString();
        String tcp6 = '';
        try {
          tcp6 = await File('/proc/net/tcp6').readAsString();
        } on FileSystemException {
          // A kernel without IPv6 has no such file.
        }
        return procNetOwner(
          '$tcp\n$tcp6',
          peer: peer,
          peerPort: peerPort,
          localPort: localPort,
          uid: uid,
        );
      case 'macos':
        final int? uid = _macUid ??= int.tryParse(
          (await processOutput('/usr/bin/id', <String>[
                '-u',
              ], timeout: lookupTimeout))?.trim() ??
              '',
        );
        if (uid == null) {
          return PeerOwner.unknown;
        }
        final String host = peer.type == InternetAddressType.IPv6
            ? '[${peer.address}]'
            : peer.address;
        final String? listing = await processOutput(lsof, <String>[
          '-nP',
          '-iTCP@$host:$peerPort',
          '-Fpun',
        ], timeout: lookupTimeout);
        if (listing == null) {
          return PeerOwner.unknown;
        }
        return lsofOwner(
          listing,
          peer: peer,
          peerPort: peerPort,
          localPort: localPort,
          uid: uid,
        );
      default:
        return PeerOwner.unknown;
    }
  } on Object {
    return PeerOwner.unknown;
  }
}

/// The effective user id of this program on Linux and on macOS, kept once it was read. A read
/// that fails is not kept: the next lookup asks again.
int? _linuxUid;
int? _macUid;

/// The effective user id in the text of `/proc/self/status` ([status]): the second number of
/// its `Uid:` line (real, effective, saved, file system). Null when there is no such line.
///
/// Read from the file, not from `/usr/bin/id`: a Linux system need not have a program at that
/// path (NixOS has none), and no process has to start.
int? effectiveUidOf(String status) {
  for (final String line in const LineSplitter().convert(status)) {
    if (line.startsWith('Uid:')) {
      final List<String> ids = line.substring(4).trim().split(RegExp(r'\s+'));
      return ids.length < 2 ? null : int.tryParse(ids[1]);
    }
  }
  return null;
}

/// The standard output of [executable] (an absolute path, started without a shell), or null when
/// it cannot be started, exits with another code than 0, or takes longer than [timeout] (it is
/// killed then).
Future<String?> processOutput(
  String executable,
  List<String> arguments, {
  Duration timeout = defaultLookupTimeout,
}) async {
  final Process process;
  try {
    process = await Process.start(executable, arguments);
  } on ProcessException {
    return null;
  }
  unawaited(process.stderr.drain<void>().catchError((Object _) {}));
  final Future<String> out = process.stdout
      .transform(const Utf8Decoder(allowMalformed: true))
      .join();
  out.ignore();
  final int? code = await process.exitCode
      .then<int?>((int c) => c)
      .timeout(
        timeout,
        onTimeout: () {
          process.kill(ProcessSignal.sigkill);
          return null;
        },
      );
  return code == 0 ? await out : null;
}

/// How long a lookup waits for `lsof` (and for `id`) before it kills it and answers
/// [PeerOwner.unknown].
///
/// `lsof -nP -iTCP@127.0.0.1:<port> -Fpun` took 0.07 to 0.08 seconds on an Apple-silicon laptop
/// (macOS 27), with a network volume mounted that it could not stat. It runs for the launch, for
/// the page of a flow and for the answer, and the browser waits for each. 5 seconds is sixty
/// times the measured time, for a machine under load; an `lsof` that hangs longer (on a mount
/// that does not answer) is not waited for. A lookup that times out makes the run hold its
/// answer for the grace (`defaultLaunchGrace`), and ends a run that requires the check.
const Duration defaultLookupTimeout = Duration(seconds: 5);

/// Reads the owner of a client connection from the text of `/proc/net/tcp` and `/proc/net/tcp6`
/// ([table]: both, one after the other).
///
/// Each row is one socket: its own address and port, the other end's, and the user id of its
/// owner. A connection over the loopback interface has two rows, one for each end.
///
/// * The row of the server's end (its port [localPort], the other end [peer]:[peerPort]) must be
///   there: this program holds that socket open, so a table without it is not the table of this
///   network namespace, and the answer is [PeerOwner.unknown].
/// * The row of the client's end ([peer]:[peerPort], the other end on [localPort]) with the user
///   id [uid] is [PeerOwner.own]. So is one with the user id 0: the administrator owns the
///   machine and everything this program does on it, and a relay that runs as root (the one
///   that brings a Windows browser's connection to `localhost` into WSL 2) would otherwise shut
///   the person's own browser out.
/// * Another user id is [PeerOwner.foreign]; so is 65534, the id the kernel shows for an account
///   that has no name in this user namespace, even when [uid] is 65534 too; so is no row at all.
/// * A row of a socket that no process holds any more does not count as the client's end. The
///   kernel prints the user id 0 for it whoever owned it: a socket in the time-wait state (`st`
///   06), and one that was closed and is still finishing (inode 0). A client that closed its
///   end is therefore [PeerOwner.foreign], also when this program runs as root.
///
/// Both ends must be on the same address ([peer], also in its IPv4-mapped IPv6 form): the server
/// listens on the loopback addresses only, and a [peer] that is not one of them never gets here
/// ([isLoopbackPeer]).
PeerOwner procNetOwner(
  String table, {
  required InternetAddress peer,
  required int peerPort,
  required int localPort,
  required int uid,
}) {
  final Set<String> addresses = _procForms(peer);
  final String client = _hex16(peerPort);
  final String server = _hex16(localPort);
  bool serverEnd = false;
  int? owner;
  for (final String line in const LineSplitter().convert(table)) {
    final List<String> columns = line.trim().split(RegExp(r'\s+'));
    if (columns.length < 8) {
      continue;
    }
    final ({String address, String port})? own = _endpoint(columns[1]);
    final ({String address, String port})? other = _endpoint(columns[2]);
    if (own == null ||
        other == null ||
        !addresses.contains(own.address) ||
        !addresses.contains(other.address)) {
      continue;
    }
    if (own.port == server && other.port == client) {
      serverEnd = true;
    } else if (own.port == client && other.port == server) {
      if (!_heldByAProcess(columns)) {
        continue;
      }
      final int? rowUid = int.tryParse(columns[7]);
      if (rowUid == null || (owner != null && owner != rowUid)) {
        return PeerOwner.foreign;
      }
      owner = rowUid;
    }
  }
  if (!serverEnd) {
    return PeerOwner.unknown;
  }
  return owner != null &&
          (owner == uid || owner == _rootUid) &&
          owner != _overflowUid
      ? PeerOwner.own
      : PeerOwner.foreign;
}

/// The user id of the administrator.
const int _rootUid = 0;

/// Whether the row [columns] of `/proc/net/tcp` is a socket that a process still holds: not in
/// the time-wait state (column `st`, 06), and with an inode (column 10; 0 for a socket without a
/// file). The user id of any other row is printed as 0 and says nothing.
bool _heldByAProcess(List<String> columns) =>
    columns.length > 9 &&
    columns[3] != '06' &&
    (int.tryParse(columns[9]) ?? 0) != 0;

/// The user id the kernel shows for an account without a mapping in the reader's user namespace.
const int _overflowUid = 65534;

({String address, String port})? _endpoint(String column) {
  final int colon = column.lastIndexOf(':');
  if (colon <= 0) {
    return null;
  }
  return (
    address: column.substring(0, colon).toUpperCase(),
    port: column.substring(colon + 1).toUpperCase(),
  );
}

String _hex16(int port) => port.toRadixString(16).toUpperCase().padLeft(4, '0');

/// How `/proc/net/tcp` and `/proc/net/tcp6` may print [address]: each 32-bit word in the byte
/// order of the machine (both orders are accepted), an IPv4 address also as IPv4-mapped IPv6.
Set<String> _procForms(InternetAddress address) {
  String hex(Iterable<int> bytes) => bytes
      .map((int b) => b.toRadixString(16).padLeft(2, '0'))
      .join()
      .toUpperCase();
  String swapped(List<int> bytes) => <String>[
    for (int i = 0; i < bytes.length; i += 4)
      hex(bytes.sublist(i, i + 4).reversed),
  ].join();
  final List<int> raw = address.rawAddress;
  final List<List<int>> all = <List<int>>[
    raw,
    if (raw.length == 4)
      <int>[0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, ...raw],
  ];
  return <String>{
    for (final List<int> bytes in all) ...<String>[hex(bytes), swapped(bytes)],
  };
}

/// Reads the owner of a client connection from the output of
/// `lsof -nP -iTCP@<peer>:<peerPort> -Fpun`: for each process a `p<pid>` line and a `u<uid>` line,
/// then for each of its sockets an `n<own end>-><other end>` line.
///
/// A user who is not root gets only the sockets of that user's own processes, so a client of
/// another account is not in the list at all.
///
/// * The server's end (`<peer>:<localPort>-><peer>:<peerPort>`) must be listed: it is a socket of
///   this program, so a list without it does not show this connection, and the answer is
///   [PeerOwner.unknown].
/// * The client's end (`<peer>:<peerPort>-><peer>:<localPort>`) under the user id [uid] is
///   [PeerOwner.own]; under the user id 0 too (the administrator, see [procNetOwner]), which a
///   list made by another user than root never shows.
/// * Under another user id (a list made as root), or not listed, it is [PeerOwner.foreign].
PeerOwner lsofOwner(
  String listing, {
  required InternetAddress peer,
  required int peerPort,
  required int localPort,
  required int uid,
}) {
  final String host = peer.type == InternetAddressType.IPv6
      ? '[${peer.address}]'
      : peer.address;
  final String clientEnd = 'n$host:$peerPort->$host:$localPort';
  final String serverEnd = 'n$host:$localPort->$host:$peerPort';
  bool serverListed = false;
  bool clientListed = false;
  bool clientIsOwn = true;
  int? processUid;
  for (final String line in const LineSplitter().convert(listing)) {
    if (line.startsWith('p')) {
      processUid = null;
    } else if (line.startsWith('u')) {
      processUid = int.tryParse(line.substring(1));
    } else if (line == serverEnd) {
      serverListed = true;
    } else if (line == clientEnd) {
      clientListed = true;
      clientIsOwn =
          clientIsOwn && (processUid == uid || processUid == _rootUid);
    }
  }
  if (!serverListed) {
    return PeerOwner.unknown;
  }
  return clientListed && clientIsOwn ? PeerOwner.own : PeerOwner.foreign;
}
