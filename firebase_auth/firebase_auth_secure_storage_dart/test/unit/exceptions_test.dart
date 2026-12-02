import 'package:firebase_auth_secure_storage_dart/firebase_auth_secure_storage_dart.dart';
import 'package:secure_flow_store/secure_flow_store.dart'
    show SecretStoreOutcome;
import 'package:test/test.dart';

SecureAuthStorageException _on(
  String platform,
  String function, {
  int? status,
  String? domain,
}) => SecureAuthStorageException(
  platform: platform,
  operation: 'read',
  cause: SecretStoreError(
    function: function,
    status: status,
    domain: domain,
    message: 'system message',
  ),
);

void main() {
  group('isUnavailable', () {
    test('the library cannot be loaded, on every platform', () {
      for (final String platform in <String>['macOS', 'linux', 'windows']) {
        expect(_on(platform, 'dlopen').isUnavailable, isTrue, reason: platform);
      }
    });

    test('a system without a supported store', () {
      expect(_on('fuchsia', 'SecretStore.platform').isUnavailable, isTrue);
    });

    test('macOS: no keychain, no default keychain', () {
      expect(_on('macOS', 'SecItemAdd', status: -25291).isUnavailable, isTrue);
      expect(_on('macOS', 'SecItemAdd', status: -25307).isUnavailable, isTrue);
    });

    test('macOS: a locked keychain, a denied or cancelled prompt are not', () {
      for (final int status in <int>[-25308, -25293, -128, -25300, -34018]) {
        expect(
          _on('macOS', 'SecItemCopyMatching', status: status).isUnavailable,
          isFalse,
          reason: '$status',
        );
      }
    });

    test('Linux: no D-Bus session bus or no Secret Service', () {
      expect(
        _on(
          'linux',
          'secret_password_lookup_sync',
          status: 2,
          domain: 'g-dbus-error-quark',
        ).isUnavailable,
        isTrue,
      );
      expect(
        _on(
          'linux',
          'secret_password_store_sync',
          status: 0,
          domain: 'g-io-error-quark',
        ).isUnavailable,
        isTrue,
      );
    });

    test('Linux: a locked collection', () {
      expect(
        _on(
          'linux',
          'secret_password_store_sync',
          status: 2,
          domain: 'secret-error',
        ).isUnavailable,
        isTrue,
      );
    });

    test('Linux: other libsecret errors and bad text are not', () {
      expect(
        _on(
          'linux',
          'secret_password_lookup_sync',
          status: 1,
          domain: 'secret-error',
        ).isUnavailable,
        isFalse,
      );
      expect(
        _on('linux', 'secret_password_lookup_sync').isUnavailable,
        isFalse,
      );
    });

    test('Windows: DPAPI refuses access without an interactive logon', () {
      expect(
        _on('windows', 'CryptProtectData', status: 5).isUnavailable,
        isTrue,
      );
      expect(
        _on('windows', 'CryptUnprotectData', status: 5).isUnavailable,
        isTrue,
      );
      expect(_on('windows', 'LOCALAPPDATA').isUnavailable, isTrue);
    });

    test('Windows: a value that does not decrypt, a file error are not', () {
      expect(
        _on('windows', 'CryptUnprotectData', status: 13).isUnavailable,
        isFalse,
      );
      expect(_on('windows', 'File.read', status: 5).isUnavailable, isFalse);
      expect(_on('windows', 'File.write', status: 32).isUnavailable, isFalse);
    });

    test('a status of one platform means nothing on another', () {
      expect(_on('linux', 'SecItemAdd', status: -25291).isUnavailable, isFalse);
      expect(
        _on('macOS', 'CryptProtectData', status: 5).isUnavailable,
        isFalse,
      );
    });

    test('an exception that is not a SecretStoreError is not', () {
      final SecureAuthStorageException e = SecureAuthStorageException(
        platform: 'linux',
        operation: 'write',
        cause: Exception('custom store'),
      );
      expect(e.isUnavailable, isFalse);
      expect(e.function, isNull);
      expect(e.status, isNull);
    });

    test('the same answer as 0.1.1 for every code', () {
      final List<String> functions = <String>[
        'dlopen',
        'SecretStore.platform',
        'SecItemAdd',
        'secret_password_lookup_sync',
        'CryptProtectData',
        'CryptUnprotectData',
        'LOCALAPPDATA',
        'File.read',
      ];
      final List<String?> domains = <String?>[
        null,
        'g-dbus-error-quark',
        'g-io-error-quark',
        'secret-error',
      ];
      final List<int?> statuses = <int?>[
        null, 0, 1, 2, 4, 5, 9, 12, 13, 18, 19, 24, 36, 39, //
        -128, -25291, -25293, -25300, -25307, -25308, -34018,
      ];
      final List<String> messages = <String>[
        'system message',
        r'Cannot autolaunch D-Bus without X11 $DISPLAY',
      ];
      for (final String platform in <String>[
        'macOS',
        'linux',
        'windows',
        'fuchsia',
      ]) {
        for (final String function in functions) {
          for (final String? domain in domains) {
            for (final int? status in statuses) {
              for (final String message in messages) {
                final SecretStoreError cause = SecretStoreError(
                  function: function,
                  status: status,
                  domain: domain,
                  message: message,
                );
                expect(
                  SecureAuthStorageException(
                    platform: platform,
                    operation: 'read',
                    cause: cause,
                  ).isUnavailable,
                  _isUnavailable011(platform, cause),
                  reason: '$platform $cause',
                );
              }
            }
          }
        }
      }
    });
  });

  group('remedy and message', () {
    test('names platform, operation, function, status and remedy', () {
      final String text =
          '${_on('macOS', 'SecItemCopyMatching', status: -25308)}';
      expect(text, contains('macOS'));
      expect(text, contains('could not read'));
      expect(text, contains('SecItemCopyMatching failed status -25308'));
      expect(text, contains('security unlock-keychain'));
    });

    test('macOS: a denied prompt explains the access list', () {
      expect(
        _on('macOS', 'SecItemCopyMatching', status: -25293).remedy,
        contains('Always Allow'),
      );
    });

    test('Linux: a locked keyring, or no Secret Service', () {
      expect(
        _on('linux', 'x', status: 2, domain: 'secret-error').remedy,
        contains('unlock the login keyring'),
      );
      expect(
        _on('linux', 'x', status: 2, domain: 'g-dbus-error-quark').remedy,
        contains('dbus-run-session'),
      );
      expect(
        '${_on('linux', 'x', status: 2, domain: 'g-dbus-error-quark')}',
        contains('g-dbus-error-quark status 2'),
      );
    });

    test('Windows: no interactive logon, not a directory permission', () {
      final String remedy = _on(
        'windows',
        'CryptProtectData',
        status: 5,
      ).remedy;
      expect(remedy, contains('interactive logon'));
      expect(remedy, contains('FileAuthStorage'));
      expect(_on('windows', 'File.write').remedy, contains('%LOCALAPPDATA%'));
    });

    test('an unsupported system points at FileAuthStorage', () {
      expect(
        _on('fuchsia', 'SecretStore.platform').remedy,
        contains('FileAuthStorage'),
      );
    });
  });

  group('a failed delete (a sign-out)', () {
    /// Every cause of the grid of 0.1.1, and every outcome of the Linux
    /// checks.
    Iterable<SecretStoreError> causes() sync* {
      for (final String function in <String>[
        'dlopen',
        'SecretStore.platform',
        'SecItemDelete',
        'secret_password_clear_sync',
        'CryptProtectData',
        'LOCALAPPDATA',
        'File.delete',
      ]) {
        for (final String? domain in <String?>[
          null,
          'g-dbus-error-quark',
          'g-io-error-quark',
          'secret-error',
        ]) {
          for (final int? status in <int?>[null, 1, 2, 5, 15, 39, -25291]) {
            yield SecretStoreError(
              function: function,
              status: status,
              domain: domain,
              message: 'system message',
            );
          }
        }
      }
      for (final SecretStoreOutcome outcome in SecretStoreOutcome.values) {
        yield SecretStoreError(
          function: 'secret_password_clear_sync',
          status: 15,
          domain: 'g-io-error-quark',
          message: 'check',
          outcome: outcome,
        );
      }
    }

    test('is never unavailable, and never points at another storage', () {
      for (final String platform in <String>[
        'macOS',
        'linux',
        'windows',
        'fuchsia',
      ]) {
        for (final SecretStoreError cause in causes()) {
          final SecureAuthStorageException e = SecureAuthStorageException(
            platform: platform,
            operation: 'delete',
            cause: cause,
          );
          expect(e.isUnavailable, isFalse, reason: '$platform $cause');
          expect(
            e.remedy,
            allOf(
              isNot(contains('FileAuthStorage')),
              contains('may still be in the secure store'),
              contains('revoke'),
            ),
            reason: '$platform $cause',
          );
        }
      }
    });

    test('the same cause on a read is unavailable (control)', () {
      expect(_on('linux', 'dlopen').isUnavailable, isTrue);
    });

    test('says what the Linux check found', () {
      String remedy(SecretStoreOutcome outcome) => SecureAuthStorageException(
        platform: 'linux',
        operation: 'delete',
        cause: SecretStoreError(
          function: 'secret_password_clear_sync',
          message: 'check',
          outcome: outcome,
        ),
      ).remedy;
      expect(remedy(SecretStoreOutcome.mayBeLocked), contains('locked'));
      expect(remedy(SecretStoreOutcome.lockedItem), contains('locked'));
      expect(remedy(SecretStoreOutcome.stillThere), contains('still has it'));
      expect(remedy(SecretStoreOutcome.unverified), contains('Flatpak'));
    });

    test('a read whose check found a locked collection names no file', () {
      for (final SecretStoreOutcome outcome in SecretStoreOutcome.values) {
        final String remedy = SecureAuthStorageException(
          platform: 'linux',
          operation: 'read',
          cause: SecretStoreError(
            function: 'secret_password_lookup_sync',
            domain: 'secret-error',
            status: 2,
            message: 'check',
            outcome: outcome,
          ),
        ).remedy;
        expect(remedy, isNot(contains('FileAuthStorage')), reason: '$outcome');
      }
    });
  });

  group('migration messages', () {
    const String key = 'firebase_auth_providers_dart:api-key:[DEFAULT]';

    test('name the step and not the session key', () {
      const SecureAuthStorageMigrationIssue read =
          SecureAuthStorageMigrationIssue(
            key: key,
            step: MigrationStep.readOld,
            error: 'boom',
          );
      const SecureAuthStorageMigrationIssue delete =
          SecureAuthStorageMigrationIssue(
            key: key,
            step: MigrationStep.deleteOld,
            error: 'boom',
          );
      expect('$read', contains('could not be read from the old storage'));
      expect('$delete', contains('a copy of it remains there'));
      expect(read.key, key);
      for (final String text in <String>['$read', '$delete']) {
        expect(text, isNot(contains(key)));
        expect(text, isNot(contains('api-key')));
      }
    });

    test('the migration exception says whether the copy was deleted, without '
        'the session key', () {
      final String deleted = '${SecureAuthStorageMigrationException(key: key)}';
      final String kept =
          '${SecureAuthStorageMigrationException(key: key, cleanupError: 'x')}';
      expect(deleted, contains('was deleted'));
      expect(kept, contains('could not be deleted (x)'));
      for (final String text in <String>[deleted, kept]) {
        expect(text, isNot(contains(key)));
        expect(text, isNot(contains('api-key')));
      }
    });
  });
}

/// `isUnavailable` of 0.1.1, before the split moved to secure_flow_store.
bool _isUnavailable011(String platform, SecretStoreError cause) {
  if (cause.function == 'dlopen' || cause.function == 'SecretStore.platform') {
    return true;
  }
  return switch (platform) {
    'macOS' => cause.status == -25291 || cause.status == -25307,
    'linux' =>
      cause.domain == 'g-dbus-error-quark' ||
          cause.domain == 'g-io-error-quark' ||
          (cause.domain == 'secret-error' && cause.status == 2),
    'windows' =>
      cause.function == 'LOCALAPPDATA' ||
          ((cause.function == 'CryptProtectData' ||
                  cause.function == 'CryptUnprotectData') &&
              cause.status == 5),
    _ => false,
  };
}
