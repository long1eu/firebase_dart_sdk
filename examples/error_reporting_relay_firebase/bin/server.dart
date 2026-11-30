// The relay as a Cloud Functions for Firebase HTTP function in Dart (experimental). A thin wrapper around
// ../error_reporting_relay: see README.md for what must be set, and for what this runtime leaves open.
//
// Every option is a literal in place: the builder of firebase_functions drops what it cannot read, without a
// message, and the function would be public, in another region, or without a limit.

import 'dart:io';

import 'package:error_reporting_relay_firebase/error_reporting_relay_firebase.dart';
import 'package:firebase_auth_providers_dart/adc.dart';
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

final StringParam services = defineString(
  'SERVICES',
  ParamOptions<String>(
    label: 'Services',
    description: 'The service names that may report, comma-separated',
  ),
);

Future<void> main() async {
  final OAuthTokenProvider credentials = applicationDefaultCredentials(
    scopes: const <String>['https://www.googleapis.com/auth/cloud-platform'],
  );
  await runFunctions((Firebase firebase) {
    final Handler relay;
    try {
      relay = firebaseErrorRelay(
        environment: Platform.environment,
        verifier: (String projectNumber) => AdminCallerVerifier(
          firebase.adminApp,
          projectNumber: projectNumber,
        ),
        accessToken: ({bool forceRefresh = false}) async =>
            (await credentials.getAccessToken(
              forceRefresh: forceRefresh,
            )).token,
        log: stderr.writeln,
      );
    } on BadSetting catch (e) {
      // Before the runtime binds its port: a wrong configuration never serves.
      stderr.writeln(e);
      exit(64);
    }
    firebase.https.onRequest(
      name: 'errorreportingrelay',
      options: const HttpsOptions(
        invoker: Invoker.private(),
        region: Region(SupportedRegion.europeWest1),
        serviceAccount: ServiceAccount(
          'error-reporting-relay@my-project.iam.gserviceaccount.com',
        ),
        memory: Memory(MemoryOption.mb256),
        timeoutSeconds: TimeoutSeconds(30),
        concurrency: Concurrency(40),
        // One: the rate limits of relay_guard count per instance.
        maxInstances: Instances(1),
      ),
      (Request request) async => relay(request),
    );
  });
}
