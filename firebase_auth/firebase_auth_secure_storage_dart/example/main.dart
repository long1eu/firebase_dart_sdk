// Keeps the Firebase Auth session of a command line tool in the secure store
// of the system, and stops when there is none in this run.
//
// Needs a system with a secret store: the login keychain on macOS, the Secret
// Service (libsecret) on Linux or DPAPI on Windows.
//
//     dart run example/main.dart <apiKey> [logout]

import 'dart:io';

import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:firebase_auth_secure_storage_dart/firebase_auth_secure_storage_dart.dart';

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln('Usage: dart run example/main.dart <apiKey> [logout]');
    exit(64);
  }
  final SecureAuthStorage storage = SecureAuthStorage(
    // A fixed namespace: a program run with `dart run` would otherwise share
    // the default one with every other such program of the user.
    namespace: 'com.example.my_tool',
  );
  if (!await storage.isAvailable()) {
    // Do not use a file for this run instead: the store may hold a session
    // of another run, which a sign-out here would not reach.
    stderr.writeln(
      'No secure store in this run (no Secret Service on Linux, no '
      'interactive logon on Windows, no login keychain on macOS). Run the '
      'tool in your desktop session.',
    );
    exit(1);
  }
  final FirebaseUserAuth auth = FirebaseUserAuth(
    apiKey: args.first,
    storage: storage,
  );
  try {
    await auth.restore();
    if (args.length > 1 && args[1] == 'logout') {
      try {
        await auth.signOut();
        stdout.writeln('Signed out.');
      } on SecureAuthStorageException catch (e) {
        // Not signed out: the session is still in the store.
        stderr.writeln('Not signed out. ${e.remedy}');
        exitCode = 1;
      }
      return;
    }
    final user = auth.currentUser;
    stdout.writeln(user == null ? 'Signed out.' : 'Signed in as ${user.uid}.');
  } finally {
    await auth.dispose();
  }
}
