import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:google_sign_in_dartio/google_sign_in_dartio.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

  test('registerWith leaves the platform instance alone', () async {
    await GoogleSignInDart.register(clientId: clientId, store: _MapStore());
    final GoogleSignInPlatform registered = GoogleSignInPlatform.instance;

    GoogleSignInDart.registerWith();

    expect(GoogleSignInPlatform.instance, same(registered));
  });

  group('default shared preferences store', () {
    // Every field DataStorage writes. The key layout,
    // DataStorage___<clientId>__<field>, is the same in every release.
    const List<String> fields = <String>[
      'idToken',
      'accessToken',
      'refreshToken',
      'scope',
      'expiresAt',
      'id',
      'name',
      'email',
      'picture',
    ];
    const String otherClientId = 'other.apps.googleusercontent.com';

    Map<String, Object> packageValues(String clientId) => <String, Object>{
          for (final String field in fields)
            // An expired token, so that disconnect makes no revoke request.
            'DataStorage___${clientId}__$field':
                field == 'expiresAt' ? '2020-01-01T00:00:00.000' : field,
        };

    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues(<String, Object>{
        ...packageValues(clientId),
        ...packageValues(otherClientId),
        'app_setting': 'kept',
        'app_counter': 3,
      });
    });

    test('signOut removes every key of the package and keeps the app data',
        () async {
      await GoogleSignInDart.register(clientId: clientId);
      await GoogleSignInPlatform.instance.init();

      await GoogleSignInPlatform.instance.signOut();

      final SharedPreferences preferences =
          await SharedPreferences.getInstance();
      expect(preferences.getKeys(), <String>{'app_setting', 'app_counter'});
      expect(preferences.getString('app_setting'), 'kept');
      expect(preferences.getInt('app_counter'), 3);
    });

    test('disconnect removes the user of this client and keeps the app data',
        () async {
      await GoogleSignInDart.register(clientId: clientId);
      await GoogleSignInPlatform.instance.init();

      await GoogleSignInPlatform.instance.disconnect();

      final SharedPreferences preferences =
          await SharedPreferences.getInstance();
      // The user id stays as a login hint for the next sign-in.
      expect(preferences.getKeys(), <String>{
        'DataStorage___${clientId}__id',
        ...packageValues(otherClientId).keys,
        'app_setting',
        'app_counter',
      });
      expect(preferences.getString('app_setting'), 'kept');
    });
  });
}
