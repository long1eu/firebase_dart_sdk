import 'dart:io';

import 'package:secure_flow_store/secure_flow_store.dart';

/// Run by linux_locked_delete_test.dart inside a session bus and a keyring of
/// its own: each argument is one step, in order, and prints what it saw.
/// `write` stores the item, `read` reads it, `delete` deletes it, `absent`
/// deletes an item that was never stored, `lock` locks the login collection
/// over D-Bus and `prompts` counts the lines of the file `$PROMPTS`.
Future<void> main(List<String> steps) async {
  final SecretStore store = SecretStore.platform(
    service: 'secure_flow_store_locked_delete',
  );
  const String account = 'locked/account';
  for (final String step in steps) {
    try {
      switch (step) {
        case 'write':
          await store.write(account, 'value');
          print('write=ok');
        case 'read':
          print('read=${await store.read(account)}');
        case 'delete':
          await store.delete(account);
          print('delete=ok');
        case 'absent':
          await store.delete('locked/absent');
          print('absent=ok');
        case 'prompts':
          final File prompts = File(Platform.environment['PROMPTS']!);
          final int count = prompts.existsSync()
              ? prompts.readAsLinesSync().length
              : 0;
          print('prompts=$count');
        case 'lock':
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
        default:
          throw ArgumentError.value(step, 'step');
      }
    } on SecretStoreError catch (e) {
      print('$step=${classifySecretStoreFailure(e).name} ($e)');
    }
  }
}
