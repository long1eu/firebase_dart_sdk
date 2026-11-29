import 'package:apple_relay_firebase/apple_relay_firebase.dart';
import 'package:test/test.dart';

void main() {
  test('the token check is always on; the path defaults to /apple', () {
    final config = firebaseRelayConfig(
      servicesId: 'com.example.app.web',
      environment: const <String, String>{'APPLE_RELAY_VERIFY_TOKENS': 'false'},
    );
    expect(config.verifyTokens, isTrue);
    expect(config.path, '/apple');
    expect(config.servicesId, 'com.example.app.web');
    expect(
      firebaseRelayConfig(
        servicesId: 'com.example.app.web',
        environment: const <String, String>{
          'APPLE_RELAY_PATH': '/sign-in/apple',
        },
      ).path,
      '/sign-in/apple',
    );
  });
}
