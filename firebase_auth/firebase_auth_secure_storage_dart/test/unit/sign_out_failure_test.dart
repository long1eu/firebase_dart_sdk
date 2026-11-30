import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:firebase_auth_secure_storage_dart/firebase_auth_secure_storage_dart.dart';
import 'package:test/test.dart';

import '../fakes.dart';

const String _ns = 'test-ns';
const String _account = '$_ns/firebase_auth_providers_dart:api-key';
const String _session = '{"uid":"u1","refreshToken":"secret-refresh-token"}';

/// What an app sees of a delete that a locked keyring refuses, through
/// `FirebaseUserAuth` and `SecureAuthStorage`. The store's failure is the
/// one of a locked Linux item (`secret-error` 2) or of a delete that could
/// not be verified (`g-io-error-quark` 15).
void main() {
  for (final (String domain, int status) in <(String, int)>[
    ('secret-error', 2),
    ('g-io-error-quark', 15),
  ]) {
    group('the delete fails with $domain $status:', () {
      late FakeSecretStore store;
      late FirebaseUserAuth auth;

      FirebaseUserAuth open() {
        final FirebaseUserAuth auth = FirebaseUserAuth(
          apiKey: 'api-key',
          storage: SecureAuthStorage(namespace: _ns, store: store),
        );
        addTearDown(auth.dispose);
        return auth;
      }

      setUp(() async {
        store = FakeSecretStore();
        store.secrets[_account] = _session;
        auth = open();
        await auth.restore();
        expect(auth.uid, 'u1');
        store.failures['delete'] = SecretStoreError(
          function: 'secret_password_clear_sync',
          domain: domain,
          status: status,
          message: 'm',
        );
      });

      Future<void> signOutFails() => expectLater(
        auth.signOut(),
        throwsA(
          isA<SecureAuthStorageException>()
              .having((e) => e.operation, 'operation', 'delete')
              .having((e) => e.status, 'status', status),
        ),
      );

      test('signOut throws, and the user is signed out in memory', () async {
        final Future<AuthUser?> event = auth.userChanges().first;
        await signOutFails();
        expect(auth.currentUser, isNull);
        expect(await event, isNull);
        expect(store.secrets, <String, String>{_account: _session});
      });

      test('the next start restores the session', () async {
        await signOutFails();
        final FirebaseUserAuth next = open();
        await next.restore();
        expect(next.uid, 'u1');
      });

      test('restore on the same instance deletes it once it can', () async {
        await signOutFails();
        await expectLater(
          auth.restore(),
          throwsA(isA<SecureAuthStorageException>()),
        );
        store.failures.clear();
        await auth.restore();
        expect(auth.currentUser, isNull);
        expect(store.secrets, isEmpty);
      });

      // Known gap in firebase_auth_providers_dart: a retry must use restore.
      test('a second signOut completes without deleting anything', () async {
        await signOutFails();
        store.failures.clear();
        await auth.signOut();
        expect(store.secrets, <String, String>{_account: _session});
      });
    });
  }
}
