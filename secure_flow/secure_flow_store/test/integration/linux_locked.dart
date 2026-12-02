import 'dart:io';

import 'package:secure_flow_store/secure_flow_store.dart';

/// Run by linux_locked_test.dart inside a session bus of its own with an
/// unlocked login keyring: `lock` stores an item, locks the login collection
/// over D-Bus and prints what a read, the probe, a write and a delete then
/// see;
/// `check` prints what a read sees (after the keyring was unlocked again).
Future<void> main(List<String> args) async {
  final SecretStore store = SecretStore.platform(
    service: 'secure_flow_store_locked',
  );
  const String account = 'locked/account';
  if (args.single == 'check') {
    print('after=${await _read(store, account)}');
    return;
  }
  await store.write(account, 'value');
  print('before=${await _read(store, account)}');
  final ProcessResult lock = await Process.run('gdbus', <String>[
    'call',
    '--session',
    '--dest',
    'org.freedesktop.secrets',
    '--object-path',
    '/org/freedesktop/secrets',
    '--method',
    'org.freedesktop.Secret.Service.Lock',
    "['/org/freedesktop/secrets/collection/login']",
  ]);
  print('lock=${lock.exitCode} ${lock.stdout}${lock.stderr}'.trim());
  print('read=${await _read(store, account)}');
  final SecretStoreProbe probe = await probeSecretStore(
    store,
    accountPrefix: 'locked/.probe',
  );
  print('probe=${probe.availability.name}');
  try {
    await store.write(account, 'other');
    print('write=ok');
  } on SecretStoreError catch (e) {
    print('write=${classifySecretStoreFailure(e).name} $e');
  }
  // libsecret skips the locked item and reports no error: the delete must
  // not complete (the published bug of 0.1.1).
  try {
    await store.delete(account);
    print('delete=ok');
  } on SecretStoreError catch (e) {
    print('delete=${classifySecretStoreFailure(e).name} $e');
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
