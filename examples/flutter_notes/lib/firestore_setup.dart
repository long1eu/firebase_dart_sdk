import 'package:firebase_dart_flutter/firebase_dart_flutter.dart';
import 'package:firebase_dart_flutter/firestore.dart';

// The backend, from --dart-define. By default the app talks to a Firestore
// emulator on 127.0.0.1:8080 (on the Android emulator, pass
// --dart-define=EMULATOR_HOST=10.0.2.2). For a real project pass
// --dart-define=USE_EMULATOR=false and the values of a web app of the project
// (Firebase console, Project settings, Your apps).
const bool useEmulator = bool.fromEnvironment(
  'USE_EMULATOR',
  defaultValue: true,
);
const String emulatorHost = String.fromEnvironment(
  'EMULATOR_HOST',
  defaultValue: '127.0.0.1',
);
const int emulatorPort = int.fromEnvironment(
  'EMULATOR_PORT',
  defaultValue: 8080,
);
// A `demo-` project id never reaches a real project.
const String projectId = String.fromEnvironment(
  'PROJECT_ID',
  defaultValue: 'demo-notes',
);
// The emulator needs no key; an empty key is not sent.
const String apiKey = String.fromEnvironment('API_KEY');
const String applicationId = String.fromEnvironment(
  'APP_ID',
  defaultValue: '1:1234567890:web:0123456789abcdef',
);

const FirebaseOptions options = FirebaseOptions(
  apiKey: apiKey,
  appId: applicationId,
  projectId: projectId,
);

/// The default settings (a persistent cache), on the emulator unless
/// USE_EMULATOR=false.
Settings firestoreSettings() => useEmulator
    ? Settings().withEmulator(emulatorHost, emulatorPort)
    : Settings();
