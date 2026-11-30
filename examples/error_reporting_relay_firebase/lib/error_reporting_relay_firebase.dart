/// The relay as a Firebase function, kept apart from `bin/server.dart` so that a test can drive it.
library;

import 'package:error_reporting_relay/error_reporting_relay.dart';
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

/// The whole relay behind its checks, configured from [environment] (README.md lists the variables). Throws
/// [BadSetting] when one is missing or wrong.
///
/// App Check is always required: no variable turns it off. A signed-in user is required unless `REQUIRE_USER` is
/// `false`.
Handler firebaseErrorRelay({
  required Map<String, String> environment,
  required CallerVerifier Function(String projectNumber) verifier,
  required Future<String> Function({bool forceRefresh}) accessToken,
  required void Function(String message) log,
  http.Client? client,
}) {
  String? value(String name) {
    final String? raw = environment[name]?.trim();
    return raw == null || raw.isEmpty ? null : raw;
  }

  String required(String name) => value(name) ?? (throw BadSetting(name));

  final String projectId = required('GCLOUD_PROJECT');
  final bool requireUser = switch (value('REQUIRE_USER')) {
    null || 'true' => true,
    'false' => false,
    _ => throw const BadSetting('REQUIRE_USER'),
  };
  final String projectNumber = required('PROJECT_NUMBER');
  if (!RegExp(r'^\d{1,30}$').hasMatch(projectNumber)) {
    throw const BadSetting('PROJECT_NUMBER');
  }
  final Set<String> services = required('SERVICES')
      .split(',')
      .map((String s) => s.trim())
      .where((String s) => s.isNotEmpty)
      .toSet();
  if (services.isEmpty) {
    throw const BadSetting('SERVICES');
  }
  Map<String, Set<String>>? servicesByApp;
  if (environment.containsKey('APP_SERVICES')) {
    servicesByApp = <String, Set<String>>{};
    for (final String pair in required('APP_SERVICES').split(',')) {
      final List<String> parts = pair
          .split('@')
          .map((String s) => s.trim())
          .toList();
      if (parts.length != 2 || parts.any((String s) => s.isEmpty)) {
        throw const BadSetting('APP_SERVICES');
      }
      servicesByApp.putIfAbsent(parts[1], () => <String>{}).add(parts[0]);
    }
  }
  final CallerVerifier callers;
  try {
    callers = verifier(projectNumber);
  } on ArgumentError {
    // Thrown when ID tokens would be accepted unsigned.
    throw const BadSetting('FIREBASE_AUTH_EMULATOR_HOST');
  }
  return contain(
    const Pipeline()
        .addMiddleware(
          relayGuard(
            verifier: callers,
            path: 'errors',
            requireUser: requireUser,
            log: log,
          ),
        )
        .addHandler(
          errorReportingRelay(
            projectId: projectId,
            services: services,
            servicesByApp: servicesByApp,
            accessToken: accessToken,
            client: client,
            log: log,
          ),
        ),
    log: log,
  );
}
