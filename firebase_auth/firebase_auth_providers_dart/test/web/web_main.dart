// Compiled (not run) by web_compile_test.dart: the main library must not need dart:io.

import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';

void main() {
  final FirebaseAuth auth = FirebaseAuth(apiKey: 'key');
  // ignore: avoid_print
  print(<Object?>[
    auth.uid,
    FirebaseAuth.emulatorHostFromEnvironment,
    OAuthTokenProvider.datastoreScopes,
    InMemoryAuthStorage(),
    const FirebaseAuthException(code: 'code', message: 'message'),
    OAuthTokenProvider.serviceAccount,
    ServiceAccountKey.fromJson,
    FirebaseAuth.emulatorOrigin,
    WebAuthStorage.session,
    WebAuthStorage.local,
    IndexedDbAuthStorage.new,
    IndexedDbAuthStorage.isAvailable,
    BestWebAuthStorage.new,
    WebAuthStorageKind.indexedDb,
    IndexedDbOperation.migrate,
    IndexedDbTimeoutException.new,
    FileAuthStorage.new,
    GoogleAuthProvider.credential,
    ActionCodeURL.parseLink,
    auth.useDeviceLanguage,
    auth.validatePassword,
  ]);
}
