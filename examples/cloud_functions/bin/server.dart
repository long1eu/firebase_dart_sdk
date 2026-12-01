// Three HTTP functions. Each is a handler of this repository behind one `onRequest`; `.env` has the settings
// (README.md). A function whose settings are missing answers 503 and the others work.
import 'dart:io';

import 'package:cloud_functions/analytics_relay.dart';
import 'package:cloud_functions/apple_relay.dart';
import 'package:cloud_functions/google_token.dart';
import 'package:firebase_functions/firebase_functions.dart';
import 'package:http/http.dart' as http;
import 'package:cloud_functions/relay_guard.dart';
import 'package:shelf/shelf.dart' show Handler, Pipeline;

final SecretParam gaApiSecret = defineSecret('GA_API_SECRET');
final SecretParam googleClientSecret = defineSecret('GOOGLE_CLIENT_SECRET');

String env(String name) => Platform.environment[name]?.trim() ?? '';

/// [name], or an error that says which setting is missing, never its value.
String need(String name) =>
    env(name).isEmpty ? throw ArgumentError('$name is not set') : env(name);

Set<String> list(String name) => {
  for (final v in need(name).split(',')) v.trim(),
};

/// Made on the first request: parameters and secrets have a value only then.
Future<Response> Function(Request) lazily(Handler Function() make) {
  Handler? handler;
  return (Request request) async {
    try {
      handler ??= make();
    } on ArgumentError catch (e) {
      stderr.writeln('not configured: ${e.message ?? e.name}');
      return Response(503);
    }
    return await handler!(request);
  };
}

Future<void> main() async {
  final http.Client client = http.Client();
  await runFunctions((Firebase firebase) {
    final apple = lazily(
      () => relayHandler(
        RelayConfig(servicesId: need('APPLE_SERVICES_ID'), path: '/apple'),
      ),
    );
    firebase.https.onRequest(
      name: 'applesignin',
      options: const HttpsOptions(
        invoker: Invoker.public(),
        region: Region(SupportedRegion.europeWest1),
        serviceAccount: ServiceAccount(
          'dart-functions@flutter-sdk.iam.gserviceaccount.com',
        ),
        timeoutSeconds: TimeoutSeconds(10),
        concurrency: Concurrency(80),
        maxInstances: Instances(2),
      ),
      (Request request) => apple(request),
    );

    // App Check and a signed-in user, in front of the relay that forwards what an app sends.
    final analytics = lazily(
      () => const Pipeline()
          .addMiddleware(
            relayGuard(
              verifier: AdminCallerVerifier(
                firebase.adminApp,
                projectNumber: need('PROJECT_NUMBER'),
              ),
              path: 'collect',
              requireUser: true,
              maxBodyBytes: guardMaxBodyBytes,
              log: stderr.writeln,
            ),
          )
          .addHandler(
            analyticsRelay(
              measurementId: need('GA_MEASUREMENT_ID'),
              apiSecret: gaApiSecret.value().trim(),
              allowedAppIds: list('ALLOWED_APP_IDS'),
              client: client,
              log: stderr.writeln,
            ),
          ),
    );
    firebase.https.onRequest(
      name: 'analytics',
      // ignore: non_const_argument_for_const_parameter
      options: HttpsOptions(
        invoker: const Invoker.public(),
        region: const Region(SupportedRegion.europeWest1),
        serviceAccount: const ServiceAccount(
          'dart-functions@flutter-sdk.iam.gserviceaccount.com',
        ),
        timeoutSeconds: const TimeoutSeconds(10),
        concurrency: const Concurrency(80),
        maxInstances: const Instances(2),
        secrets: [gaApiSecret],
      ),
      (Request request) => analytics(request),
    );

    final google = lazily(
      () => googleToken(
        clientId: need('GOOGLE_CLIENT_ID'),
        clientSecret: googleClientSecret.value().trim(),
        client: client,
      ),
    );
    firebase.https.onRequest(
      name: 'googletoken',
      // ignore: non_const_argument_for_const_parameter
      options: HttpsOptions(
        invoker: const Invoker.public(),
        region: const Region(SupportedRegion.europeWest1),
        serviceAccount: const ServiceAccount(
          'dart-functions@flutter-sdk.iam.gserviceaccount.com',
        ),
        timeoutSeconds: const TimeoutSeconds(10),
        concurrency: const Concurrency(80),
        maxInstances: const Instances(2),
        secrets: [googleClientSecret],
      ),
      (Request request) => google(request),
    );
  });
}
