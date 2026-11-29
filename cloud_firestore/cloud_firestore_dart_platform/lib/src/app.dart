import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart' as core;
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart'
    show defaultFirebaseAppName;
import 'package:flutter/foundation.dart' show kIsWeb;

/// Returns the token provider that the Firestore requests of the FlutterFire
/// [app] use, or null for requests without a user.
///
/// See `CloudFirestoreDart.use` for how it is called.
typedef TokenProviderFactory =
    dart_app.AuthTokenProvider? Function(core.FirebaseApp app);

/// The `firebase_app_dart` options for the FlutterFire [options].
///
/// The two packages use the same field names. An empty optional value becomes
/// null; `recaptchaSiteKey` has no counterpart and is dropped.
/// `cloud_firestore_dart_flutterfire` maps the options the same way, so both
/// packages agree on the `firebase_app_dart` app of a FlutterFire app.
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
/// repository or `cloud_firestore_dart_flutterfire` set up) keeps the token
/// provider it has; when it has none it gets the one that [tokenProviderFor]
/// returns. Otherwise the app is created with the mapped options and the token
/// provider that [tokenProviderFor] returns. Throws a [StateError] when an
/// existing app has other options or the FlutterFire app was created again
/// with other options, and `firebase_core`'s `no-app`
/// [core.FirebaseException] when the FlutterFire app no longer exists: no
/// `firebase_app_dart` app is created for a deleted FlutterFire app.
///
/// The app this function created is deleted with its FlutterFire app
/// (`FirebaseApp.delete` of `firebase_core`), which shuts down its
/// `cloud_firestore_dart` instances. A FlutterFire app created again under
/// the name, also with the same options, therefore gets a new
/// `firebase_app_dart` app and [tokenProviderFor] is asked again: the earlier
/// provider belongs to the deleted app (`firebase_auth` disposes the
/// `FirebaseAuth` of a deleted app, and `FirebaseAuth.instanceFor` returns
/// another one for the new app). An app that another package set up is not
/// deleted, and neither is that of the default app outside the web, whose
/// `delete()` always fails.
///
/// The Firestore, Storage, Remote Config and Analytics platform packages of
/// this repository each have a copy of this function that behaves the same.
dart_app.FirebaseApp dartAppFor(
  core.FirebaseApp app,
  TokenProviderFactory? tokenProviderFor,
) {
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
