// Copyright 2026 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//      http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import 'package:cloud_firestore_dart/src/firebase/firestore/firestore_settings.dart'
    as full;

/// The settings of a Firestore Lite instance: where the backend is.
///
/// There is nothing about a cache: Firestore Lite has none. The class is final: it cannot be extended or
/// implemented, so the [host] and [sslEnabled] an instance reads are always the checked ones.
final class Settings {
  /// Settings for the backend at [host]:[port]. The defaults are those of
  /// the production service.
  ///
  /// Throws an [ArgumentError] as the `Settings` of the main library do: for a [host] that is not a plain host
  /// name or IP address, and, with [sslEnabled] false, for a [host] and [port] that are not those of an emulator
  /// (see [sslEnabled]).
  Settings({
    String host = defaultHost,
    int port = defaultPort,
    bool sslEnabled = true,
    int grpcFlowControlWindow = defaultGrpcFlowControlWindow,
  }) : this._(
         full.Settings(
           host: host,
           port: port,
           sslEnabled: sslEnabled,
           persistenceEnabled: false,
           grpcFlowControlWindow: grpcFlowControlWindow,
         ),
       );

  Settings._(this._checked);

  /// The host of the production service.
  static const String defaultHost = full.Settings.defaultHost;

  /// The port of the production service.
  static const int defaultPort = full.Settings.defaultPort;

  /// The default of [grpcFlowControlWindow], 256 KiB.
  static const int defaultGrpcFlowControlWindow =
      full.Settings.defaultGrpcFlowControlWindow;

  // The settings of the main library check the host, the SSL flag and the
  // mock user token: the rules are the same.
  final full.Settings _checked;

  /// The host of the Firestore backend. With [sslEnabled] false it is the host the emulator rule read: in
  /// lowercase, an IPv6 address in its canonical text without brackets.
  String get host => _checked.host;

  /// The port of the Firestore backend.
  int get port => _checked.port;

  /// Whether the connection uses TLS.
  ///
  /// The requests carry the ID token and the App Check token, so it can be false only for an emulator: the [host]
  /// and the [port] must then pass the emulator host rule that Auth, Storage and Realtime Database use. A
  /// production host of Google or Firebase (`googleapis.com`, `run.app`, ... and their subdomains), a Cloud
  /// Workstations host (`*.cloudworkstations.dev`, public and reached over TLS), a name with `_` or `%`, an IPv6
  /// zone id and a port outside 1 to 65535 are refused with an [ArgumentError]. With TLS the host is not checked
  /// against that rule.
  bool get sslEnabled => _checked.sslEnabled;

  /// The HTTP/2 flow-control window of the gRPC transport, in bytes. An
  /// advanced setting, see the `grpcFlowControlWindow` of the settings of the
  /// main library. Ignored by the web transport.
  int get grpcFlowControlWindow => _checked.grpcFlowControlWindow;

  /// The token sent as the credentials of every request to the emulator: a
  /// token string, or the claims of a Firebase ID token as a map. Null unless
  /// set with [withEmulator].
  Object? get mockUserToken => _checked.mockUserToken;

  /// Returns settings for the Firestore emulator at [host]:[port] (without
  /// TLS).
  ///
  /// With a [mockUserToken] the requests are authenticated as that user
  /// instead of the user of Firebase Auth, so that security rules can be
  /// exercised: either a token string, or the claims of a Firebase ID token as
  /// a map with at least a `sub` (or `user_id`) entry.
  ///
  /// Throws an [ArgumentError], which does not repeat the host, when [host] and [port] do not pass the emulator
  /// host rule described on [sslEnabled]. A Cloud Workstations host is refused here, because these settings have
  /// no TLS: use `useFirestoreEmulator(host, port, sslEnabled: true)` or `Settings(host:, port:)` for it.
  Settings withEmulator(String host, int port, {Object? mockUserToken}) {
    return Settings._(
      _checked.withEmulator(host, port, mockUserToken: mockUserToken),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is Settings && _checked == other._checked;

  @override
  int get hashCode => _checked.hashCode;

  @override
  String toString() =>
      'Settings{host: $host, port: $port, sslEnabled: $sslEnabled, '
      'grpcFlowControlWindow: $grpcFlowControlWindow}';
}

/// The settings of `useFirestoreEmulator` of the Lite library: [base] pointed at the emulator on [host] and [port],
/// over TLS when [sslEnabled] (see `emulatorSettingsOf` of the main settings). The other settings of [base] are
/// kept. Not exported by the public library.
Settings liteEmulatorSettingsOf(
  Settings base,
  String host,
  int port, {
  required bool sslEnabled,
}) {
  return Settings._(
    full.emulatorSettingsOf(base._checked, host, port, sslEnabled: sslEnabled),
  );
}
