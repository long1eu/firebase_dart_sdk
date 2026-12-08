/// The platform's WebSocket connector, chosen by conditional import.
///
/// The web branch comes first for `tool/check_web_imports.dart`; the VM takes
/// `ws_channel_io.dart`.
library;

import 'package:_firebase_transport_dart/src/ws_channel.dart';
import 'package:_firebase_transport_dart/src/ws_channel_web.dart'
    if (dart.library.io) 'package:_firebase_transport_dart/src/ws_channel_io.dart'
    as platform;

/// The [WsConnector] of this platform. [maxMessageBytes] bounds one inbound message on the VM, so
/// that a server cannot make the client hold an unbounded message; the browser applies its own
/// limits.
WsConnector platformWsConnector({required int maxMessageBytes}) =>
    platform.createWsConnector(maxMessageBytes: maxMessageBytes);

/// Whether the connector of this platform sends upgrade headers: true on the VM, false in a
/// browser. When false, a product that needs the values of its headers puts them in the URL.
const bool wsConnectorSendsHeaders = platform.platformSendsHeaders;
