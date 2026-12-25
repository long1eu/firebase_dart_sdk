// The relay as a plain HTTP server, for any https host (a container on Cloud Run, Fly, a VPS, ...):
//
//     APPLE_SERVICES_ID=com.example.app.web dart run bin/apple_relay.dart
//
// It listens on $HOST and $PORT (8080 by default). Without HOST that is loopback, or every interface on Cloud Run
// ($K_SERVICE is set); in a container anywhere else set HOST=0.0.0.0. TLS is the host's.
//
// It logs one line at start and nothing per request: no body, no field, no token (the host's own access log has the
// time, the status and the path, which holds no token).

import 'dart:io';

import 'package:cloud_functions/apple_relay.dart';
import 'package:cloud_functions/src/apple_serve.dart';

Future<void> main() async {
  final RelayConfig config = RelayConfig.fromEnvironment(Platform.environment);
  final int port = int.tryParse(Platform.environment['PORT'] ?? '') ?? 8080;
  final HttpServer server = await serveRelay(
    relayHandler(config),
    relayAddress(Platform.environment),
    port,
  );
  stdout.writeln(
    'apple_relay: port ${server.port}, address ${server.address.address}, path ${config.path}'
    '${config.verifyTokens ? '' : ', TOKEN CHECK OFF (debugging only)'}',
  );
}
