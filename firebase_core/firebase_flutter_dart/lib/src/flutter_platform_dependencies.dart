import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:firebase_app_dart/platform_dependencies.dart';
import 'package:flutter/widgets.dart';
import 'package:rxdart/rxdart.dart';

/// The [PlatformDependencies] of a Flutter app: the app lifecycle and, when given, connectivity
/// events.
///
/// * [onBackgroundChanged] emits `true` when the app is paused (Android, iOS) and `false` when it
///   resumes.
/// * [onNetworkConnected] carries the events of the `connectivity` stream passed to the
///   constructor. Without one it never emits, and Firestore keeps its own detector (it watches
///   the addresses of the network interfaces while a stream is failing). To use a plugin, map its
///   events to `bool`:
///
///   ```dart
///   FlutterPlatformDependencies(
///     connectivity: Connectivity().onConnectivityChanged.map(
///       (List<ConnectivityResult> r) => r.any((ConnectivityResult c) => c != ConnectivityResult.none),
///     ),
///   );
///   ```
/// * [onExit] registers what runs when a desktop app is asked to quit (Cmd-Q, the last window
///   closed), before it exits.
///
/// The constructor calls `WidgetsFlutterBinding.ensureInitialized()`. `FirebaseFlutter.initialize`
/// creates one; create your own only to pass it there.
class FlutterPlatformDependencies extends PlatformDependencies {
  /// Starts listening to the app lifecycle and to [connectivity].
  FlutterPlatformDependencies({Stream<bool>? connectivity}) {
    WidgetsFlutterBinding.ensureInitialized();
    _lifecycle = AppLifecycleListener(
      onPause: () => _background.add(true),
      onResume: () => _background.add(false),
      onExitRequested: _exit,
    );
    _connectivity = connectivity?.listen(_network.add);
  }

  final BehaviorSubject<bool> _background = BehaviorSubject<bool>.seeded(
    false,
  );
  final BehaviorSubject<bool> _network = BehaviorSubject<bool>.seeded(true);
  final List<Future<void> Function()> _exitActions =
      <Future<void> Function()>[];
  late final AppLifecycleListener _lifecycle;
  StreamSubscription<bool>? _connectivity;
  bool _disposed = false;

  @override
  BehaviorSubject<bool> get onBackgroundChanged => _background;

  @override
  BehaviorSubject<bool> get onNetworkConnected => _network;

  /// Runs [action] when a desktop app is asked to quit, after the actions registered before it.
  /// An action that throws does not stop the others or the exit.
  void onExit(Future<void> Function() action) => _exitActions.add(action);

  Future<AppExitResponse> _exit() async {
    for (final Future<void> Function() action in _exitActions) {
      try {
        await action();
      } on Object catch (e) {
        debugPrint('firebase_flutter_dart: an exit action failed: $e');
      }
    }
    await dispose();
    return AppExitResponse.exit;
  }

  /// Stops listening to the lifecycle and to the connectivity stream, and closes the subjects.
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _lifecycle.dispose();
    await _connectivity?.cancel();
    await _background.close();
    await _network.close();
  }
}
