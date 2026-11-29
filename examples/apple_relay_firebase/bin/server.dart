// The relay as a Cloud Functions for Firebase HTTP function in Dart (experimental in the Firebase
// CLI: `firebase experiments:enable dartfunctions`; see README.md). `firebase deploy --only
// functions` compiles this file and deploys it as a Cloud Run function named `applerelay`.
//
// A thin wrapper: the handler is the plain package:shelf handler of ../apple_relay, which has no
// Firebase dependency and runs on any https host by itself (its bin/server.dart and Dockerfile).

import 'dart:io';

import 'package:apple_relay/apple_relay.dart';
import 'package:firebase_functions/firebase_functions.dart';
import 'package:shelf/shelf.dart' show Handler;

/// The Services ID. The CLI reads it from `.env` in this directory, or asks for it on deploy.
final StringParam servicesId = defineString(
  'APPLE_SERVICES_ID',
  ParamOptions<String>(
    label: 'Services ID',
    description:
        'The Services ID of Sign in with Apple: the aud of the ID tokens',
  ),
);

/// The path of the return URL: `/apple`, or `APPLE_RELAY_PATH` when that is set in the function's
/// environment (`.env`). A plain variable, not a parameter: a parameter with a default still
/// blocks `firebase deploy --non-interactive` when `.env` lacks it.
String get relayPath {
  final String? path = Platform.environment['APPLE_RELAY_PATH']?.trim();
  return path == null || path.isEmpty ? '/apple' : path;
}

Future<void> main() async {
  // Made on the first request: parameter values exist at run time only.
  Handler? relay;
  await runFunctions((Firebase firebase) {
    firebase.https.onRequest(
      name: 'applerelay',
      // Apple and the person's browser call it without credentials.
      options: const HttpsOptions(invoker: Invoker.public()),
      (Request request) async => (relay ??= relayHandler(
        RelayConfig(servicesId: servicesId.value(), path: relayPath),
      ))(request),
    );
  });
}
