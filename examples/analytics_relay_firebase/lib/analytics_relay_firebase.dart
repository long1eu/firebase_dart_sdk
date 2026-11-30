/// The relay as a Firebase function, kept apart from `bin/server.dart` so that a test can drive it.
library;

import 'package:analytics_relay/analytics_relay.dart';
import 'package:http/http.dart' as http;
import 'package:relay_guard/relay_guard.dart';
import 'package:shelf/shelf.dart';

import 'contain.dart';

/// A setting that is missing or wrong. Names the variable only, never its value.
final class BadSetting implements Exception {
  const BadSetting(this.name);

  final String name;

  @override
  String toString() => 'Missing or wrong setting: $name';
}

/// The whole relay behind its checks, configured from [environment] (README.md lists the variables) and
/// [apiSecret]. Throws [BadSetting] when a value is missing or wrong.
///
/// App Check is always required: no variable turns it off. A signed-in user is required unless `REQUIRE_USER` is
/// `false`.
Handler firebaseAnalyticsRelay({
  required Map<String, String> environment,
  required String apiSecret,
  required CallerVerifier Function(String projectNumber) verifier,
  required void Function(String message) log,
  http.Client? client,
}) {
  String? value(String name) {
    final String? raw = environment[name]?.trim();
    return raw == null || raw.isEmpty ? null : raw;
  }

  String required(String name) => value(name) ?? (throw BadSetting(name));

  required('GCLOUD_PROJECT');
  final bool requireUser = switch (value('REQUIRE_USER')) {
    null || 'true' => true,
    'false' => false,
    _ => throw const BadSetting('REQUIRE_USER'),
  };
  final String projectNumber = required('PROJECT_NUMBER');
  if (!RegExp(r'^\d{1,30}$').hasMatch(projectNumber)) {
    throw const BadSetting('PROJECT_NUMBER');
  }
  final CollectionRegion region = switch (value('GA_REGION')) {
    null || 'global' => CollectionRegion.global,
    'eu' => CollectionRegion.eu,
    _ => throw const BadSetting('GA_REGION'),
  };
  final String measurementId = required('GA_MEASUREMENT_ID');
  final String secret = apiSecret.trim();
  if (secret.isEmpty) {
    throw const BadSetting('GA_API_SECRET');
  }
  Set<String>? allowedAppIds;
  if (environment.containsKey('ALLOWED_APP_IDS')) {
    allowedAppIds = required('ALLOWED_APP_IDS')
        .split(',')
        .map((String s) => s.trim())
        .where((String s) => s.isNotEmpty)
        .toSet();
    if (allowedAppIds.isEmpty) {
      throw const BadSetting('ALLOWED_APP_IDS');
    }
  }
  final CallerVerifier callers;
  try {
    callers = verifier(projectNumber);
  } on ArgumentError {
    // Thrown when ID tokens would be accepted unsigned.
    throw const BadSetting('FIREBASE_AUTH_EMULATOR_HOST');
  }
  final Handler relay;
  try {
    relay = analyticsRelay(
      measurementId: measurementId,
      apiSecret: secret,
      region: region,
      allowedAppIds: allowedAppIds,
      client: client,
      log: log,
    );
  } on ArgumentError catch (e) {
    throw BadSetting(
      e.name == 'apiSecret' ? 'GA_API_SECRET' : 'GA_MEASUREMENT_ID',
    );
  }
  return contain(
    const Pipeline()
        .addMiddleware(
          relayGuard(
            verifier: callers,
            path: 'collect',
            requireUser: requireUser,
            maxBodyBytes: guardMaxBodyBytes,
            // The relay's own defaults.
            maxPerAppPerMinute: 600,
            maxPerMinute: 3000,
            log: log,
          ),
        )
        .addHandler(relay),
    log: log,
  );
}
