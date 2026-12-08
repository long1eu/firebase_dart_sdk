/// The configuration of the `firebase_data_connect` override package: the signed-in user and
/// App Check of the Data Connect calls, and the `firebase_core` of Linux.
///
/// The app needs this library only to change the defaults:
///
/// * the calls go as the signed-in user of the auth implementation registered at the start of
///   `main` (`FirebaseAuthDart.use()` of `firebase_auth_dart_platform`, `useFirebaseDart()` of
///   `firebase_desktop_dart`, or `FlutterFireBridge.useAuthForAdapters()` of
///   `cloud_firestore_dart_flutterfire` for the official `firebase_auth`), and without a user
///   when there is none;
/// * they carry no App Check token;
/// * on Linux, Flutter calls [FirebaseDataConnectDart.registerWith] before `main`, which
///   installs a small pure-Dart `firebase_core` when nothing else did.
library;

import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';

import 'src/app.dart';
import 'src/core.dart';
import 'src/firebase_data_connect.dart';

export 'src/app.dart' show AppCheckProviderFactory, TokenProviderFactory;

/// Configures the `firebase_data_connect` override package.
abstract final class FirebaseDataConnectDart {
  /// Called by Flutter's plugin registrant on Linux, before `main` runs. Same as [use] without
  /// arguments, except under `flutter test` (`FLUTTER_TEST` is set), where it leaves
  /// `firebase_core` alone so that `setupFirebaseCoreMocks` keeps working; a test that wants the
  /// Dart core calls [use].
  static void registerWith() {
    use(useDartCore: _runningUnderFlutterTest() ? false : null);
  }

  /// Configures the Data Connect calls of every FlutterFire app. Call it at the start of `main`,
  /// before `Firebase.initializeApp` and the first `FirebaseDataConnect.instanceFor` (which the
  /// generated connector's `instance` calls); calling it again replaces the configuration.
  ///
  /// * [tokenProviderFor] returns the token provider of the calls of a FlutterFire app:
  ///   `FirebaseAuthDart.userAuthFor(app)` of `firebase_auth_dart_platform`, or a
  ///   `FlutterFireAuthTokenProvider` of `cloud_firestore_dart_flutterfire`. It is called once
  ///   per app. **Without it** the calls go as the signed-in user of the auth implementation
  ///   registered at the start of `main` (`FirebaseAuthDart.use()`, or
  ///   `FlutterFireBridge.useAuthForAdapters()` for the official `firebase_auth`), and carry no
  ///   user when none is registered. It must not return null (a [StateError]), and every
  ///   platform package of this repository used on one app must get the same one, or none.
  /// * [appCheckProviderFor] returns the App Check token provider of the calls of a FlutterFire
  ///   app; for the official `firebase_app_check`, a `FlutterFireAppCheckProvider` of
  ///   `cloud_firestore_dart_flutterfire`. It is called once per app. Without it, or when it
  ///   returns null, the calls carry no App Check token.
  /// * [useDartCore] replaces the default (method channel) implementation of `firebase_core` with
  ///   a small pure-Dart one. By default (null) that happens only on Linux; pass true to do it on
  ///   any platform (for example in tests), false to never do it. Any other implementation is
  ///   kept, also with true: the core another adapter of this repository installed first, or one
  ///   of the application's own.
  ///
  /// A `firebase_app_dart` app that already exists with the name of the FlutterFire app (another
  /// adapter of this repository may have made it) is used as it is, with its own providers; a
  /// slot it has empty gets the provider of this configuration.
  ///
  /// Throws a [StateError] once an instance was created: the configuration is read then.
  static void use({
    TokenProviderFactory? tokenProviderFor,
    AppCheckProviderFactory? appCheckProviderFor,
    bool? useDartCore,
  }) {
    if (FirebaseDataConnect.anyCreated) {
      throw StateError(
        'FirebaseDataConnectDart.use must be called before the first '
        'FirebaseDataConnect.instanceFor.',
      );
    }
    FirebaseDataConnect.config = DataConnectDartConfig(
      tokenProviderFor: tokenProviderFor,
      appCheckProviderFor: appCheckProviderFor,
    );
    installCoreIfNeeded(force: useDartCore);
  }
}

/// Whether the program runs under `flutter test`, which sets `FLUTTER_TEST`.
bool _runningUnderFlutterTest() =>
    !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');
