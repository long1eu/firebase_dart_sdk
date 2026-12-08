/// An implementation of FlutterFire's Realtime Database platform interface on
/// top of the pure-Dart client `firebase_database_dart`.
///
/// An app keeps the official `firebase_database` API
/// (`FirebaseDatabase.instance.ref('notes').onValue`), and
/// `firebase_database_dart` does the work underneath, over the Realtime
/// Database WebSocket protocol:
///
/// * On Linux, where neither `firebase_database` nor `firebase_core` has an
///   implementation, adding this package is enough: Flutter calls
///   [FirebaseDatabaseDart.registerWith] before `main`. That registration
///   has no token provider and the default persistence: the connection
///   authenticates as the signed-in user of the registered auth
///   implementation (no user when there is none) and keeps its data in
///   SQLite in the application support directory, unless `main` calls
///   [FirebaseDatabaseDart.use] with other settings before the first use.
/// * On Windows and macOS, the same when the app lists this package as a
///   direct dependency: it replaces FlutterFire's native `firebase_database`
///   plugin, which should leave the build (proven on Windows only; not
///   yet run on macOS). `firebase_core` stays native.
/// * On Android, iOS and the web, call [FirebaseDatabaseDart.use] at the start of
///   `main`, before the first use of Firebase, to replace the official
///   implementation.
///
/// ```dart
/// Future<void> main() async {
///   WidgetsFlutterBinding.ensureInitialized();
///   FirebaseDatabaseDart.use();
///   await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
///   await FirebaseDatabase.instance.ref('notes/today').set('Hello');
/// }
/// ```
library;

import 'dart:io' show Platform;

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database_dart/firebase_database_dart.dart' as fs;
import 'package:firebase_database_dart_platform/src/app.dart';
import 'package:firebase_database_dart_platform/src/core.dart';
import 'package:firebase_database_dart_platform/src/firebase_database.dart';
import 'package:firebase_database_platform_interface/firebase_database_platform_interface.dart';
import 'package:flutter/foundation.dart';

export 'package:firebase_database_dart_platform/src/app.dart'
    show AppCheckProviderFactory, TokenProviderFactory;
export 'package:firebase_database_dart_platform/src/firebase_database.dart'
    show DartFirebaseDatabase, DatabasePersistenceFactory;

/// Selects `firebase_database_dart` as the implementation of the official
/// `firebase_database` package.
abstract final class FirebaseDatabaseDart {
  static DartFirebaseDatabase? _registered;

  /// Whether [use] (or [registerWith]) made this package the Realtime
  /// Database implementation, and nothing replaced it since. Never reads
  /// [DatabasePlatform.instance] before this package set it (its getter
  /// would install the method-channel implementation).
  static bool get isRegistered {
    final DartFirebaseDatabase? registered = _registered;
    return registered != null &&
        identical(DatabasePlatform.instance, registered);
  }

  /// Called by Flutter's plugin registrant on the platforms this package
  /// declares in its pubspec (Linux, macOS and Windows), before `main`
  /// runs. Same as
  /// [use] without arguments, except under `flutter test` (`FLUTTER_TEST` is
  /// set), where it leaves `firebase_core` alone so that
  /// `setupFirebaseCoreMocks` keeps working; a test that wants the Dart core
  /// calls [use].
  static void registerWith() {
    use(useDartCore: _runningUnderFlutterTest() ? false : null);
  }

