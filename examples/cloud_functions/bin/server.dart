// Sign in with Apple's relay as a function: its handler behind one `onRequest`; `.env` has the setting (README.md).
// Without it the function answers 503.
import 'dart:io';

import 'package:cloud_functions/apple_relay.dart';
import 'package:firebase_functions/firebase_functions.dart';
import 'package:shelf/shelf.dart' show Handler;

String env(String name) => Platform.environment[name]?.trim() ?? '';

/// [name], or an error that says which setting is missing, never its value.
String need(String name) =>
    env(name).isEmpty ? throw ArgumentError('$name is not set') : env(name);

/// Made on the first request: the settings have a value only then.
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
  });
}
