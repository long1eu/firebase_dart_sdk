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
const SecretStoreFailure _unreachable = SecretStoreFailure.unreachable;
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
    for (final String function in <String>[
      'SecItemCopyMatching',
      'SecItemAdd',
      'SecItemUpdate',
      'SecItemDelete',
    ]) {
      expect(_on('macOS', function, status: -25308), _locked);
    }
  });

  test('macOS: -25293, also a locked keychain on macOS 26, stays other', () {
    expect(_on('macOS', 'SecItemCopyMatching', status: -25293), _other);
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

  test('Linux: no session bus is unavailable', () {
    // The codes linux_no_bus.dart shows: a socket that does not exist, and
    // no address with no X11 display to autolaunch a bus.
    expect(
      classifySecretStoreFailure(
        const SecretStoreError(
          function: 'secret_password_lookup_sync',
          domain: 'g-io-error-quark',
          status: 1,
          message: 'Could not connect: No such file or directory',
        ),
        platform: 'linux',
      ),
      _unavailable,
    );
    expect(
      _on(
        'linux',
        'secret_password_lookup_sync',
        status: 39,
        domain: 'g-io-error-quark',
      ),
      _unavailable,
    );
    expect(
      classifySecretStoreFailure(
        const SecretStoreError(
          function: 'secret_password_lookup_sync',
          domain: 'g-io-error-quark',
          status: 0,
          message: r'Cannot autolaunch D-Bus without X11 $DISPLAY',
        ),
        platform: 'linux',
      ),
      _unavailable,
    );
  });

  test('Linux: a Secret Service that does not answer is unreachable', () {
    // g-dbus-error-quark: SERVICE_UNKNOWN (2), NO_REPLY (4), ACCESS_DENIED
    // (9), TIMEOUT (12), UNKNOWN_METHOD (19, gnome-keyring without a login
    // collection).
    for (final int status in <int>[0, 2, 4, 9, 12, 19, 20]) {
      expect(
        _on(
          'linux',
          'secret_password_store_sync',
          status: status,
          domain: 'g-dbus-error-quark',
        ),
        _unreachable,
        reason: 'g-dbus $status',
      );
    }
    // g-io-error-quark: a generic failure, CLOSED (18), CANCELLED (19),
    // TIMED_OUT (24), DBUS_ERROR (36).
    for (final int status in <int>[0, 18, 19, 24, 36]) {
      expect(
        _on(
          'linux',
          'secret_password_lookup_sync',
          status: status,
          domain: 'g-io-error-quark',
        ),
        _unreachable,
        reason: 'g-io $status',
      );
    }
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

  test('Windows: DPAPI refuses to encrypt without an interactive logon', () {
    expect(_on('windows', 'CryptProtectData', status: 5), _unavailable);
    expect(_on('windows', 'LOCALAPPDATA'), _unavailable);
  });

  test('Windows: a refused write next to existing files is locked', () {
    expect(_on('windows', dpapiProtectExisting, status: 5), _locked);
    expect(_on('windows', dpapiProtectExisting, status: 13), _other);
  });

  test('Linux: no Secret Service that owns or can start the name', () {
    expect(_on('linux', secretServiceAbsent), _unavailable);
    expect(_on('macOS', secretServiceAbsent), _other);
  });

  test('Windows: a file DPAPI refuses to decrypt there is locked', () {
    expect(_on('windows', 'CryptUnprotectData', status: 5), _locked);
  });

  test('DPAPI access denied, by function', () {
    const SecretStoreError protect = SecretStoreError(
      function: 'CryptProtectData',
      status: 5,
      message: 'x',
    );
    const SecretStoreError unprotect = SecretStoreError(
      function: 'CryptUnprotectData',
      status: 5,
      message: 'x',
    );
    expect(isDpapiAccessDenied(protect), isTrue);
    expect(isDpapiAccessDenied(unprotect), isTrue);
    expect(
      isDpapiAccessDenied(unprotect, function: 'CryptProtectData'),
      isFalse,
    );
    expect(
      isDpapiAccessDenied(
        const SecretStoreError(function: 'File.read', status: 5, message: 'x'),
      ),
      isFalse,
    );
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
