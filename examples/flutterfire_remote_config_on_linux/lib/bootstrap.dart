import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_remote_config/firebase_remote_config.dart';
import 'package:flutter/widgets.dart';

/// The options of the Firebase project, from `--dart-define` values. Nothing
/// is committed: pass the values of a web app of your project (the Firebase
/// console, or `firebase apps:sdkconfig web`).
abstract final class AppConfig {
  /// `apiKey` of the web app.
  static const String apiKey = String.fromEnvironment('API_KEY');

  /// `appId` of the web app, `1:<project number>:web:<id>`.
  static const String appId = String.fromEnvironment('APP_ID');

  /// `projectId` of the project.
  static const String projectId = String.fromEnvironment('PROJECT_ID');

  /// `messagingSenderId` (the project number). Realtime updates need it, or an
  /// [appId] that starts with `1:<project number>:`.
  static const String senderId = String.fromEnvironment('SENDER_ID');

  /// The minimum fetch interval in seconds. The default 0 lets "Fetch again"
  /// reach the server every time; an app would keep the 12 hours of the SDK.
  static const int minFetchIntervalSeconds = int.fromEnvironment(
    'MIN_FETCH_INTERVAL',
  );
}

/// The in-app defaults: what the reads answer before the first fetch, and for
/// a parameter the template does not have.
const Map<String, dynamic> remoteConfigDefaults = <String, dynamic>{
  'welcome_message': 'Hello from the in-app defaults',
  'new_layout_enabled': false,
  'max_items': 2,
  'theme_json': '{"seed": "#757575", "label": "grey (default)"}',
  'ab_group': '?',
};

bool _started = false;

/// Initializes Firebase and Remote Config once: the same calls as in an app on
/// the official plugins.
Future<void> bootstrap() async {
  if (_started) {
    return;
  }
  _started = true;
  WidgetsFlutterBinding.ensureInitialized();
  if (AppConfig.apiKey.isEmpty ||
      AppConfig.appId.isEmpty ||
      AppConfig.projectId.isEmpty) {
    throw StateError(
      'Pass the options of your project: --dart-define=API_KEY=... '
      '--dart-define=APP_ID=... --dart-define=PROJECT_ID=... '
      '--dart-define=SENDER_ID=...',
    );
  }
  await Firebase.initializeApp(
    options: const FirebaseOptions(
      apiKey: AppConfig.apiKey,
      appId: AppConfig.appId,
      messagingSenderId: AppConfig.senderId,
      projectId: AppConfig.projectId,
    ),
  );
  final FirebaseRemoteConfig remoteConfig = FirebaseRemoteConfig.instance;
  await remoteConfig.setConfigSettings(
    RemoteConfigSettings(
      fetchTimeout: const Duration(seconds: 30),
      minimumFetchInterval: const Duration(
        seconds: AppConfig.minFetchIntervalSeconds,
      ),
    ),
  );
  await remoteConfig.setDefaults(remoteConfigDefaults);
  // Loads the values activated by an earlier run from the store on disk.
  await remoteConfig.ensureInitialized();
}
