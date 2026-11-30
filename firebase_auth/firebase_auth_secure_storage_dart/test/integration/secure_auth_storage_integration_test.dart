@TestOn('mac-os || linux || windows')
library;

import 'dart:io';
import 'dart:math';

import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:firebase_auth_secure_storage_dart/firebase_auth_secure_storage_dart.dart';
import 'package:test/test.dart';

/// The variable that turns on this test, which uses the real secret store of
/// the system. The tests of the store itself are in secure_flow_store.
const String integrationVariable = 'FIREBASE_AUTH_SECURE_STORAGE_INTEGRATION';

/// `SecureAuthStorage` on the real store of the system (Keychain, Secret
/// Service, DPAPI), under a service of its own for the run. Needs what the
/// store needs: see "Integration tests" in the README.
void main() {
  final String? skip = Platform.environment[integrationVariable] == '1'
      ? null
      : 'uses the real secret store; set $integrationVariable=1 to run';

  test(
    'SecureAuthStorage on the store: available, and moves a file session',
    skip: skip,
    () async {
      final String service = _randomService();
      final SecretStore store = SecretStore.platform(service: service);
      final Set<String> written = <String>{};
      addTearDown(() async {
        for (final String account in written) {
          try {
            await store.delete(account);
          } on Exception catch (e) {
            printOnFailure('could not delete $account of $service: $e');
          }
        }
        if (Platform.isWindows) {
          final Directory dir = Directory(
            '${Platform.environment['LOCALAPPDATA']}\\$service',
          );
          if (dir.existsSync()) {
            await dir.delete(recursive: true);
          }
        }
      });
      final Directory dir = await Directory.systemTemp.createTemp(
        'ssd_integration',
      );
      addTearDown(() => dir.delete(recursive: true));
      final FileAuthStorage file = FileAuthStorage('${dir.path}/session.json');
      const String key = 'firebase_auth_providers_dart:api-key';
      await file.write(key, '{"version":2}');

      final SecureAuthStorage storage = SecureAuthStorage(
        namespace: 'integration',
        store: _RecordingStore(store, written),
        migrateFrom: file,
      );
      expect(await storage.isAvailable(), isTrue);
      final List<String> probes = written
          .where((String a) => a.startsWith('integration/.probe-'))
          .toList();
      expect(probes, hasLength(1));
      expect(await store.read(probes.single), isNull);
      expect(await storage.read(key), '{"version":2}');
      expect(await file.read(key), isNull);
      await storage.write(key, null);
      expect(await storage.read(key), isNull);
    },
  );
}

/// A service name of its own for one run, so that nothing of the user's is
/// touched: `firebase_auth_secure_storage_test_<16 random hex digits>`.
String _randomService() {
  final Random random = Random.secure();
  final String hex = List<String>.generate(
    8,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
  return 'firebase_auth_secure_storage_test_$hex';
}

/// A [SecretStore] that adds every account written to [written] (so the
/// teardown deletes it) and passes the calls on to [inner].
class _RecordingStore implements SecretStore {
  _RecordingStore(this.inner, this.written);

  final SecretStore inner;
  final Set<String> written;

  @override
  Future<String?> read(String account) => inner.read(account);

  @override
  Future<void> write(String account, String secret) {
    written.add(account);
    return inner.write(account, secret);
  }

  @override
  Future<void> delete(String account) => inner.delete(account);
}
