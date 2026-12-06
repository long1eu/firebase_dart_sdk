import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/foundation.dart';

/// Installs [LinuxFirebaseCore] in place of `firebase_core`'s default (method
/// channel) implementation, which has nothing behind it on Linux: when
/// [force] is true on any platform, when it is null on Linux only, never when
/// it is false.
///
/// Any other core is kept, also when [force] is true. Every FlutterFire
/// adapter of this repository installs a pure-Dart core of its own by this
/// same rule (Firestore's is `DartFirebaseCore`), so in one app the first to
/// register provides `firebase_core`, the others keep it, and all of them see
/// the same apps, in any order. Nothing here depends on the type of the core
/// that is in place, so no adapter needs to know the classes of the others.
void installCoreIfNeeded({bool? force}) {
  final bool install =
      force ?? (!kIsWeb && defaultTargetPlatform == TargetPlatform.linux);
  if (install && FirebasePlatform.instance is MethodChannelFirebase) {
    FirebasePlatform.instance = LinuxFirebaseCore();
  }
}

/// A small pure-Dart [FirebasePlatform] for platforms where `firebase_core` has
/// no implementation (Linux), so that `Firebase.initializeApp` works there.
///
/// It keeps the apps in memory, and `Firebase.initializeApp` needs `options`:
/// there is no native configuration file to read them from.
class LinuxFirebaseCore extends FirebasePlatform {
  final Map<String, _App> _apps = <String, _App>{};

  @override
  List<FirebaseAppPlatform> get apps =>
      List<FirebaseAppPlatform>.unmodifiable(_apps.values);

  @override
  Future<FirebaseAppPlatform> initializeApp({
    String? name,
    FirebaseOptions? options,
  }) async {
    final String appName = name ?? defaultFirebaseAppName;
    final _App? existing = _apps[appName];
    if (options == null) {
      if (existing != null) {
        return existing;
      }
      throw FirebaseException(
        plugin: 'core',
        code: 'no-options',
        message:
            'Firebase.initializeApp needs options on this platform: there is '
            'no native configuration file to read them from.',
      );
    }
    if (existing != null) {
      if (existing.options != options) {
        throw duplicateApp(appName);
      }
      return existing;
    }
    return _apps[appName] = _App(this, appName, options);
  }

  @override
  FirebaseAppPlatform app([String name = defaultFirebaseAppName]) {
    final _App? app = _apps[name];
    if (app == null) {
      throw name == defaultFirebaseAppName
          ? coreNotInitialized()
          : noAppExists(name);
    }
    return app;
  }
}

class _App extends FirebaseAppPlatform {
  _App(this._core, super.name, super.options);

  final LinuxFirebaseCore _core;
  bool _dataCollectionEnabled = true;

  @override
  bool get isAutomaticDataCollectionEnabled => _dataCollectionEnabled;

  /// Removes the app. The `firebase_app_dart` app of the same name, which other
  /// pure-Dart packages (Firestore) keep for a FlutterFire app, is deleted too.
  /// That is any app of that name, with its providers: also one that the
  /// application or another package set up, which the other cores leave alone
  /// (there only the app that `dartAppFor` of a platform package of this
  /// repository created is deleted with the FlutterFire app). The default app
  /// cannot be deleted, as with the official implementation.
  @override
  Future<void> delete() async {
    if (name == defaultFirebaseAppName) {
      throw noDefaultAppDelete();
    }
    _core._apps.remove(name);
    for (final dart_app.FirebaseApp app in dart_app.Firebase.apps) {
      if (app.name == name) {
        await app.delete();
      }
    }
  }

  /// Stored only: nothing in this package collects data.
  @override
  Future<void> setAutomaticDataCollectionEnabled(bool enabled) async {
    _dataCollectionEnabled = enabled;
  }

  /// Accepted and ignored.
  @override
  Future<void> setAutomaticResourceManagementEnabled(bool enabled) async {}
}
