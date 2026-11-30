// The relay as a Cloud Functions for Firebase HTTP function in Dart (experimental in the Firebase
// CLI: `firebase experiments:enable dartfunctions`; see README.md). `firebase deploy --only
// functions` compiles this file and deploys it as a Cloud Run function named `applerelay`.
//
// A thin wrapper: the handler is the plain package:shelf handler of ../apple_relay, which has no
// Firebase dependency and runs on any https host by itself (its bin/server.dart and Dockerfile).

import 'dart:io';

import 'package:apple_relay/apple_relay.dart';
import 'package:apple_relay_firebase/apple_relay_firebase.dart';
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

Future<void> main() async {
  // Made on the first request: parameter values exist at run time only.
  Handler? relay;
  await runFunctions((Firebase firebase) {
    firebase.https.onRequest(
      name: 'applerelay',
      // Apple and the person's browser call it without credentials.
      // The builder reads these numbers from the source: write them as literals, or they are left out of the
      // manifest without a word. 60 seconds is more than the relay takes: 30 for the body, 10 for Apple's keys,
      // 2 for a client still sending when it is refused.
      options: const HttpsOptions(
        invoker: Invoker.public(),
        timeoutSeconds: TimeoutSeconds(60),
        concurrency: Concurrency(80),
        maxInstances: Instances(2),
      ),
      (Request request) async => (relay ??= relayHandler(
        firebaseRelayConfig(
          servicesId: servicesId.value(),
          environment: Platform.environment,
        ),
      ))(request),
    );
  });
}
