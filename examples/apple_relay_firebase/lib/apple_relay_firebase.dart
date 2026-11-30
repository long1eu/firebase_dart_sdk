/// The configuration of the relay as a Firebase function, kept apart from `bin/server.dart` so
/// that a test can pin it.
library;

import 'package:apple_relay/apple_relay.dart';
import 'package:shelf/shelf.dart';

import 'build_id.dart';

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
    servicesId: servicesId.trim(),
    path: path.isEmpty ? '/apple' : path,
    verifyTokens: true,
  );
}

/// The handler of the function, or an [ArgumentError] when its configuration is not usable.
///
/// Only the discovery of functions (`FUNCTIONS_CONTROL_API`), where parameters have no value yet, gets a handler
/// without one: it answers 503, and listens to the body so that the answer does not wait for it.
Handler firebaseRelay({
  required String servicesId,
  required Map<String, String> environment,
}) {
  if (environment['FUNCTIONS_CONTROL_API'] == 'true' &&
      servicesId.trim().isEmpty) {
    return (Request request) {
      request.read().listen((_) {}, onError: (_) {});
      return Response(503, headers: _build);
    };
  }
  final Handler relay = relayHandler(
    firebaseRelayConfig(servicesId: servicesId, environment: environment),
  );
  return (Request request) async =>
      (await relay(request)).change(headers: _build);
}

const Map<String, String> _build = <String, String>{'x-build': buildId};
