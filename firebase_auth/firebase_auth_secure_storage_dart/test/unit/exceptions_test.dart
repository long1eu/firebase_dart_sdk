import 'package:firebase_auth_secure_storage_dart/firebase_auth_secure_storage_dart.dart';
import 'package:secure_flow_store/secure_flow_store.dart'
    show dpapiProtectExisting, secretServiceAbsent;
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

    test('macOS: a locked keychain that cannot prompt is not unavailable', () {
      expect(
        _on('macOS', 'SecItemCopyMatching', status: -25308).isUnavailable,
        isFalse,
      );
    });

    test('the new causes of 0.1.2 answer as their 0.1.1 cases did', () {
      // No Secret Service on the bus: 0.1.1 saw a g-dbus error (true).
      expect(_on('linux', secretServiceAbsent).isUnavailable, isTrue);
      // A refused write next to existing files: 0.1.1 saw
      // CryptProtectData 5 (true).
      expect(
        _on('windows', dpapiProtectExisting, status: 5).isUnavailable,
        isTrue,
      );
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

    test('macOS: -25293 says unlock first, deleting last', () {
      final String remedy = _on(
        'macOS',
        'SecItemCopyMatching',
        status: -25293,
      ).remedy;
      expect(remedy, contains('unlock-keychain'));
      expect(remedy, contains('last resort'));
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

  group('migration messages', () {
    test('name the step and the key', () {
      const SecureAuthStorageMigrationIssue read =
          SecureAuthStorageMigrationIssue(
            key: 'k',
            step: MigrationStep.readOld,
            error: 'boom',
          );
      const SecureAuthStorageMigrationIssue delete =
          SecureAuthStorageMigrationIssue(
            key: 'k',
            step: MigrationStep.deleteOld,
            error: 'boom',
          );
      expect('$read', contains('could not be read from the old storage'));
      expect('$delete', contains('a copy of it remains there'));
    });

    test('the migration exception says whether the copy was deleted', () {
      expect(
        '${SecureAuthStorageMigrationException(key: 'k')}',
        contains('was deleted'),
      );
      expect(
        '${SecureAuthStorageMigrationException(key: 'k', cleanupError: 'x')}',
        contains('could not be deleted (x)'),
      );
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
