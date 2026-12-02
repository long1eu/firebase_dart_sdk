// Keeps a secret of a command line tool in the secret store of the system.
//
// Needs a system with a secret store: the login keychain on macOS, the Secret
// Service (libsecret) on Linux or DPAPI on Windows.
//
//     dart run example/main.dart

import 'dart:io';

import 'package:secure_flow_store/secure_flow_store.dart';

Future<void> main() async {
  // A service of the program's own: the Keychain service, the libsecret
  // schema, the directory under %LOCALAPPDATA% on Windows.
  final SecretStore store = SecretStore.platform(service: 'com.example.tool');
  final SecretStoreProbe probe = await probeSecretStore(
    store,
    accountPrefix: 'com.example.tool/.probe',
  );
  switch (probe.availability) {
    case SecretStoreAvailability.available:
      break;
    case SecretStoreAvailability.deletesUnverified:
      // The store works, but a delete cannot be shown to have happened (on
      // Linux in a Flatpak or a snap, for example): the delete below throws.
      stderr.writeln('Deletes cannot be verified here: ${probe.error}');
    case SecretStoreAvailability.unavailable:
      // No store this run. It may still hold a secret from another run:
      // keep a new one in memory, and delete or replace nothing elsewhere.
      stderr.writeln('No secret store in this run: ${probe.error}');
      exit(1);
    case SecretStoreAvailability.locked:
    case SecretStoreAvailability.unreachable:
      // Not "no secret": the store may hold one that cannot be read now.
      stderr.writeln('The secret store cannot be read now: ${probe.error}');
      exit(1);
  }
  await store.write('refresh-token', 'a secret value');
  final String? back = await store.read('refresh-token');
  stdout.writeln(back == null ? 'Nothing stored.' : 'Stored and read back.');
  // A delete that throws may have left the secret in the store.
  await store.delete('refresh-token');
}
