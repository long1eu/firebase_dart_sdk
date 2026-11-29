import 'package:secure_flow_store/secure_flow_store.dart';

/// Run by linux_libsecret_test.dart with a session bus that does not exist:
/// prints what the failure says about the store, and what the probe finds.
Future<void> main() async {
  final SecretStore store = SecretStore.platform(service: 'no-bus');
  try {
    await store.read('key');
    print('failure=none (the read succeeded)');
  } on SecretStoreError catch (e) {
    print('failure=${classifySecretStoreFailure(e).name} $e');
  }
  final SecretStoreProbe probe = await probeSecretStore(
    store,
    accountPrefix: 'no-bus/.probe',
  );
  print('probe=${probe.availability.name}');
}
