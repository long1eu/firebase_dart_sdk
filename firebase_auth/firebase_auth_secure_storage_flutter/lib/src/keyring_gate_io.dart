import 'dart:io';
import 'dart:isolate';

import 'package:secure_flow_store/secure_flow_store.dart';

import 'keyring_gate.dart';

/// Whether the program runs under `flutter test`, which sets `FLUTTER_TEST`:
/// the gate must not touch the developer's keyring there.
///
/// The one way round the gate, so the one exception to "fail closed": any
/// process with `FLUTTER_TEST` in its environment, whatever its value, calls
/// the plugin without a gate. `flutter_tools` sets it only for
/// `flutter_tester` (the unit tests), not for a desktop app run by
/// `flutter test integration_test -d linux`, so real apps are gated; what is
/// left is an app started as a child of a `flutter test` process.
bool runningUnderFlutterTest() =>
    Platform.environment.containsKey('FLUTTER_TEST');

/// The keyring gate of Linux: [probeSecretStore] of `secure_flow_store` on the
/// default collection, in a helper isolate, where a prompt blocks nothing.
///
/// It stores the item `<accountPrefix>-<pid>-<random>` of the service
/// `firebase_auth_secure_storage` (never a session), reads it back and deletes
/// it, through the same libsecret entry and collection as the plugin's store:
/// a missing or locked collection opens the prompt the plugin would open.
/// Only the prefix string goes into the helper.
Future<KeyringGateResult> probeKeyring(String accountPrefix) =>
    Isolate.run(() => _probe(accountPrefix));

Future<KeyringGateResult> _probe(String accountPrefix) async {
  final SecretStoreProbe probe = await probeSecretStore(
    SecretStore.platform(),
    accountPrefix: accountPrefix,
  );
  return switch (probe.availability) {
    SecretStoreAvailability.available ||
    SecretStoreAvailability.deletesUnverified => KeyringGateResult.passed,
    SecretStoreAvailability.unavailable => KeyringGateResult.noSessionBus,
    SecretStoreAvailability.locked => KeyringGateResult.locked,
    SecretStoreAvailability.unreachable => KeyringGateResult.unreachable,
  };
}
