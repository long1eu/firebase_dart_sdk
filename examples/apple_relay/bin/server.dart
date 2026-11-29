// The relay as a plain HTTP server, for any https host (a container on Cloud Run, Fly, a VPS, ...):
//
//     APPLE_SERVICES_ID=com.example.app.web dart run bin/server.dart
//
// It listens on $PORT (8080 by default) on every interface, as Cloud Run expects; TLS is the
// host's. It logs one line at start and nothing per request: no body, no field, no token (the
// host's own access log has the time, the status and the path, which holds no token).

import 'dart:io';

import 'package:apple_relay/apple_relay.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;

Future<void> main() async {
  final RelayConfig config = RelayConfig.fromEnvironment(Platform.environment);
  final int port = int.tryParse(Platform.environment['PORT'] ?? '') ?? 8080;
  final HttpServer server = await shelf_io.serve(
    relayHandler(config),
    InternetAddress.anyIPv4,
    port,
  );
  stdout.writeln(
    'apple_relay: port ${server.port}, path ${config.path}'
    '${config.verifyTokens ? '' : ', TOKEN CHECK OFF (debugging only)'}',
  );
}
