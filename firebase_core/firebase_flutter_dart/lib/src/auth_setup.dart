import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:firebase_auth_secure_storage_flutter/firebase_auth_secure_storage_flutter.dart';
import 'package:flutter/foundation.dart';

/// Creates the Auth instance of [app] (its token provider) on [storage], by default
/// [authStorage].
///
/// When the stored session cannot be read now (a locked iOS device, on the web an IndexedDB that
/// another tab holds), `forApp` has made a signed-out instance on that storage the token provider;
/// it is returned as it is, and `restore()` can be called on it later. A failure before that instance
/// exists throws, also when [app] already had an Auth instance.
///
/// [web] and [storage] are for tests.
Future<FirebaseAuth> createAuth(
  FirebaseApp app,
  String? emulatorHost, {
  bool web = kIsWeb,
  AuthStorage? storage,
}) async {
  final Object before = app.authProvider;
  try {
    return await FirebaseAuth.forApp(
      app,
      storage: storage ?? await authStorage(web: web),
      emulatorHost: emulatorHost,
    );
  } on Object catch (e) {
    // The storages of the browser throw errors of their own; the instance is there only when
    // forApp got as far as the read.
    final Object installed = app.authProvider;
    if ((web || e is SecureAuthStorageException) &&
        installed is FirebaseAuth &&
        !identical(installed, before)) {
      // The errors of the browser's storages name the key, which has the API key and the app name.
      debugPrint(
        'firebase_flutter_dart: the stored session was not read: '
        '${e is SecureAuthStorageException ? e : e.runtimeType}',
      );
      return installed;
    }
    rethrow;
  }
}

/// Where the session is kept: on the web in the best storage of the browser
/// ([BestWebAuthStorage], as `firebase_auth_dart_platform` does), since a browser has no secure
/// store; elsewhere in the secure store of the platform, or in memory when that is unavailable.
Future<AuthStorage> authStorage({bool web = kIsWeb}) async =>
    web ? BestWebAuthStorage() : await _secureOrMemoryStorage();

/// The secure store when a write, read and delete of a test entry there work; memory when a
/// step fails because the store is unavailable. Any other failure (for example a locked iOS
/// device) keeps the secure store: when the restore then fails, the app starts signed out.
Future<AuthStorage> _secureOrMemoryStorage() async {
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
