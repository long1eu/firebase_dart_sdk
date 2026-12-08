/// The `dart:io` WebSocket connector, for the VM only.
///
/// **Not for application code.** A product takes its connector from `platformWsConnector` of the
/// main library; this library is for tests and tools that pass a client, an upgrade bound or an
/// environment of their own, or wrap a socket opened elsewhere.
library;

export 'src/ws_channel_io.dart' show IoWsChannel, ioWsConnector;
