// The relay as a Cloud Functions for Firebase HTTP function in Dart (experimental). A thin wrapper around
// ../error_reporting_relay: see README.md for what must be set, and for what remains open. The
// server of that runtime is never used: ours is started inside the registration callback, which never ends.
//
// Every option is a literal in place: the builder of firebase_functions drops what it cannot read, without a
// message, and the function would be public, in another region, or without a limit.

import 'dart:io';

import 'package:error_reporting_relay_firebase/build_id.dart';
import 'package:error_reporting_relay_firebase/error_reporting_relay_firebase.dart';
import 'package:error_reporting_relay_firebase/src/google.dart';
import 'package:firebase_functions/firebase_functions.dart';
import 'package:function_server/function_server.dart';
import 'package:relay_function/relay_function.dart';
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

void main() => guardProcess(
  () => runFunctions(
    (Firebase firebase) => neverReturn(() async {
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
        // Never reached. If it were, the relay would be closed, not unguarded.
        (_) async => Response(500),
      );
      final Handler relay = await configured(
        () => firebaseErrorRelay(
          environment: Platform.environment,
          verifier: (String projectNumber) =>
              callers(firebase.adminApp, projectNumber),
          accessToken: accessTokens(),
          readBody: readBody,
          client: ForwardClient(googleClient()),
          log: relayLog,
        ),
      );
      await serveForEver(
        serve(relay),
        ServerOptions(
          buildId: buildId,
          // The timeoutSeconds above: there it must be a literal, and a test compares the two.
          serviceTimeout: const Duration(seconds: 30),
          bodyCap: errorsBodyCap,
          bodyTime: const Duration(seconds: 10),
          watchdog: const Duration(seconds: 26),
          answerTime: const Duration(seconds: 2),
          answerCap: 1024,
          timedOut: timedOut,
          failed: failed,
        ),
      );
    }),
  ),
);
