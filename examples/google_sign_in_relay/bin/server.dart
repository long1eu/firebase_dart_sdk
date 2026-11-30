// The token relay as a Cloud Functions for Firebase function in Dart (experimental). The server of
// that runtime is never used: ours is started inside the registration callback, which never ends.
import 'dart:async';
import 'dart:io';

import 'package:firebase_functions/firebase_functions.dart';
import 'package:google_sign_in_relay/src/build_id.dart';
import 'package:google_sign_in_relay/src/config.dart';
import 'package:google_sign_in_relay/src/exchange.dart';
import 'package:google_sign_in_relay/src/limits.dart';
import 'package:google_sign_in_relay/src/log.dart';
import 'package:google_sign_in_relay/src/relay.dart';

/// The OAuth client the relay speaks for. From `.env`.
final StringParam oauthClientId = defineString('GOOGLE_OAUTH_CLIENT_ID');

/// Its secret, in Secret Manager: bound by name and read when the process starts, never in a build.
final SecretParam desktopSecret = defineSecret('GOOGLE_OAUTH_DESKTOP_SECRET');

bool started = false;

void main() {
  runZonedGuarded(boot, (Object e, _) {
    log('uncaught', <String, Object>{'type': '${e.runtimeType}'});
    if (!started) {
      exit(70);
    }
  });
}

Future<void> boot() async {
  try {
    await runFunctions((Firebase firebase) async {
      try {
        // Every option is a literal: the builder drops, without a word, what it cannot read.
        firebase.https.onRequest(
          name: 'googlesigninrelay',
          // ignore: non_const_argument_for_const_parameter
          options: HttpsOptions(
            region: const Region(SupportedRegion.europeWest1),
            serviceAccount: const ServiceAccount(
              'google-sign-in-relay@flutter-sdk.iam.gserviceaccount.com',
            ),
            maxInstances: const Instances(2),
            concurrency: const Concurrency(100),
            cpu: const Cpu(1),
            memory: const Memory(MemoryOption.mb512),
            timeoutSeconds: const TimeoutSeconds(20),
            // Opened to the public by a script of its own, after the checks.
            invoker: const Invoker.private(),
            secrets: <SecretParam>[desktopSecret],
          ),
          // Never reached. If it were, the relay would be closed, not unguarded.
          (Request request) async => Response(500, body: '{}'),
        );
        final RelayConfig config = await configure();
        final Stopwatch clock = Stopwatch()..start();
        final Limits limits = Limits(() => clock.elapsedMilliseconds);
        final Relay relay = Relay(config, limits);
        await serveForEver(relay.handle, () => relay.stuck, () {
          started = true;
          log('listening', <String, Object>{
            'build': buildId,
            'dart': Platform.version.split(' ').first,
          });
        });
      } finally {
        exit(70); // in the callback
      }
    });
  } finally {
    exit(70); // around runFunctions
  }
}

/// Reads and checks the configuration. What is wrong ends the process, named and never shown.
Future<RelayConfig> configure() async {
  String wrong = 'FUNCTION_TARGET';
  try {
    final String? target = Platform.environment['FUNCTION_TARGET'];
    if (target == null || target == 'googlesigninrelay') {
      wrong = 'GOOGLE_OAUTH_CLIENT_ID';
      final String clientId = oauthClientId.value();
      wrong = 'GOOGLE_OAUTH_DESKTOP_SECRET';
      // value() throws in a build phase.
      return RelayConfig(
        clientId: clientId,
        clientSecret: desktopSecret.value(),
      );
    }
  } on BadConfig catch (e) {
    wrong = e.name;
  } on Object {
    // Named by how far it came.
  }
  try {
    await log('configuration', <String, Object>{
      'parameter': wrong,
    }).timeout(const Duration(seconds: 1));
  } finally {
    exit(64);
  }
}
