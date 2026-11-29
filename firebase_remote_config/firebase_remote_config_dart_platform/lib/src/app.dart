import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart' as core;
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart'
    show defaultFirebaseAppName;
import 'package:flutter/foundation.dart' show kIsWeb;

/// Returns a token provider for the FlutterFire [app], or null for none.
///
/// Remote Config and Installations send no user token, so this package never
/// passes one; the type stays so that [dartAppFor] keeps the signature it has
/// in the other platform packages of this repository.
typedef TokenProviderFactory =
    dart_app.AuthTokenProvider? Function(core.FirebaseApp app);

/// Returns an App Check token provider for the FlutterFire [app], or null for
/// none.
///
/// Remote Config and Installations send no App Check token, so this package
/// never passes one; the type stays so that [dartAppFor] keeps the signature
/// it has in the other platform packages of this repository.
typedef AppCheckProviderFactory =
    dart_app.AppCheckTokenProvider? Function(core.FirebaseApp app);

/// The `firebase_app_dart` options for the FlutterFire [options].
///
/// The same mapping as `dartOptionsOf` of `cloud_firestore_dart_platform`, so
/// that the platform packages agree on the `firebase_app_dart` app of a
/// FlutterFire app and can share it. An empty optional value becomes null;
/// `recaptchaSiteKey` has no counterpart and is dropped.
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

/// The `firebase_app_dart` app with the name of the FlutterFire [app].
///
/// An existing app of that name (one that another platform package of this
/// repository or `cloud_firestore_dart_flutterfire` set up) keeps the
/// providers it has; when it has no token provider it gets the one that
/// [tokenProviderFor] returns, and when it has no App Check provider the one
/// that [appCheckProviderFor] returns. Otherwise the app is created with the
/// mapped options and the providers that [tokenProviderFor] and
/// [appCheckProviderFor] return. Throws a [StateError] when an existing app
/// has other options or the FlutterFire app was created again with other
/// options, and `firebase_core`'s `no-app` [core.FirebaseException] when the
/// FlutterFire app no longer exists: no `firebase_app_dart` app is created for
/// a deleted FlutterFire app.
///
/// The app this function created is deleted with its FlutterFire app
/// (`FirebaseApp.delete` of `firebase_core`). A FlutterFire app created again
/// under the name, also with the same options, therefore gets a new
/// `firebase_app_dart` app and the factories are asked again: the earlier
/// providers belong to the deleted app. An app that another package set up is
/// not deleted, and neither is that of the default app outside the web, whose
/// `delete()` always fails.
///
/// The Firestore, Storage, Remote Config and Analytics platform packages of
/// this repository each have a copy of this function that behaves the same.
dart_app.FirebaseApp dartAppFor(
  core.FirebaseApp app, {
  TokenProviderFactory? tokenProviderFor,
  AppCheckProviderFactory? appCheckProviderFor,
}) {
  // FlutterFire's Firebase.app throws no-app when the app was deleted.
  if (core.Firebase.app(app.name) != app) {
    throw StateError(
      'The Firebase app "${app.name}" was deleted and created again with '
      'other options. The instances of the earlier app are not replaced: use '
      'another app name for the new options, or restart the app.',
    );
  }
  final dart_app.FirebaseOptions options = dartOptionsOf(app.options);
  // Firebase.app(name) of firebase_app_dart throws when there is no app, and
  // Firebase.initializeApp is asynchronous: look the app up in the list.
  final dart_app.FirebaseApp? existing = dart_app.Firebase.apps
      .where((dart_app.FirebaseApp candidate) => candidate.name == app.name)
      .firstOrNull;
  if (existing != null) {
    if (existing.options != options) {
      throw StateError(
        'A firebase_app_dart app named "${app.name}" exists with other '
        'options than the FlutterFire app.',
      );
    }
    // An app without a token provider answers authProvider with itself.
    if (identical(existing.authProvider, existing)) {
      final dart_app.AuthTokenProvider? provider = tokenProviderFor?.call(app);
      if (provider != null) {
        existing.authProvider = provider;
      }
    }
    existing.appCheckProvider ??= appCheckProviderFor?.call(app);
    return existing;
  }
  final dart_app.FirebaseApp created = dart_app.FirebaseApp.withOptions(
    options,
    name: app.name,
  );
  final dart_app.AuthTokenProvider? provider = tokenProviderFor?.call(app);
  if (provider != null) {
    created.authProvider = provider;
  }
  created.appCheckProvider = appCheckProviderFor?.call(app);
  // firebase_core disposes the services of an app at the start of its
  // delete(), also when the delete then fails: it always does for the default
  // app, except on the web. Keep the app in that case.
  if (app.name != defaultFirebaseAppName || kIsWeb) {
    app.registerService<_DartAppOfFlutterFireApp>(
      _DartAppOfFlutterFireApp(),
      // Nothing when it is deleted already. Not the app of that name: by
      // then it may be one that another package set up.
      dispose: (_) => created.delete(),
    );
  }
  return created;
}

/// Registered with the FlutterFire app for which [dartAppFor] created a
/// `firebase_app_dart` app, to be told when that app is deleted.
class _DartAppOfFlutterFireApp implements core.FirebaseService {}
