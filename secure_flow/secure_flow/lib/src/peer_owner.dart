// Which account owns the other end of a connection to the loopback server. Needs dart:io; not
// exported.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:secure_flow/src/loopback_settings.dart';

/// The lookup of this system.
///
/// * Linux: the row of the client's socket in `/proc/net/tcp` or `/proc/net/tcp6` ([procNetOwner]).
/// * macOS: `/usr/sbin/lsof` on the client's port ([lsofOwner]).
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
/// [operatingSystem] is [Platform.operatingSystem] by default; tests pass another.
Future<PeerOwner> systemPeerOwner(
  String peerAddress,
  int peerPort,
  int localPort, {
  String? operatingSystem,
}) async {
  try {
    final InternetAddress peer = InternetAddress(peerAddress);
    switch (operatingSystem ?? Platform.operatingSystem) {
      case 'windows' || 'android' || 'ios':
        return PeerOwner.own;
      case 'linux':
        final int? uid = await _effectiveUid;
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
        final int? uid = await _effectiveUid;
        if (uid == null) {
          return PeerOwner.unknown;
        }
        final String host = peer.type == InternetAddressType.IPv6
            ? '[${peer.address}]'
            : peer.address;
        final String? listing = await _output('/usr/sbin/lsof', <String>[
          '-nP',
          '-iTCP@$host:$peerPort',
          '-Fpun',
        ]);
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

/// The effective user id of this program, from `/usr/bin/id -u`, asked once; null when it cannot
/// be read.
final Future<int?> _effectiveUid = () async {
  final String? out = await _output('/usr/bin/id', <String>['-u']);
  return out == null ? null : int.tryParse(out.trim());
}();

/// The standard output of [executable] (an absolute path, started without a shell), or null when
/// it cannot be started, exits with another code than 0, or takes longer than [_lookupTimeout].
Future<String?> _output(String executable, List<String> arguments) async {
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
        _lookupTimeout,
        onTimeout: () {
          process.kill(ProcessSignal.sigkill);
          return null;
        },
      );
  return code == 0 ? await out : null;
}

const Duration _lookupTimeout = Duration(seconds: 5);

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
///   id [uid] is [PeerOwner.own].
/// * Another user id is [PeerOwner.foreign]; so is 65534, the id the kernel shows for an account
///   that has no name in this user namespace, even when [uid] is 65534 too; so is no row at all.
///
/// Both ends must be on the same address ([peer], also in its IPv4-mapped IPv6 form): the server
/// listens on the loopback addresses only, and a client reaches it from the address it connects
/// to.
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
  return owner != null && owner == uid && owner != _overflowUid
      ? PeerOwner.own
      : PeerOwner.foreign;
}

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
///   [PeerOwner.own].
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
      clientIsOwn = clientIsOwn && processUid == uid;
    }
  }
  if (!serverListed) {
    return PeerOwner.unknown;
  }
  return clientListed && clientIsOwn ? PeerOwner.own : PeerOwner.foreign;
}
