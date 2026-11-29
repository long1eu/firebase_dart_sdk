import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:firebase_data_connect_dart/src/environment_stub.dart'
    if (dart.library.io) 'package:firebase_data_connect_dart/src/environment_io.dart'
    as environment;
import 'package:meta/meta.dart';

const String _emulatorHostVariable = 'FIREBASE_DATA_CONNECT_EMULATOR_HOST';

/// The Data Connect emulator a `DataConnect` instance talks to instead of production.
///
/// The address is checked when the value is made, so an instance never gets an invalid one: the
/// host is a name or an IP address (no scheme, path or user info) and not a production host of
/// Google or Firebase, and the port is from 1 to 65535.
///
/// Tokens are sent to the emulator. Over plaintext (the default), when it is not on this machine
/// the instance's `logger` gets one warning that they travel in clear text; with [secure] it uses
/// TLS.
///
/// ```dart
/// final DataConnect dc = DataConnect(
///   app,
///   connector: connector,
///   emulator: DataConnectEmulator.fromEnvironment() ??
///       DataConnectEmulator.local(9399),
/// );
/// ```
@immutable
final class DataConnectEmulator {
  /// The emulator at [host], a name or an IP address (an IPv6 address with or without brackets),
  /// and [port], over TLS when [secure].
  ///
  /// Throws an [ArgumentError] that never repeats its input when the host or port is refused.
  factory DataConnectEmulator(String host, int port, {bool secure = false}) {
    final String bare = host.startsWith('[') && host.endsWith(']')
        ? host.substring(1, host.length - 1)
        : host;
    return DataConnectEmulator._from(EmulatorHost(bare, port), secure);
  }

  /// The emulator at `host:port` or `[ipv6]:port`, over TLS when [secure].
  ///
  /// Throws an [ArgumentError] that never repeats its input when the text is not a host and a port
  /// from 1 to 65535, or names a production host.
  factory DataConnectEmulator.parse(String hostAndPort, {bool secure = false}) {
    return DataConnectEmulator._from(EmulatorHost.parse(hostAndPort), secure);
  }

  /// The emulator on this machine at [port], over plaintext.
  ///
  /// Throws an [ArgumentError] when [port] is not from 1 to 65535.
  factory DataConnectEmulator.local(int port) =>
      DataConnectEmulator('127.0.0.1', port);

  /// The emulator named by the environment variable `FIREBASE_DATA_CONNECT_EMULATOR_HOST`
  /// (`host:port`), over TLS when [secure]; null when the variable is unset or empty, and on the
  /// web.
  ///
  /// Throws an [ArgumentError] when it is set to something that is not a valid address.
  static DataConnectEmulator? fromEnvironment({bool secure = false}) {
    final String? value = environment.environmentVariable(
      _emulatorHostVariable,
    );
    return value == null
        ? null
        : DataConnectEmulator.parse(value, secure: secure);
  }

  DataConnectEmulator._from(EmulatorHost address, this.secure)
    : host = address.host,
      port = address.port;

  /// The host in lowercase; an IPv6 address is without brackets.
  final String host;

  /// The port, from 1 to 65535.
  final int port;

  /// Whether the emulator is reached over TLS.
  final bool secure;

  @override
  bool operator ==(Object other) =>
      other is DataConnectEmulator &&
      other.host == host &&
      other.port == port &&
      other.secure == secure;

  @override
  int get hashCode => Object.hash(host, port, secure);

  @override
  String toString() =>
      'DataConnectEmulator(${secure ? 'https' : 'http'}://'
      '${host.contains(':') ? '[$host]' : host}:$port)';
}
