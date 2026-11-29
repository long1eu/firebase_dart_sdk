import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:google_sign_in_dartio/google_sign_in_dartio.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';

class _MapStore extends Store {
  final Map<String, String> values = <String, String>{};

  @override
  void set(String key, String value) => values[key] = value;

  @override
  void remove(String key) => values.remove(key);

  @override
  String? get(String key) => values[key];

  @override
  void clearAll() => values.clear();
}

void main() {
  const String clientId = 'client.apps.googleusercontent.com';

  test('register makes GoogleSignInDart the platform implementation', () async {
    await GoogleSignInDart.register(clientId: clientId, store: _MapStore());

    expect(GoogleSignInPlatform.instance, isA<GoogleSignInDart>());
  });

  test('register without an exchange endpoint drops a stored refresh token',
      () async {
    // The key layout of the stored values: DataStorage___<clientId>__<field>.
    final _MapStore store = _MapStore()
      ..set('DataStorage___${clientId}__refreshToken', 'refresh');

    await GoogleSignInDart.register(clientId: clientId, store: store);

    expect(store.values, isEmpty);
  });

  test('signInSilently without a token asks for a sign-in', () async {
    await GoogleSignInDart.register(clientId: clientId, store: _MapStore());
    await GoogleSignInPlatform.instance.init();

    expect(
      GoogleSignInPlatform.instance.signInSilently(),
      throwsA(isA<PlatformException>().having((PlatformException e) => e.code,
          'code', GoogleSignIn.kSignInRequiredError)),
    );
  });
}
