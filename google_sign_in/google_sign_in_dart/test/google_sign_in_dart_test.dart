import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:google_sign_in_dart/google_sign_in_dart.dart';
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

  // The default store (the OS secret store) is not registered here: its
  // probe would reach this machine's real keychain. Its tests, on fakes, are
  // in secure_session_store_test.dart.
}
