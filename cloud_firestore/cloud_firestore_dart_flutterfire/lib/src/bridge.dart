import 'dart:async';

import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_app_dart/platform_dependencies.dart';
import 'package:firebase_auth/firebase_auth.dart' as flutterfire;
import 'package:firebase_core/firebase_core.dart' as flutterfire;

import 'auth_token_provider.dart';
import 'options.dart';

/// The common case in one call: a `cloud_firestore_dart` instance for a FlutterFire app and its signed-in user.
///
/// ```dart
/// await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
/// final FirebaseFirestore firestore = await FlutterFireBridge.firestore();
/// ```
abstract final class FlutterFireBridge {
  /// The default timeout of [firestore] for the first event of `idTokenChanges()`.
  static const Duration defaultReadyTimeout = Duration(seconds: 5);

  /// The `firebase_app_dart` app with the name and the options of the FlutterFire [app] (default:
  /// `Firebase.app()`), created on the first call and returned by later ones. See [dartAppFor].
  static FirebaseApp app({
    flutterfire.FirebaseApp? app,
    PlatformDependencies? dependencies,
  }) {
    final flutterfire.FirebaseApp source = app ?? flutterfire.Firebase.app();
    return dartAppFor(source.name, source.options, dependencies: dependencies);
  }

  /// The `cloud_firestore_dart` instance of the database [databaseId] for the FlutterFire [app] (default: `Firebase.app()`),
  /// authenticated as the user of [auth] (default: the `FirebaseAuth` of [app]).
  ///
  /// On the first call for an app it creates the `firebase_app_dart` app with the same name and options
  /// ([dartAppFor]), with a [FlutterFireAuthTokenProvider] for [auth] and [appCheckProvider] (for example a
  /// `FlutterFireAppCheckProvider`) as its token providers. Before it creates the Firestore instance it waits, up
  /// to [readyTimeout], for the plugin to report its user, so that the instance starts with the restored user
  /// instead of switching to it a moment later.
  ///
  /// Later calls return the same instance for the same [databaseId], as `FirebaseFirestore.instanceFor` does; [settings]
  /// and [openDatabase] follow the rules of `FirebaseFirestore.instanceFor`.
  ///
  /// Throws a [StateError] when a `firebase_app_dart` app of that name exists with other options, with a
  /// token provider that is not a [FlutterFireAuthTokenProvider], or with one that is closed (the FlutterFire
  /// app it was made for was deleted): delete that `firebase_app_dart` app first.
  ///
  /// Also throws a [StateError] when no FlutterFire app of the name of [app] exists now, or when the one that
  /// exists has other options than [app] (it was deleted and created again): pass the current app. Without
  /// [auth], the `FirebaseAuth` is the one of the current app of that name (`Firebase.app(name)`), never of an
  /// [app] object that was deleted.
  static Future<FirebaseFirestore> firestore({
    flutterfire.FirebaseApp? app,
    flutterfire.FirebaseAuth? auth,
    String databaseId = '(default)',
    Settings? settings,
    OpenDatabase? openDatabase,
    PlatformDependencies? dependencies,
    AppCheckTokenProvider? appCheckProvider,
    Duration readyTimeout = defaultReadyTimeout,
  }) async {
    final flutterfire.FirebaseApp source = app ?? flutterfire.Firebase.app();
    final FirebaseApp dartApp;
    FlutterFireAuthTokenProvider? created;
    final FirebaseApp? existing = existingDartApp(source.name);
    if (existing == null) {
      final flutterfire.FirebaseApp current = _currentAppOf(source);
      created = FlutterFireAuthTokenProvider(
        auth ?? flutterfire.FirebaseAuth.instanceFor(app: current),
      );
      dartApp = dartAppFor(
        source.name,
        source.options,
        dependencies: dependencies,
        authProvider: created,
        appCheckProvider: appCheckProvider,
      );
    } else {
      dartApp = dartAppFor(source.name, source.options);
      final AuthTokenProvider current = dartApp.authProvider;
      if (identical(current, dartApp)) {
        // The app has no token provider yet.
        final flutterfire.FirebaseApp currentApp = _currentAppOf(source);
        dartApp.appCheckProvider ??= appCheckProvider;
        created = FlutterFireAuthTokenProvider(
          auth ?? flutterfire.FirebaseAuth.instanceFor(app: currentApp),
        );
        dartApp.authProvider = created;
      } else if (current is! FlutterFireAuthTokenProvider) {
        throw StateError(
          'The firebase_app_dart app "${dartApp.name}" already has the token provider '
          '${current.runtimeType}.',
        );
      } else if (current.isClosed) {
        throw StateError(
          'The token provider of the firebase_app_dart app "${dartApp.name}" is closed: the FlutterFire app it '
          'was made for was deleted, or its FirebaseAuth disposed. Delete the firebase_app_dart app '
          '(FlutterFireBridge.app(app: ...).delete()) and call FlutterFireBridge.firestore again.',
        );
      } else {
        _currentAppOf(source);
      }
    }
    if (created != null) {
      await created.ready.timeout(readyTimeout, onTimeout: () {});
    }
    return FirebaseFirestore.instanceFor(
      app: dartApp,
      databaseId: databaseId,
      settings: settings,
      openDatabase: openDatabase,
    );
  }

  /// The FlutterFire app of the name of [source] that exists now. Throws a [StateError] when there is none, or
  /// when its options are not those of [source]: a `FirebaseAuth` is only ever made for the current app.
  static flutterfire.FirebaseApp _currentAppOf(flutterfire.FirebaseApp source) {
    final String name = source.name;
    final flutterfire.FirebaseApp current;
    try {
      current = flutterfire.Firebase.app(name);
    } on Object {
      throw StateError(
        'No FlutterFire app named "$name" exists: it was deleted. Pass the current app to '
        'FlutterFireBridge.firestore.',
      );
    }
    if (current.options != source.options) {
      throw StateError(
        'The FlutterFire app "$name" that exists now has other options than the app passed to '
        'FlutterFireBridge.firestore: that app was deleted and another created under its name. Pass the current '
        'app.',
      );
    }
    return current;
  }

  /// Completes when the Firestore instances of the FlutterFire [app] (default: `Firebase.app()`) work for the
  /// user that `FirebaseAuth.currentUser` returns now. Call it after a sign-in or a sign-out when the next write
  /// must belong to the new user (see [FlutterFireAuthTokenProvider.waitForCurrentUser]).
  ///
  /// ```dart
  /// await FirebaseAuth.instance.signInAnonymously();
  /// await FlutterFireBridge.waitForCurrentUser();
  /// ```
  ///
  /// Throws a [StateError] when the app was not set up by [firestore] (or has another token provider), and a
  /// [TimeoutException] when the plugin does not report the user in time.
  static Future<void> waitForCurrentUser({flutterfire.FirebaseApp? app}) {
    final String name = (app ?? flutterfire.Firebase.app()).name;
    final AuthTokenProvider? provider = existingDartApp(name)?.authProvider;
    if (provider is! FlutterFireAuthTokenProvider) {
      throw StateError(
        'The firebase_app_dart app "$name" has no FlutterFireAuthTokenProvider: create it with '
        'FlutterFireBridge.firestore.',
      );
    }
    return provider.waitForCurrentUser();
  }
}
