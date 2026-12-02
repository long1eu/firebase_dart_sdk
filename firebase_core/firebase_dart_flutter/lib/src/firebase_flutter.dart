import 'dart:async';

import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
import 'package:cloud_firestore_dart_sqlite/cloud_firestore_dart_sqlite.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_app_identity/firebase_app_identity.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:firebase_auth_secure_storage_flutter/firebase_auth_secure_storage_flutter.dart';
import 'package:firebase_database_dart/firebase_database_dart.dart';
import 'package:firebase_database_dart_sqlite/firebase_database_dart_sqlite.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'flutter_platform_dependencies.dart';

/// A [FirebaseApp] set up for a Flutter app, with its Auth instance, and the Firestore and
/// Realtime Database instances made from it.
///
/// ```dart
/// Future<void> main() async {
///   final FirebaseFlutter firebase = await FirebaseFlutter.initialize(
///     const FirebaseOptions(apiKey: apiKey, appId: appId, projectId: projectId),
///   );
///   final FirebaseFirestore firestore = firebase.firestore();
///   runApp(MyApp(firestore: firestore, auth: firebase.auth));
/// }
/// ```
class FirebaseFlutter {
  FirebaseFlutter._(this.app, this.auth, this.dependencies, this.cacheDirectory);

  /// Sets up the app in one call:
  ///
  /// 1. fills [options] with the running app's package and signing SHA-1 (Android) or bundle ID
  ///    (iOS, macOS), for an API key limited to the app (`firebase_app_identity`);
  /// 2. creates the [FirebaseApp] named [name] (the default app by default) with [dependencies]
  ///    (a new [FlutterPlatformDependencies] when null);
  /// 3. creates its [FirebaseUserAuth], which keeps the session in the platform's secure store
  ///    (`SecureAuthStorage`) and restores it. When the store cannot be used in this run (no
  ///    Secret Service on Linux, a missing Keychain entitlement on macOS, no interactive logon on
  ///    Windows), the session is kept in memory only and the user signs in again at the next
  ///    start; it is never written to a plain file. [authEmulatorHost] (`host:port`) sends Auth
  ///    to the emulator;
  /// 4. finds the application support directory, where [firestore] and [database] keep their
  ///    SQLite caches (none on the web: memory caches there).
  ///
  /// When a desktop app is asked to quit, the instances made by [firestore] and [database] are
  /// terminated and closed, so their files are closed cleanly.
  static Future<FirebaseFlutter> initialize(
    FirebaseOptions options, {
    String name = defaultFirebaseAppName,
    String? authEmulatorHost,
    FlutterPlatformDependencies? dependencies,
  }) async {
    final FlutterPlatformDependencies deps =
        dependencies ?? FlutterPlatformDependencies();
    final FirebaseApp app = FirebaseApp.withOptions(
      await AppIdentity.apply(options),
      name: name,
      dependencies: deps,
    );
    final FirebaseUserAuth auth = await _createAuth(app, authEmulatorHost);
    final String? directory = kIsWeb
        ? null
        : (await getApplicationSupportDirectory()).path;
    final FirebaseFlutter firebase = FirebaseFlutter._(
      app,
      auth,
      deps,
      directory,
    );
    deps.onExit(firebase.close);
    return firebase;
  }

