// The relay as a Cloud Functions for Firebase HTTP function in Dart (experimental). A thin wrapper around
// ../analytics_relay: see README.md for what must be set, and for what this runtime leaves open.
//
// Every option is a literal in place: the builder of firebase_functions drops what it cannot read, without a
// message, and the function would be public, in another region, or without a limit.

import 'dart:io';

import 'package:analytics_relay_firebase/analytics_relay_firebase.dart';
import 'package:firebase_functions/firebase_functions.dart';
import 'package:relay_guard/relay_guard.dart';
import 'package:shelf/shelf.dart' show Handler;

/// Declared so that the CLI refuses to deploy without them. They reach the process as environment variables.
final StringParam projectNumber = defineString(
  'PROJECT_NUMBER',
  ParamOptions<String>(
    label: 'Project number',
    description: 'The number of the project: makes the App Check check exact',
  ),
);

final StringParam measurementId = defineString(
  'GA_MEASUREMENT_ID',
  ParamOptions<String>(
    label: 'Measurement ID',
    description: 'The G-... id of the GA4 web data stream',
  ),
);

/// Bound by name; the version is pinned in `.env` (README.md).
final SecretParam gaApiSecret = defineSecret('GA_API_SECRET');

Future<void> main() async {
  await runFunctions((Firebase firebase) {
    final Handler relay;
    try {
      relay = firebaseAnalyticsRelay(
        environment: Platform.environment,
        // Read here, when the process starts in Cloud Run: the build only parses this file.
        apiSecret: gaApiSecret.value(),
        verifier: (String projectNumber) => AdminCallerVerifier(
          firebase.adminApp,
          projectNumber: projectNumber,
        ),
        log: stderr.writeln,
      );
    } on BadSetting catch (e) {
      // Before the runtime binds its port: a wrong configuration never serves.
      stderr.writeln(e);
      exit(64);
    }
    firebase.https.onRequest(
      name: 'analyticsrelay',
      // A secret is not a constant; the builder reads it by the name of the variable.
      // ignore: non_const_argument_for_const_parameter
      options: HttpsOptions(
        invoker: const Invoker.private(),
        region: const Region(SupportedRegion.europeWest1),
        serviceAccount: const ServiceAccount(
          'analytics-relay@my-project.iam.gserviceaccount.com',
        ),
        memory: const Memory(MemoryOption.mb256),
        timeoutSeconds: const TimeoutSeconds(45),
        concurrency: const Concurrency(40),
        // One: the rate limits of relay_guard count per instance.
        maxInstances: const Instances(1),
        secrets: <SecretParam>[gaApiSecret],
      ),
      (Request request) async => relay(request),
    );
  });
}
