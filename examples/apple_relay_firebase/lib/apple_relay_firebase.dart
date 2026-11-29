/// The configuration of the relay as a Firebase function, kept apart from `bin/server.dart` so
/// that a test can pin it.
library;

import 'package:apple_relay/apple_relay.dart';

/// The relay's settings for [servicesId] (the deploy parameter `APPLE_SERVICES_ID`): the path is
/// `APPLE_RELAY_PATH` of [environment] (a plain variable), `/apple` without it. The token check is
/// always on: `APPLE_RELAY_VERIFY_TOKENS` is not read here, so a deployed function never forwards
/// an unchecked token.
RelayConfig firebaseRelayConfig({
  required String servicesId,
  required Map<String, String> environment,
}) {
  final String path = environment['APPLE_RELAY_PATH']?.trim() ?? '';
  return RelayConfig(
    servicesId: servicesId,
    path: path.isEmpty ? '/apple' : path,
    verifyTokens: true,
  );
}
