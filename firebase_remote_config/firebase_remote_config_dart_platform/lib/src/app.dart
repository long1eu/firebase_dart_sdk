import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart' as core;

/// The `firebase_app_dart` options for the FlutterFire [options].
///
/// An empty optional value becomes null; `recaptchaSiteKey` has no counterpart
/// and is dropped.
dart_app.FirebaseOptions dartOptionsOf(core.FirebaseOptions options) {
  String? optional(String? value) =>
      value == null || value.isEmpty ? null : value;
  return dart_app.FirebaseOptions(
    apiKey: options.apiKey,
    appId: options.appId,
    messagingSenderId: optional(options.messagingSenderId),
    projectId: optional(options.projectId),
    authDomain: optional(options.authDomain),
    databaseURL: optional(options.databaseURL),
    storageBucket: optional(options.storageBucket),
    measurementId: optional(options.measurementId),
    trackingId: optional(options.trackingId),
    deepLinkURLScheme: optional(options.deepLinkURLScheme),
    androidClientId: optional(options.androidClientId),
    iosClientId: optional(options.iosClientId),
    iosBundleId: optional(options.iosBundleId),
    appGroupId: optional(options.appGroupId),
  );
}

/// The name of the `firebase_app_dart` app that this package makes for the
/// FlutterFire app named [appName].
///
/// Not [appName] itself: the other platform packages look their app up by that
/// name, and some install a token provider only on an app they create, so an
/// app made here would leave them unauthenticated. The quotes keep the white
/// space of [appName], which `firebase_app_dart` trims at the ends, so two
/// FlutterFire apps never get one name.
///
/// The store keys of the installation id and of the Remote Config records
/// contain this name: changing it gives every installed app a new id.
String ownAppName(String appName) =>
    'firebase_remote_config_dart_platform("$appName")';

/// Makes the `firebase_app_dart` app of the FlutterFire [app], which only this
/// package uses and deletes. It has no token and no App Check provider: Remote
/// Config and Installations send neither.
///
/// An app of that name is never adopted: `firebase_app_dart` throws.
dart_app.FirebaseApp createOwnApp(core.FirebaseApp app) =>
    dart_app.FirebaseApp.withOptions(
      dartOptionsOf(app.options),
      name: ownAppName(app.name),
    );
