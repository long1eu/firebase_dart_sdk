// The relay as a Cloud Functions for Firebase HTTP function in Dart (experimental). A thin wrapper around
// ../analytics_relay: see README.md for what must be set, and for what remains open. The
// server of that runtime is never used: ours is started inside the registration callback, which never ends.
//
// Every option is a literal in place: the builder of firebase_functions drops what it cannot read, without a
// message, and the function would be public, in another region, or without a limit.

import 'dart:io';

import 'package:analytics_relay/analytics_relay.dart';
import 'package:analytics_relay_firebase/analytics_relay_firebase.dart';
import 'package:analytics_relay_firebase/build_id.dart';
import 'package:analytics_relay_firebase/src/google.dart';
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

final StringParam measurementId = defineString(
  'GA_MEASUREMENT_ID',
  ParamOptions<String>(
    label: 'Measurement ID',
    description: 'The G-... id of the GA4 web data stream',
  ),
);

/// Bound by name; the version is pinned in `.env` (README.md).
final SecretParam gaApiSecret = defineSecret('GA_API_SECRET');

void main() => guardProcess(
  () => runFunctions(
    (Firebase firebase) => neverReturn(() async {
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
        // Never reached. If it were, the relay would be closed, not unguarded.
        (_) async => Response(500),
      );
      final Handler relay = await configured(
        () => firebaseAnalyticsRelay(
          environment: Platform.environment,
          // Read here, when the process starts in Cloud Run: the build only parses this file.
          apiSecret: gaApiSecret.value(),
          verifier: (String projectNumber) =>
              callers(firebase.adminApp, projectNumber),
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
          serviceTimeout: const Duration(seconds: 45),
          bodyCap: guardMaxBodyBytes,
          bodyTime: const Duration(seconds: 10),
          watchdog: const Duration(seconds: 40),
          answerTime: const Duration(seconds: 2),
          answerCap: 1024,
          timedOut: timedOut,
          failed: failed,
        ),
      );
    }),
  ),
);
