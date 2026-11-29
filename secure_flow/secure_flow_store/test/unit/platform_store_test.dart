import 'package:secure_flow_store/secure_flow_store.dart';
import 'package:secure_flow_store/src/linux/libsecret_store.dart';
import 'package:secure_flow_store/src/macos/keychain_store.dart';
import 'package:secure_flow_store/src/windows/dpapi_store.dart';
import 'package:test/test.dart';

void main() {
  test('default service: firebase_auth_secure_storage', () {
    expect(SecretStore.defaultService, 'firebase_auth_secure_storage');
  });

  test('the platform store uses that service by default', () {
    final SecretStore platform = SecretStore.platform();
    if (platform is KeychainSecretStore) {
      expect(platform.service, 'firebase_auth_secure_storage');
    } else if (platform is LibsecretSecretStore) {
      expect(platform.service, 'firebase_auth_secure_storage');
    } else if (platform is DpapiSecretStore) {
      expect(platform.fileOf('a'), contains(r'\firebase_auth_secure_storage\'));
    }
  });

  test('the platform store takes another service', () {
    final SecretStore platform = SecretStore.platform(service: 'com.example');
    if (platform is KeychainSecretStore) {
      expect(platform.service, 'com.example');
    } else if (platform is LibsecretSecretStore) {
      expect(platform.service, 'com.example');
    } else if (platform is DpapiSecretStore) {
      expect(platform.fileOf('a'), contains(r'\com.example\'));
    }
  });
}
