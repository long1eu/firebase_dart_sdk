// Creates the Firestore instance from environment variables, so that the same
// program runs against the emulator and against a real project, and no
// project id or key is written into a file.
//
// The examples in examples/ carry the same copy of this file; copy it into
// your own program as it is.

import 'dart:io';

import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_auth_providers_dart/adc.dart';

/// Thrown when the environment does not say which backend to use.
class ConfigurationError implements Exception {
  ConfigurationError(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The Firestore instance that [environment] describes:
///
/// - `FIRESTORE_EMULATOR_HOST` (`host:port`): the emulator. The project is
///   `FIREBASE_PROJECT_ID`, or `demo-example`; a `demo-` project never reaches
///   a real one.
/// - Otherwise a real project: `FIREBASE_PROJECT_ID` is required, and the
///   requests carry Application Default Credentials (the key file named by
///   `GOOGLE_APPLICATION_CREDENTIALS`, `gcloud auth application-default
///   login`, or the metadata server on Cloud Run and Compute Engine). Those
///   credentials bypass security rules; access is decided by IAM (the
///   `Cloud Datastore User` role).
/// - `FIRESTORE_DATABASE`: a named database, default `(default)`.
/// - `FIREBASE_API_KEY`: the Web API key of the project, optional. It is sent
///   with every request when set; an empty key is not sent.
///
/// The memory cache is used (no `openDatabase`): nothing is written to disk.
/// [appName] names the `FirebaseApp`; a program that needs one instance can
/// leave it out.
FirebaseFirestore firestoreFromEnvironment({
  Map<String, String>? environment,
  String appName = defaultFirebaseAppName,
}) {
  final Map<String, String> env = environment ?? Platform.environment;
  final String? emulator = _nonEmpty(env['FIRESTORE_EMULATOR_HOST']);
  final String? projectId = _nonEmpty(env['FIREBASE_PROJECT_ID']);
  if (emulator == null && projectId == null) {
    throw ConfigurationError(
      'Set FIRESTORE_EMULATOR_HOST (host:port of a Firestore emulator) or '
      'FIREBASE_PROJECT_ID (a real project, with Application Default '
      'Credentials).',
    );
  }

  // Before the app is created: a refused emulator host leaves no app behind.
  final Settings settings = emulator == null
      ? Settings()
      : _emulatorSettings(emulator);

  final FirebaseApp app = FirebaseApp.withOptions(
    FirebaseOptions(
      apiKey: env['FIREBASE_API_KEY'] ?? '',
      // Any non-empty id works outside of Android and iOS.
      appId: '1:1234567890:dart:example',
      projectId: projectId ?? 'demo-example',
    ),
    name: appName,
  );
  if (emulator == null) {
    // Before the instance is created: it reads the provider of the app once.
    app.authProvider = applicationDefaultCredentials();
  }

  return FirebaseFirestore.instanceFor(
    app: app,
    databaseId: _nonEmpty(env['FIRESTORE_DATABASE']) ?? '(default)',
    settings: settings,
  );
}

/// The settings for the emulator at [hostAndPort]. `withEmulator` refuses what is not an emulator host (a
/// production host of Google or Firebase, a name with `_`, a port outside 1 to 65535). The error does not repeat
/// the value: it may be a mistyped secret, and it ends up in the logs.
Settings _emulatorSettings(String hostAndPort) {
  final int colon = hostAndPort.lastIndexOf(':');
  final String text = colon < 0 ? '' : hostAndPort.substring(colon + 1);
  // Decimal digits only: int.tryParse also reads `0x1F90`, `+8080` and ` 8080 `.
  final int? port = RegExp(r'^[0-9]{1,5}$').hasMatch(text)
      ? int.parse(text)
      : null;
  try {
    if (port == null) {
      throw ArgumentError('no port');
    }
    return Settings().withEmulator(hostAndPort.substring(0, colon), port);
  } on ArgumentError {
    throw ConfigurationError(
      'FIRESTORE_EMULATOR_HOST must be host:port of a Firestore emulator, for '
      'example 127.0.0.1:8080 or [::1]:8080.',
    );
  }
}

String? _nonEmpty(String? value) =>
    value == null || value.isEmpty ? null : value;
