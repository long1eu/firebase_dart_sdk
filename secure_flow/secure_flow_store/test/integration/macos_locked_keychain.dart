import 'dart:ffi';

import 'package:secure_flow_store/secure_flow_store.dart';

/// Run by macos_locked_keychain_test.dart with a throwaway keychain as the
/// default and only keychain of the user: `write` stores an item while it is
/// unlocked; `locked` turns off user interaction for this process (as in an
/// SSH session or a daemon) and prints what a read, the probe and a write of
/// the locked keychain see; `check` prints what a read sees.
Future<void> main(List<String> args) async {
  final SecretStore store = SecretStore.platform(
    service: 'secure_flow_store_locked',
  );
  const String account = 'locked/account';
  switch (args.single) {
    case 'write':
      await store.write(account, 'value');
      print('before=${await _read(store, account)}');
    case 'check':
      print('after=${await _read(store, account)}');
    case 'locked':
      final int Function(int) setInteractionAllowed =
          DynamicLibrary.open(
            '/System/Library/Frameworks/Security.framework/Security',
          ).lookupFunction<Int32 Function(Uint8), int Function(int)>(
            'SecKeychainSetUserInteractionAllowed',
          );
      print('interaction-off=${setInteractionAllowed(0)}');
      print('read=${await _read(store, account)}');
      try {
        final SecretStoreProbe probe = await probeSecretStore(
          store,
          accountPrefix: 'locked/.probe',
        );
        print('probe=${probe.availability.name} ${probe.error}');
      } on SecretStoreProbeException catch (e) {
        print('probe=threw $e');
      }
      try {
        await store.write(account, 'other');
        print('write=ok');
      } on SecretStoreError catch (e) {
        print('write=${classifySecretStoreFailure(e).name} $e');
      }
  }
}

/// The value, `null`, or the class of the failure.
Future<String> _read(SecretStore store, String account) async {
  try {
    return '${await store.read(account)}';
  } on SecretStoreError catch (e) {
    return '${classifySecretStoreFailure(e).name} ($e)';
  }
}
