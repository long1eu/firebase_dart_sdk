/// Keeps the Firebase Auth session of `firebase_auth_providers_dart` in the
/// secure store of the system, for command line tools and servers, without
/// Flutter: the login keychain on macOS, the Secret Service (libsecret) on
/// Linux, files encrypted with DPAPI on Windows, all through `dart:ffi`.
///
/// `SecureAuthStorage` is an `AuthStorage`: pass it to `FirebaseUserAuth`
/// (`storage:`, or `setStorage`).
///
/// ```dart
/// final SecureAuthStorage storage = SecureAuthStorage(namespace: 'com.example.tool');
/// if (!await storage.isAvailable()) {
///   // No secure store in this run. Do not keep the session in a file
///   // instead: a session, or a sign-out not done yet, may be in the store.
///   throw StateError('no secure store in this run');
/// }
/// final FirebaseUserAuth auth = FirebaseUserAuth(apiKey: apiKey, storage: storage);
/// await auth.restore();
/// ```
///
/// A sign-out that throws has not removed the session from the store: the
/// user is not signed out at the next start.
library;

// The store lives in secure_flow_store since 0.1.2 (the same types as before).
export 'package:secure_flow_store/secure_flow_store.dart'
    show SecretStore, SecretStoreError;

export 'src/exceptions.dart'
    show
        MigrationStep,
        SecureAuthStorageException,
        SecureAuthStorageMigrationException,
        SecureAuthStorageMigrationIssue;
export 'src/secure_auth_storage.dart'
    show MigrationIssueHandler, SecureAuthStorage;