  /// Makes `firebase_database_dart` the implementation of `firebase_database`
  /// on any platform. Call it at the start of `main`, before `Firebase` or
  /// `FirebaseDatabase` is used. Calling it again replaces the whole
  /// configuration: [tokenProviderFor], [appCheckProviderFor] and
  /// [persistenceFor] left out of the later call are unset, not kept from the
  /// earlier one. A Dart core an earlier call installed stays installed.
  ///
  /// * [tokenProviderFor] returns the token provider of the connection of a
  ///   FlutterFire app: `FirebaseAuthDart.userAuthFor(app)` of
  ///   `firebase_auth_dart_platform`, or a `FlutterFireAuthTokenProvider` of
  ///   `cloud_firestore_dart_flutterfire`. Called when a client is created
  ///   and the `firebase_app_dart` app of its FlutterFire app has no token
  ///   provider yet; once it returned a provider, not again for that
  ///   `firebase_app_dart` app. An app that
  ///   this package created is deleted with the FlutterFire app on every
  ///   core, so a delete and create calls it again; one that another package
  ///   set up keeps its provider, and so does that of the default app
  ///   outside the web.
  ///   **Without it** the connection authenticates as the signed-in user of the auth
  ///   implementation registered at the start of `main`:
  ///   `firebase_auth_dart_platform` (its `FirebaseAuthDart.use()` registers
  ///   it), or the official `firebase_auth` after
  ///   `FlutterFireBridge.useAuthForAdapters()` of
  ///   `cloud_firestore_dart_flutterfire`. With none registered, or for an
  ///   app opted out there, the connection carries no user (enough for the emulator and
  ///   for open rules) and one line says so. Pass it only for another source
  ///   of tokens; it must not return null (a [StateError]), and every
  ///   platform package of this repository used on one app must get the same
  ///   one, or none: a [StateError] is thrown when it meets an app that
  ///   another package already runs as the default user.
  ///   The provider (also the default one)
  ///   is installed as a `TokenOnChangeProvider`, which passes its change
  ///   events on as they are. A `firebase_app_dart` app that already exists with the
  ///   name of the FlutterFire app keeps its own providers, and gets these
  ///   only where it has none.
  /// * [appCheckProviderFor] returns the App Check token provider of the
  ///   connection of a FlutterFire app (`FlutterFireAppCheckProvider` of
  ///   `cloud_firestore_dart_flutterfire` for the official
  ///   `firebase_app_check`). Called as [tokenProviderFor] is, when the
  ///   `firebase_app_dart` app has no App Check provider yet.
  /// * [persistenceFor] makes the clients keep their cache and pending writes
  ///   on disk (see [DatabasePersistenceFactory]). Without it they use
  ///   `firebase_database_dart_sqlite` in `firebase_database` under the
  ///   application support directory (`path_provider`), found when a client
  ///   opens its store; on the web, and under `flutter test`, every client is
  ///   in memory. `FirebaseDatabase.setPersistenceEnabled(false)` turns it
  ///   off for an instance; `setPersistenceEnabled(true)` without a factory
  ///   (on the web) prints a warning and stays in memory.
  /// * [useDartCore] replaces the default (method channel) implementation of
  ///   `firebase_core` with a small pure-Dart one. By default (null) that
  ///   happens only on Linux; pass true to do it on any platform (for example
  ///   in tests), false to never do it. Any other implementation is kept, also
  ///   with true: the core another adapter of this repository installed
  ///   first, with its apps, or one of the application's own.
  ///
  /// Throws a [StateError] once an instance has created its client: the
  /// configuration is read then.
  static void use({
    TokenProviderFactory? tokenProviderFor,
    AppCheckProviderFactory? appCheckProviderFor,
    DatabasePersistenceFactory? persistenceFor,
    bool? useDartCore,
  }) {
    if (DartFirebaseDatabase.anyStarted) {
      throw StateError(
        'FirebaseDatabaseDart.use must be called before the first use of '
        'FirebaseDatabase.',
      );
    }
    DartFirebaseDatabase.config = DartDatabaseConfig(
      tokenProviderFor: tokenProviderFor,
      appCheckProviderFor: appCheckProviderFor,
      persistenceFor: persistenceFor,
    );
    installCoreIfNeeded(force: useDartCore);
    if (!isRegistered) {
      final DartFirebaseDatabase platform = DartFirebaseDatabase();
      DatabasePlatform.instance = platform;
      _registered = platform;
    }
  }

  /// The `firebase_database_dart` client behind
  /// `FirebaseDatabase.instanceFor(app: app, databaseURL: databaseURL)`, for
  /// what the official API does not have: `onConnected`, `isConnected`,
  /// `serverTimeOffset`, `onChildEvents`, `close`, or `serverStatus` on the
  /// errors. Creates the client when the instance has none yet, which fixes
  /// its settings. Only for an app whose `FirebaseDatabase` this package
  /// implements. Throws a [StateError], and creates no client, when [app] was
  /// deleted and created again under the same name with other options while
  /// an instance of the earlier app is kept, for any database.
  static fs.FirebaseDatabase clientFor(
    FirebaseApp app, {
    String? databaseURL,
  }) => DartFirebaseDatabase.forApp(app, databaseURL).client;
}

/// Whether the program runs under `flutter test`, which sets `FLUTTER_TEST`.
bool _runningUnderFlutterTest() =>
    !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');
