/// The secret store of the operating system, in pure Dart, for command line
/// tools, servers and desktop programs: generic passwords of the login
/// keychain on macOS (Security.framework), the Secret Service on Linux
/// (libsecret, loaded with `dlopen`) and files encrypted with DPAPI on
/// Windows, all through `dart:ffi`. No Flutter, no Firebase.
///
/// Branch on the probe, never on a missing secret alone: only after a probe
/// of this run said available is a missing secret "no secret".
///
/// ```dart
/// final SecretStore store = SecretStore.platform(service: 'com.example.tool');
/// final SecretStoreProbe probe = await probeSecretStore(
///   store,
///   accountPrefix: 'com.example.tool/.probe',
/// );
/// switch (probe.availability) {
///   case SecretStoreAvailability.available:
///   case SecretStoreAvailability.deletesUnverified: // deletes will fail
///     print(await store.read('token')); // null: there is no token
///   case SecretStoreAvailability.unavailable:
///     // No store this run: keep a new token in memory. The store may still
///     // hold one from another run; delete or replace nothing elsewhere.
///     break;
///   case SecretStoreAvailability.locked:
///   case SecretStoreAvailability.unreachable:
///     // The store may hold a token that cannot be read now: fail.
///     throw StateError('the secret store cannot be read: ${probe.error}');
/// }
/// ```
library;

export 'src/failure.dart'
    show
        SecretStoreCodes,
        SecretStoreFailure,
        classifySecretStoreFailure,
        isDpapiAccessDenied,
        secretStorePlatform;
export 'src/probe.dart'
    show
        SecretStoreAvailability,
        SecretStoreProbe,
        SecretStoreProbeException,
        probeSecretStore;
export 'src/secret_store.dart'
    show SecretStore, SecretStoreError, SecretStoreOutcome;
