/// For an app on FlutterFire's `firebase_core`: [readAppIdentityAtInitializeApp] has
/// `Firebase.initializeApp` read the running app's identity first. The FlutterFire adapters of
/// this repository (`cloud_firestore_dart_platform`, `firebase_auth_dart_platform`,
/// `firebase_remote_config_dart_platform`) call it from their `use()`.
library;

import 'dart:io' show Platform;

import 'package:firebase_app_identity/firebase_app_identity.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/foundation.dart';

/// On Android, has every `Firebase.initializeApp` first pass the running
/// app's package name and signing SHA-1 to `FirebaseOptions.setAndroidApp` of
/// `firebase_app_dart` (through [AppIdentity.setAndroidApp]), so that an API key limited to the app accepts
/// the requests of the clients made after it. FlutterFire's options have no
/// Android values of their own.
///
/// The read is a platform channel call, which needs the binding, and `use`
/// and `registerWith` are synchronous: so `firebase_core`'s implementation
/// is wrapped, and the read is awaited inside `initializeApp`, before the
/// app exists and so before any client of it. It runs once; a failed read is
/// printed and the app goes on without the values.
///
/// Only the native implementation (`MethodChannelFirebase`) is wrapped, so
/// the adapters that each call this (Firestore, Auth, Remote Config) wrap it
/// once per process between them, and a pure-Dart core that an adapter
/// installed is left as it is (call [AppIdentity.setAndroidApp] yourself
/// then).
///
/// Nothing on the other platforms (iOS and macOS take the bundle ID from the
/// options), under `flutter test` (`FLUTTER_TEST` is set; there is no plugin
/// behind the channel), or when `firebase_core` was used already (it keeps
/// the implementation it read first): call this (or an adapter's `use`)
/// before `Firebase.initializeApp`.
void readAppIdentityAtInitializeApp() {
  if (kIsWeb ||
      defaultTargetPlatform != TargetPlatform.android ||
      Platform.environment.containsKey('FLUTTER_TEST')) {
    return;
  }
  final FirebasePlatform core = FirebasePlatform.instance;
  if (core is MethodChannelFirebase) {
    FirebasePlatform.instance = _AppIdentityCore(core);
  }
}

/// The wrapper [readAppIdentityAtInitializeApp] installs, for tests: it runs only on Android.
@visibleForTesting
FirebasePlatform wrapWithAppIdentityRead(MethodChannelFirebase core) =>
    _AppIdentityCore(core);

Future<void>? _read;

Future<void> _readOnce() =>
    _read ??= AppIdentity.setAndroidApp().catchError((Object error) {
      debugPrint(
        'firebase_app_identity: the package name and signing SHA-1 of the app '
        'could not be read ($error); requests go without them, and an API key '
        'limited to the Android app refuses them.',
      );
    });

/// [core] with [initializeApp] awaiting the read of the app's identity first.
///
/// A [MethodChannelFirebase] itself, so that it still counts as `firebase_core`'s
/// default implementation: an adapter's `use(useDartCore: true)` replaces it as it
/// replaces the unwrapped one.
class _AppIdentityCore extends MethodChannelFirebase {
  _AppIdentityCore(this.core);

  /// The implementation of `firebase_core` that does the work.
  final FirebasePlatform core;

  @override
  List<FirebaseAppPlatform> get apps => core.apps;

  @override
  FirebaseAppPlatform app([String name = defaultFirebaseAppName]) =>
      core.app(name);

  @override
  Future<FirebaseAppPlatform> initializeApp({
    String? name,
    FirebaseOptions? options,
  }) async {
    await _readOnce();
    return core.initializeApp(name: name, options: options);
  }
}
