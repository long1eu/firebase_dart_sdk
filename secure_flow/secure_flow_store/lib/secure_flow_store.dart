/// The secret store of the operating system, in pure Dart, for command line
/// tools, servers and desktop programs: generic passwords of the login
/// keychain on macOS (Security.framework), the Secret Service on Linux
/// (libsecret, loaded with `dlopen`) and files encrypted with DPAPI on
/// Windows, all through `dart:ffi`. No Flutter, no Firebase.
///
/// ```dart
/// final SecretStore store = SecretStore.platform(service: 'com.example.tool');
/// final SecretStoreProbe probe = await probeSecretStore(
///   store,
///   accountPrefix: 'com.example.tool/.probe',
/// );
/// if (probe.isAvailable) {
///   await store.write('token', 'secret value');
///   print(await store.read('token'));
/// }
/// ```
library;

export 'src/failure.dart'
    show SecretStoreFailure, classifySecretStoreFailure, secretStorePlatform;
export 'src/probe.dart'
    show
        SecretStoreAvailability,
        SecretStoreProbe,
        SecretStoreProbeException,
        probeSecretStore;
export 'src/secret_store.dart' show SecretStore, SecretStoreError;
