// The relay as a Cloud Functions for Firebase HTTP function in Dart (experimental in the Firebase
// CLI: `firebase experiments:enable dartfunctions`; see README.md). `firebase deploy --only
// functions` compiles this file and deploys it as a Cloud Run function named `applerelay`.
//
// A thin wrapper: the handler is the plain package:shelf handler of ../apple_relay, which has no
// Firebase dependency and runs on any https host by itself (its bin/server.dart and Dockerfile).

import 'dart:io';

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
  // Before anything listens: the runtime would turn a bad configuration into a 500 for each request, and dart:io
  // would first wait for the body of each, with no time limit.
  final Handler relay;
  try {
    relay = firebaseRelay(
      servicesId: servicesId.value(),
      environment: Platform.environment,
    );
  } on ArgumentError catch (e) {
    stderr.writeln('applerelay: ${e.name}: ${e.message}');
    exit(1);
  }
  await runFunctions((Firebase firebase) {
    firebase.https.onRequest(
      name: 'applerelay',
      // The builder reads these from the source: write them as literals, or they are left out of the manifest
      // without a word (test/functions.golden.yaml is the whole of it).
      options: const HttpsOptions(
        // A deploy never opens it: README.md has the step that does.
        invoker: Invoker.private(),
        region: Region(SupportedRegion.europeWest1),
        // Its own account, which needs no role, and not the project's default one. The CLI fills in the project.
        serviceAccount: ServiceAccount(
          'apple-relay@{{ params.PROJECT_ID }}.iam.gserviceaccount.com',
        ),
        // More than the relay takes: 30 seconds for the body, 10 for Apple's keys, 2 for a client still sending
        // when it is refused.
        timeoutSeconds: TimeoutSeconds(60),
        concurrency: Concurrency(80),
        maxInstances: Instances(2),
      ),
      (Request request) async => relay(request),
    );
  });
}
