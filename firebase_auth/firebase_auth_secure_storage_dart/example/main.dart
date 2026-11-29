// Keeps the Firebase Auth session of a command line tool in the secure store of
// the system, with an owner-only file as the fallback.
//
// Needs a system with a secret store: the login keychain on macOS, the Secret
// Service (libsecret) on Linux or DPAPI on Windows. Without one,
// isAvailable() returns false and the file is used.
//
//     dart run example/main.dart <apiKey>

import 'dart:io';

import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:firebase_auth_secure_storage_dart/firebase_auth_secure_storage_dart.dart';

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln('Usage: dart run example/main.dart <apiKey>');
    exit(64);
  }
  final FirebaseUserAuth auth = await openAuth(args.first);
  final user = auth.currentUser;
  stdout.writeln(user == null ? 'Signed out.' : 'Signed in as ${user.uid}.');
  await auth.dispose();
}

Future<FirebaseUserAuth> openAuth(String apiKey) async {
  final String home =
      Platform.environment['HOME'] ?? Platform.environment['USERPROFILE']!;
  final FileAuthStorage file = FileAuthStorage(
    '$home/.config/my_tool/session.json',
  );
  final SecureAuthStorage secure = SecureAuthStorage(
    // A fixed namespace: a program run with `dart run` would otherwise share
    // the default one with every other such program of the user.
    namespace: 'com.example.my_tool',
    // Moves a session that an earlier version kept in the file.
    migrateFrom: file,
  );
  final AuthStorage storage = await secure.isAvailable() ? secure : file;
  final FirebaseUserAuth auth = FirebaseUserAuth(
    apiKey: apiKey,
    storage: storage,
  );
  await auth.restore();
  return auth;
}
