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
  /// 3. creates its [FirebaseAuth] and restores the session. A probe first writes, reads back
  ///    and deletes a test entry in the platform's secure store (`SecureAuthStorage`). When it
  ///    passes, the session is kept there. When a step fails because the store cannot be used in
  ///    this run (no Secret Service on Linux, a Linux keyring prompt not answered within 60 s or
  ///    dismissed, no Keychain entitlement on macOS, no interactive logon on Windows), the session
  ///    is kept in memory only and the user signs in again at the next start; it is never written
  ///    to a plain file. On Linux the probe waits for the keyring gate of
  ///    `firebase_auth_secure_storage_flutter`, so an open keyring prompt does not freeze the app. [authEmulatorHost] (`host:port`) sends
  ///    Auth to the emulator;
  /// 4. finds the application support directory, where [firestore] and [database] keep their
  ///    SQLite caches (none on the web: memory caches there).
  ///
  /// If a step after 2 throws, the app is deleted (and the [FlutterPlatformDependencies] made
  /// here disposed) before the error is rethrown, so `initialize` can be called again.
  ///
  /// When a desktop app is asked to quit, [close] runs.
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
    try {
      final FirebaseAuth auth = await _createAuth(app, authEmulatorHost);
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
    } on Object {
      await app.delete();
      if (dependencies == null) {
        await deps.dispose();
      }
      rethrow;
    }
  }

  /// Creates the Auth instance of [app] (its token provider) on [_secureOrMemoryStorage].
  static Future<FirebaseAuth> _createAuth(
    FirebaseApp app,
    String? emulatorHost,
  ) async {
    try {
      return await FirebaseAuth.forApp(
        app,
        storage: await _secureOrMemoryStorage(),
        emulatorHost: emulatorHost,
      );
    } on SecureAuthStorageException catch (e) {
      // A stored session that cannot be read now (for example a locked iOS device). forApp has
      // made a signed-out instance on the secure store the token provider; it is used as it is,
      // and `restore()` can be called on it later.
      debugPrint('firebase_flutter_dart: the stored session was not read: $e');
      return app.authProvider as FirebaseAuth;
    }
  }

  /// The secure store when a write, read and delete of a test entry there work; memory when a
  /// step fails because the store is unavailable. Any other failure (for example a locked iOS
  /// device) keeps the secure store: when the restore then fails, the app starts signed out.
  static Future<AuthStorage> _secureOrMemoryStorage() async {
    const String probeKey = '.probe';
    const String probeValue = 'probe';
    final SecureAuthStorage secure = SecureAuthStorage();
    try {
      await secure.write(probeKey, probeValue);
      final String? back = await secure.read(probeKey);
      await secure.write(probeKey, null);
      if (back == probeValue) {
        return secure;
      }
      debugPrint(
        'firebase_flutter_dart: the secure store did not read back its test entry; the Auth '
        'session is kept in memory only',
      );
    } on SecureAuthStorageException catch (e) {
      if (!e.isUnavailable) {
        debugPrint('firebase_flutter_dart: the secure store probe failed: $e');
        return secure;
      }
      debugPrint(
        'firebase_flutter_dart: the secure store is unavailable, the Auth session is kept in '
        'memory only: $e',
      );
    }
    return InMemoryAuthStorage();
  }

  /// The app.
  final FirebaseApp app;

  /// The Auth instance of [app], its token provider: Firestore and the Realtime Database send its
  /// user's token.
  final FirebaseAuth auth;

  /// The lifecycle and connectivity of the app.
  final FlutterPlatformDependencies dependencies;

  /// The application support directory, where the caches are kept; null on the web.
  final String? cacheDirectory;

  final Set<FirebaseFirestore> _firestores = <FirebaseFirestore>{};
  final List<FirebaseDatabase> _databases = <FirebaseDatabase>[];

  /// The Firestore instance of [app] and [databaseId], with its cache in a SQLite file under
  /// [cacheDirectory] (in memory on the web, or with `MemoryCacheSettings` in [settings]).
  ///
  /// The first call for a [databaseId] creates the instance with [settings]; see
  /// `FirebaseFirestore.instanceFor`.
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
    _firestores.add(firestore);
    return firestore;
  }

  /// A new Realtime Database client of [app] at [databaseUrl] (the app's `databaseURL`, then the
  /// project's default database, when null), with its cache in a SQLite file under
  /// [cacheDirectory] (in memory on the web).
  ///
  /// Each call makes a new client: call it once per database and keep the instance. A second
  /// client of the same database waits for the first one's cache file and then runs memory only.
  ///
  /// [emulatorHost] or [emulatorPort] connects to the Database emulator instead (`localhost` and
  /// 9000 for the one not given).
  FirebaseDatabase database({
    String? databaseUrl,
    String? emulatorHost,
    int? emulatorPort,
  }) {
    final String? directory = cacheDirectory;
    final DatabasePersistence? persistence = directory == null
        ? null
        : sqlitePersistence('$directory/firebase_database');
    final FirebaseDatabase database =
        emulatorHost == null && emulatorPort == null
        ? FirebaseDatabase(
            app,
            databaseUrl: databaseUrl,
            persistence: persistence,
          )
        : FirebaseDatabase.emulator(
            app,
            host: emulatorHost ?? 'localhost',
            port: emulatorPort ?? 9000,
            databaseUrl: databaseUrl,
            persistence: persistence,
          );
    _databases.add(database);
    return database;
  }

  /// Terminates the Firestore instances and closes the databases made here, then disposes
  /// [auth]. Runs when a desktop app is asked to quit; call it yourself to shut down earlier.
  Future<void> close() async {
    final List<FirebaseFirestore> firestores = _firestores.toList();
    final List<FirebaseDatabase> databases = _databases.toList();
    _firestores.clear();
    _databases.clear();
    for (final FirebaseFirestore firestore in firestores) {
      await firestore.terminate();
    }
    for (final FirebaseDatabase database in databases) {
      await database.close();
    }
    await auth.dispose();
  }
}
