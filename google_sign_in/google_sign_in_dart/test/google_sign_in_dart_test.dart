import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:google_sign_in_dart/google_sign_in_dart.dart';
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
    await GoogleSignInDart.register(
      clientId: clientId,
      clientSecret: 'secret',
      store: _MapStore(),
    );

    expect(GoogleSignInPlatform.instance, isA<GoogleSignInDart>());
  });

  test('register with an https exchange endpoint', () async {
    await GoogleSignInDart.register(
      clientId: clientId,
      exchangeEndpoint: 'https://example.com/exchange',
      store: _MapStore(),
    );

    expect(GoogleSignInPlatform.instance, isA<GoogleSignInDart>());
  });

  group('4: register refuses', () {
    test('neither a client secret nor an exchange endpoint', () {
      expect(
        GoogleSignInDart.register(clientId: clientId, store: _MapStore()),
        throwsArgumentError,
      );
    });

    test('both', () {
      expect(
        GoogleSignInDart.register(
          clientId: clientId,
          clientSecret: 'secret',
          exchangeEndpoint: 'https://example.com/exchange',
          store: _MapStore(),
        ),
        throwsArgumentError,
      );
    });

    test('an http:// exchange endpoint', () {
      expect(
        GoogleSignInDart.register(
          clientId: clientId,
          exchangeEndpoint: 'http://example.com/exchange',
          store: _MapStore(),
        ),
        throwsArgumentError,
      );
    });

    test('an exchange endpoint that is not a URL, without echoing it', () {
      expect(
        () => GoogleSignInDart.register(
          clientId: clientId,
          exchangeEndpoint: 'https://[bad?key=SECRET',
          store: _MapStore(),
        ),
        throwsA(
          isA<ArgumentError>().having(
            (ArgumentError e) => '$e',
            'text',
            isNot(contains('SECRET')),
          ),
        ),
      );
    });

    test('an empty client id', () {
      expect(
        GoogleSignInDart.register(clientId: '', clientSecret: 'secret'),
        throwsArgumentError,
      );
    });

    for (final TargetPlatform platform in <TargetPlatform>[
      TargetPlatform.android,
      TargetPlatform.iOS,
    ]) {
      test('Android and iOS: ${platform.name}', () async {
        debugDefaultTargetPlatformOverride = platform;
        try {
          await expectLater(
            GoogleSignInDart.register(
              clientId: clientId,
              clientSecret: 'secret',
              store: _MapStore(),
            ),
            throwsUnsupportedError,
          );
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }
  });

  test('init refuses another client id, a scope with a space and a bad '
      'hosted domain', () async {
    await GoogleSignInDart.register(
      clientId: clientId,
      clientSecret: 'secret',
      store: _MapStore(),
    );
    final GoogleSignInPlatform plugin = GoogleSignInPlatform.instance;

    expect(plugin.init(clientId: 'other'), throwsArgumentError);
    expect(plugin.init(scopes: <String>['a b']), throwsArgumentError);
    expect(plugin.init(hostedDomain: 'not a domain'), throwsArgumentError);
  });

  test('signInSilently without a session asks for a sign-in', () async {
    await GoogleSignInDart.register(
      clientId: clientId,
      clientSecret: 'secret',
      store: _MapStore(),
    );
    await GoogleSignInPlatform.instance.init();

    expect(
      GoogleSignInPlatform.instance.signInSilently(),
      throwsA(
        isA<PlatformException>().having(
          (PlatformException e) => e.code,
          'code',
          GoogleSignIn.kSignInRequiredError,
        ),
      ),
    );
  });

  test('registerWith leaves the platform instance alone', () async {
    await GoogleSignInDart.register(
      clientId: clientId,
      clientSecret: 'secret',
      store: _MapStore(),
    );
    final GoogleSignInPlatform registered = GoogleSignInPlatform.instance;

    GoogleSignInDart.registerWith();

    expect(GoogleSignInPlatform.instance, same(registered));
  });

  group('default shared preferences store', () {
    const String otherClientId = 'other.apps.googleusercontent.com';

    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues(<String, Object>{
        // A 0.3 session.
        'DataStorage___${clientId}__refreshToken': 'old-refresh',
        'DataStorage___${clientId}__accessToken': 'old-access',
        'DataStorage___${clientId}__id': 'old-sub',
        'DataStorage___${otherClientId}__session': 'other',
        'app_setting': 'kept',
        'app_counter': 3,
      });
    });

    test('the first read deletes the 0.3 token keys; signOut touches only '
        'this client and keeps the app data', () async {
      await GoogleSignInDart.register(clientId: clientId, clientSecret: 's');
      await GoogleSignInPlatform.instance.init();

      expect(await GoogleSignInPlatform.instance.isSignedIn(), isFalse);
      await GoogleSignInPlatform.instance.signOut();

      final SharedPreferences preferences =
          await SharedPreferences.getInstance();
      expect(preferences.getKeys(), <String>{
        'DataStorage___${clientId}__id',
        'DataStorage___${otherClientId}__session',
        'app_setting',
        'app_counter',
      });
      expect(preferences.getInt('app_counter'), 3);
    });

    test('disconnect without a session says nothing was revoked', () async {
      await GoogleSignInDart.register(clientId: clientId, clientSecret: 's');
      await GoogleSignInPlatform.instance.init();

      await expectLater(
        GoogleSignInPlatform.instance.disconnect(),
        throwsA(
          isA<PlatformException>().having(
            (PlatformException e) => e.code,
            'code',
            revokeUnconfirmedError,
          ),
        ),
      );
    });
  });
}