  /// Creates the Auth instance of [app] on the secure store, or in memory when the store is
  /// unavailable. `FirebaseUserAuth.forApp` makes it the token provider of [app].
  static Future<FirebaseUserAuth> _createAuth(
    FirebaseApp app,
    String? emulatorHost,
  ) async {
    try {
      return await FirebaseUserAuth.forApp(
        app,
        storage: SecureAuthStorage(),
        emulatorHost: emulatorHost,
      );
    } on SecureAuthStorageException catch (e) {
      if (!e.isUnavailable) {
        // A stored value that cannot be read now (for example a locked iOS device). forApp has
        // made a signed-out instance on the secure store the token provider; it is used as it is,
        // and `restore()` can be called on it later.
        debugPrint('firebase_dart_flutter: the stored session was not read: $e');
        return app.authProvider as FirebaseUserAuth;
      }
      debugPrint(
        'firebase_dart_flutter: the secure store is unavailable, the Auth session is kept in '
        'memory only: $e',
      );
    }
    // The instance forApp made on the secure store is replaced as the token provider; it holds
    // no session.
    final FirebaseUserAuth previous = app.authProvider as FirebaseUserAuth;
    final FirebaseUserAuth memory = await FirebaseUserAuth.forApp(
      app,
      storage: InMemoryAuthStorage(),
      emulatorHost: emulatorHost,
    );
    unawaited(previous.dispose());
    return memory;
  }

  /// The app.
  final FirebaseApp app;

  /// The Auth instance of [app], its token provider: Firestore and the Realtime Database send its
  /// user's token.
  final FirebaseUserAuth auth;

  /// The lifecycle and connectivity of the app.
  final FlutterPlatformDependencies dependencies;

  /// The application support directory, where the caches are kept; null on the web.
  final String? cacheDirectory;

  final Set<FirebaseFirestore> _firestores = <FirebaseFirestore>{};
  final Map<String, FirebaseDatabase> _databases = <String, FirebaseDatabase>{};

  /// The Firestore instance of [app] and [databaseId], with its cache in a SQLite file under
  /// [cacheDirectory] (in memory on the web, or with `MemoryCacheSettings` in [settings]).
  ///
  /// The first call for a [databaseId] creates the instance with [settings]; see
  /// `FirebaseFirestore.instanceFor`. While the app is paused (Android, iOS) its network is
  /// disabled, and enabled again on resume.
  FirebaseFirestore firestore({
    String databaseId = '(default)',
    Settings? settings,
  }) {
    final String? directory = cacheDirectory;
    final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
      app: app,
      databaseId: databaseId,
      settings: settings,
      openDatabase: directory == null
          ? null
          : sqliteOpener(directory: '$directory/firestore'),
    );
    if (_firestores.add(firestore)) {
      dependencies.onBackgroundChanged.skip(1).listen((bool background) {
        unawaited(
          background ? firestore.disableNetwork() : firestore.enableNetwork(),
        );
      });
    }
    return firestore;
  }

  /// The Realtime Database instance of [app] at [databaseUrl] (the app's `databaseURL`, then the
  /// project's default database, when null), with its cache in a SQLite file under
  /// [cacheDirectory] (in memory on the web).
  ///
  /// [emulatorHost] and [emulatorPort] connect to the Database emulator instead. The instance is
  /// made once per URL and emulator; later calls return it.
  FirebaseDatabase database({
    String? databaseUrl,
    String? emulatorHost,
    int? emulatorPort,
  }) {
    final String key = '$databaseUrl|$emulatorHost|$emulatorPort';
    return _databases[key] ??= () {
      final String? directory = cacheDirectory;
      final DatabasePersistence? persistence = directory == null
          ? null
          : sqlitePersistence('$directory/firebase_database');
      if (emulatorPort != null) {
        return FirebaseDatabase.emulator(
          app,
          host: emulatorHost ?? 'localhost',
          port: emulatorPort,
          databaseUrl: databaseUrl,
          persistence: persistence,
        );
      }
      return FirebaseDatabase(
        app,
        databaseUrl: databaseUrl,
        persistence: persistence,
      );
    }();
  }

  /// Terminates the Firestore instances and closes the databases made here, then disposes
  /// [auth]. Runs when a desktop app is asked to quit; call it yourself to shut down earlier.
  Future<void> close() async {
    for (final FirebaseFirestore firestore in _firestores) {
      await firestore.terminate();
    }
    for (final FirebaseDatabase database in _databases.values) {
      await database.close();
    }
    _firestores.clear();
    _databases.clear();
    await auth.dispose();
  }
}
