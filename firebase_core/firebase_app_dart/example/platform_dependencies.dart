// PlatformDependencies: connectivity events from your own source and a
// storage of your own.
//
//     dart run example/platform_dependencies.dart
//
// Needs nothing else: no emulator, no network. The connectivity events are
// simulated with a timer; in a Flutter app they come from a plugin such as
// connectivity_plus. Firestore (cloud_firestore_dart) listens to them: a
// `true` restarts its failed streams at once instead of after their backoff.

import 'dart:async';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_app_dart/platform_dependencies.dart';

/// A [LocalStorage] on top of a map. A real one writes to disk (for example
/// with shared_preferences): [get] is synchronous, so load the values before
/// you create the app.
class MapStorage extends LocalStorage {
  /// The stored values.
  final Map<String, String> values = <String, String>{};

  @override
  String? get(String key) => values[key];

  @override
  Future<void> set(String key, String? value) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

Future<void> main() async {
  // Fed by your connectivity source. The app listens to it once, when it is
  // created; it need not replay its value.
  final StreamController<bool> connectivity = StreamController<bool>();
  // Where the app keeps its settings.
  final MapStorage settings = MapStorage();
  final FirebaseApp app = FirebaseApp.withOptions(
    const FirebaseOptions(
      apiKey: '<YOUR_API_KEY>',
      appId: '1:1234567890:dart:example',
      projectId: 'my-project',
    ),
    dependencies: PlatformDependencies(
      onNetworkConnectedChange: connectivity.stream,
      storage: settings,
    ),
  );

  print('connected at start: ${app.isNetworkConnected}');

  // What a service such as Firestore sees.
  final StreamSubscription<bool> subscription = app.onNetworkConnectedChange
      .listen((bool connected) => print('connected: $connected'));

  // Simulated events of a connectivity plugin.
  await Future<void>.delayed(const Duration(milliseconds: 10));
  connectivity.add(false);
  await Future<void>.delayed(const Duration(milliseconds: 10));
  connectivity.add(true);
  await Future<void>.delayed(const Duration(milliseconds: 10));
  await subscription.cancel();

  // The app writes its own settings to the storage you gave it.
  await app.setAutomaticDataCollectionEnabled(false);
  print('stored settings: ${settings.values}');

  await app.delete();
  await connectivity.close();
}
