import 'package:secure_flow_store/secure_flow_store.dart';
import 'package:test/test.dart';

SecretStoreFailure _on(
  String platform,
  String function, {
  int? status,
  String? domain,
}) => classifySecretStoreFailure(
  SecretStoreError(
    function: function,
    status: status,
    domain: domain,
    message: 'system message',
  ),
  platform: platform,
);

const SecretStoreFailure _unavailable = SecretStoreFailure.unavailable;
const SecretStoreFailure _locked = SecretStoreFailure.locked;
const SecretStoreFailure _other = SecretStoreFailure.other;

void main() {
  test('the library cannot be loaded, on every platform', () {
    for (final String platform in <String>['macOS', 'linux', 'windows']) {
      expect(_on(platform, 'dlopen'), _unavailable, reason: platform);
    }
  });

  test('a system without a supported store', () {
    expect(_on('fuchsia', 'SecretStore.platform'), _unavailable);
  });

  test('macOS: no keychain, no default keychain', () {
    expect(_on('macOS', 'SecItemAdd', status: -25291), _unavailable);
    expect(_on('macOS', 'SecItemAdd', status: -25307), _unavailable);
  });

  test('macOS: a locked keychain that cannot prompt is locked', () {
    expect(_on('macOS', 'SecItemCopyMatching', status: -25308), _locked);
  });

  test('macOS: a denied or cancelled prompt, other statuses are other', () {
    for (final int status in <int>[-25293, -128, -25300, -34018]) {
      expect(
        _on('macOS', 'SecItemCopyMatching', status: status),
        _other,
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
      ),
      _unavailable,
    );
    expect(
      _on(
        'linux',
        'secret_password_store_sync',
        status: 0,
        domain: 'g-io-error-quark',
      ),
      _unavailable,
    );
  });

  test('Linux: a locked collection is locked', () {
    expect(
      _on(
        'linux',
        'secret_password_store_sync',
        status: 2,
        domain: 'secret-error',
      ),
      _locked,
    );
  });

  test('Linux: other libsecret errors and bad text are other', () {
    expect(
      _on(
        'linux',
        'secret_password_lookup_sync',
        status: 1,
        domain: 'secret-error',
      ),
      _other,
    );
    expect(_on('linux', 'secret_password_lookup_sync'), _other);
  });

  test('Windows: DPAPI refuses access without an interactive logon', () {
    expect(_on('windows', 'CryptProtectData', status: 5), _unavailable);
    expect(_on('windows', 'CryptUnprotectData', status: 5), _unavailable);
    expect(_on('windows', 'LOCALAPPDATA'), _unavailable);
  });

  test('Windows: a value that does not decrypt, a file error are other', () {
    expect(_on('windows', 'CryptUnprotectData', status: 13), _other);
    expect(_on('windows', 'File.read', status: 5), _other);
    expect(_on('windows', 'File.write', status: 32), _other);
  });

  test('a status of one platform means nothing on another', () {
    expect(_on('linux', 'SecItemAdd', status: -25291), _other);
    expect(_on('linux', 'SecItemAdd', status: -25308), _other);
    expect(_on('macOS', 'CryptProtectData', status: 5), _other);
    expect(
      _on(
        'windows',
        'secret_password_store_sync',
        domain: 'secret-error',
        status: 2,
      ),
      _other,
    );
  });

  test('an exception that is not a SecretStoreError is other', () {
    expect(
      classifySecretStoreFailure(Exception('custom'), platform: 'linux'),
      _other,
    );
  });

  test('the running system by default', () {
    const SecretStoreError locked = SecretStoreError(
      function: 'SecItemCopyMatching',
      status: -25308,
      message: 'interaction not allowed',
    );
    expect(
      classifySecretStoreFailure(locked),
      classifySecretStoreFailure(locked, platform: secretStorePlatform()),
    );
  });
}
