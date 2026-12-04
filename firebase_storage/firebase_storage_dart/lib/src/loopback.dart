// Copied from firebase_core/_firebase_transport_dart/lib/src/hosts.dart (`isLoopbackHost` and its helpers, and the
// Cloud Workstations rule of `EmulatorHost.isCloudWorkstation`), which this package does not depend on. A fix to one
// copy must be made in the others.
library;

import 'package:meta/meta.dart';

final RegExp _decimalPart = RegExp(r'^(0|[1-9][0-9]{0,2})$');
final RegExp _ipv6Text = RegExp(r'^[0-9A-Fa-f:.]+$');

/// Whether [host] names this machine. Never throws.
///
/// After lowercasing and removing one pair of surrounding brackets, a host is loopback when it is
/// `localhost`; an IPv4 address of four decimal parts, each `0` or 1 to 3 digits starting with 1
/// to 9 and at most 255, whose first is `127`; or an IPv6 address equal to `::1` in any spelling.
/// Nothing else is: not `a.localhost`, not `localhost.`, not `0.0.0.0`, not `::ffff:127.0.0.1`,
/// not an IPv4 part with a leading zero (`127.0.0.09`, `127.00.0.1`), which some resolvers read
/// as octal, and not a name that resolves to a loopback address (names are not resolved).
@internal
bool isLoopbackHost(String host) {
  String text = host.toLowerCase();
  if (text.length >= 2 && text.startsWith('[') && text.endsWith(']')) {
    text = text.substring(1, text.length - 1);
  }
  if (text == 'localhost') {
    return true;
  }
  if (text.contains(':')) {
    return _isIpv6Loopback(text);
  }
  return _isIpv4Loopback(text);
}

bool _isIpv4Loopback(String text) {
  final List<String> parts = text.split('.');
  if (parts.length != 4 || parts.first != '127') {
    return false;
  }
  for (final String part in parts) {
    if (!_decimalPart.hasMatch(part) || int.parse(part) > 255) {
      return false;
    }
  }
  return true;
}

bool _isIpv6Loopback(String text) {
  final List<int>? bytes = _parseIpv6(text);
  if (bytes == null || bytes.length != 16 || bytes[15] != 1) {
    return false;
  }
  for (int i = 0; i < 15; i++) {
    if (bytes[i] != 0) {
      return false;
    }
  }
  return true;
}

/// The 16 bytes of the IPv6 address [text], or null when it is not one. A zone (`%eth0`) is not
/// part of an address here.
List<int>? _parseIpv6(String text) {
  if (!_ipv6Text.hasMatch(text) || !_hasValidIpv4Tail(text)) {
    return null;
  }
  try {
    return Uri.parseIPv6Address(text);
  } on FormatException {
    return null;
  }
}

/// Whether an embedded IPv4 tail (`::ffff:127.0.0.1`) has valid parts: each `0` or 1 to 3 digits
/// starting with 1 to 9, at most 255. Checked here because SDK versions differ: Dart 3.8's
/// `Uri.parseIPv6Address` accepts `::0.0.0.01`, later versions refuse it. Text without a dot has no
/// tail and passes.
bool _hasValidIpv4Tail(String text) {
  if (!text.contains('.')) {
    return true;
  }
  final List<String> parts = text
      .substring(text.lastIndexOf(':') + 1)
      .split('.');
  if (parts.length != 4) {
    return false;
  }
  for (final String part in parts) {
    if (!_decimalPart.hasMatch(part) || int.parse(part) > 255) {
      return false;
    }
  }
  return true;
}

/// Whether the host of [hostAndPort] (`host:port`, or a bare host) is a Cloud Workstations host: a name that ends
/// in `.cloudworkstations.dev`, compared without case. An emulator there is reached over HTTPS, as
/// `isCloudWorkstation` of the JS SDK decides.
@internal
bool isCloudWorkstationHost(String hostAndPort) {
  final int colon = hostAndPort.lastIndexOf(':');
  final String host = colon < 0 || hostAndPort.endsWith(']')
      ? hostAndPort
      : hostAndPort.substring(0, colon);
  return host.toLowerCase().endsWith('.cloudworkstations.dev');
}
