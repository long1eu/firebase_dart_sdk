import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

void main() {
  group('FirebaseAppCheck.test', () {
    late FirebaseApp app;
    setUp(() async {
      app = await Firebase.initializeApp(
        name: 'idiomatic-${DateTime.now().microsecondsSinceEpoch}',
        options: const FirebaseOptions(
          apiKey: 'AIzaSyFakeKeyFakeKeyFakeKeyFakeKeyFake0',
          appId: '1:123456789012:web:0123456789abcdef',
          projectId: 'demo-test',
          messagingSenderId: '123456789012',
        ),
      );
    });

    AppCheckToken tokenAt(DateTime now) => AppCheckToken(
      token: 'abc',
      expireTime: now.add(const Duration(hours: 1)),
    );

    test(
      'carries the hooks of the clock, the random source and the origin',
      () async {
        final DateTime now = DateTime.utc(2030);
        final AppCheckToken token = tokenAt(now);
        final FirebaseAppCheck appCheck = FirebaseAppCheck.test(
          app,
          provider: CustomAppCheckProvider(
            getToken: (AppCheckTokenRequest request) async => token,
          ),
          autoRefresh: false,
          clock: () => now,
          elapsed: () => Duration.zero,
          random: () => 0.5,
          serverOrigin: Uri.https('example.test'),
        );
        expect(await appCheck.getToken(), token);
        await appCheck.close();
      },
    );

    test('the main constructor has no test hooks', () async {
      final FirebaseAppCheck appCheck = FirebaseAppCheck(
        app,
        provider: CustomAppCheckProvider(
          getToken: (AppCheckTokenRequest request) async =>
              tokenAt(DateTime.now().toUtc()),
        ),
        autoRefresh: false,
      );
      expect((await appCheck.getToken()).token, 'abc');
      await appCheck.close();
    });
  });

  group('AppCheckTokenRequest', () {
    test('is a value', () {
      const AppCheckTokenRequest a = AppCheckTokenRequest(limitedUse: true);
      expect(a, const AppCheckTokenRequest(limitedUse: true));
      expect(a.hashCode, const AppCheckTokenRequest(limitedUse: true).hashCode);
      expect(a, isNot(const AppCheckTokenRequest(forceRefresh: true)));
      expect(a, isNot(const AppCheckTokenRequest()));
      expect(
        const AppCheckTokenRequest(forceRefresh: true),
        isNot(const AppCheckTokenRequest()),
      );
      expect(a.forceRefresh, isFalse);
      expect('$a', contains('limitedUse: true'));
    });

    test('reaches the callback with the flags of each call', () async {
      final List<AppCheckTokenRequest> seen = <AppCheckTokenRequest>[];
      final FirebaseApp app = await Firebase.initializeApp(
        name: 'request-${DateTime.now().microsecondsSinceEpoch}',
        options: const FirebaseOptions(
          apiKey: 'AIzaSyFakeKeyFakeKeyFakeKeyFakeKeyFake0',
          appId: '1:123456789012:web:0123456789abcdef',
          projectId: 'demo-test',
          messagingSenderId: '123456789012',
        ),
      );
      int n = 0;
      final FirebaseAppCheck appCheck = FirebaseAppCheck(
        app,
        provider: CustomAppCheckProvider(
          getToken: (AppCheckTokenRequest request) async {
            seen.add(request);
            return AppCheckToken(
              token: 'tok-${n++}',
              expireTime: DateTime.now().toUtc().add(const Duration(hours: 1)),
            );
          },
        ),
        autoRefresh: false,
      );
      await appCheck.getToken();
      await appCheck.getLimitedUseToken();
      await appCheck.close();
      expect(seen, <AppCheckTokenRequest>[
        const AppCheckTokenRequest(),
        const AppCheckTokenRequest(limitedUse: true),
      ]);
    });
  });

  group('AppCheckProvider', () {
    test('is sealed: a switch over it is exhaustive', () {
      final AppCheckProvider provider = DebugAppCheckProvider(
        debugToken: DebugAppCheckProvider.generateDebugToken(),
      );
      final String kind = switch (provider) {
        DebugAppCheckProvider() => 'debug',
        CustomAppCheckProvider() => 'custom',
        RecaptchaEnterpriseAppCheckProvider() => 'recaptcha-enterprise',
      };
      expect(kind, 'debug');
    });
  });

  group('configuration is checked at construction', () {
    for (final (String, FirebaseOptions) c in <(String, FirebaseOptions)>[
      (
        'apiKey',
        const FirebaseOptions(
          apiKey: '',
          appId: '1:123456789012:web:0123456789abcdef',
          projectId: 'demo-test',
          messagingSenderId: '1',
        ),
      ),
      (
        'projectId',
        const FirebaseOptions(
          apiKey: 'AIzaSyFakeKeyFakeKeyFakeKeyFakeKeyFake0',
          appId: '1:123456789012:web:0123456789abcdef',
          messagingSenderId: '1',
        ),
      ),
    ]) {
      test(
        'a debug provider without ${c.$1} throws an ArgumentError',
        () async {
          final FirebaseApp app = await Firebase.initializeApp(
            name: 'cfg-${c.$1}-${DateTime.now().microsecondsSinceEpoch}',
            options: c.$2,
          );
          expect(
            () => FirebaseAppCheck(
              app,
              provider: DebugAppCheckProvider(
                debugToken: DebugAppCheckProvider.generateDebugToken(),
              ),
            ),
            throwsA(
              isA<ArgumentError>().having(
                (ArgumentError e) => e.toString(),
                'names the option',
                contains('FirebaseOptions.${c.$1}'),
              ),
            ),
          );
          // Nothing was installed on the app by the failed construction.
          expect(app.appCheckProvider, isNull);
        },
      );

      test('a custom provider needs no ${c.$1}', () async {
        final FirebaseApp app = await Firebase.initializeApp(
          name: 'cfg-custom-${c.$1}-${DateTime.now().microsecondsSinceEpoch}',
          options: c.$2,
        );
        final FirebaseAppCheck appCheck = FirebaseAppCheck(
          app,
          provider: CustomAppCheckProvider(
            getToken: (AppCheckTokenRequest request) async => AppCheckToken(
              token: 't',
              expireTime: DateTime.now().toUtc().add(const Duration(hours: 1)),
            ),
          ),
          autoRefresh: false,
        );
        await appCheck.close();
      });
    }
  });

  group('lifecycle', () {
    late FirebaseApp app;
    setUp(() async {
      app = await Firebase.initializeApp(
        name: 'life-${DateTime.now().microsecondsSinceEpoch}',
        options: const FirebaseOptions(
          apiKey: 'AIzaSyFakeKeyFakeKeyFakeKeyFakeKeyFake0',
          appId: '1:123456789012:web:0123456789abcdef',
          projectId: 'demo-test',
          messagingSenderId: '123456789012',
        ),
      );
    });

    FirebaseAppCheck create() => FirebaseAppCheck(
      app,
      provider: CustomAppCheckProvider(
        getToken: (AppCheckTokenRequest request) async => AppCheckToken(
          token: 't',
          expireTime: DateTime.now().toUtc().add(const Duration(hours: 1)),
        ),
      ),
      autoRefresh: false,
    );

    test('isClosed turns true once, and close is idempotent', () async {
      final FirebaseAppCheck appCheck = create();
      expect(appCheck.isClosed, isFalse);
      final Future<void> first = appCheck.close();
      expect(appCheck.isClosed, isTrue);
      await first;
      await appCheck.close();
      expect(appCheck.isClosed, isTrue);
    });

    test('new calls after close throw a StateError', () async {
      final FirebaseAppCheck appCheck = create();
      await appCheck.close();
      await expectLater(appCheck.getToken(), throwsStateError);
      await expectLater(appCheck.getLimitedUseToken(), throwsStateError);
      expect(() => appCheck.autoRefresh = true, throwsStateError);
    });

    test('the app deleting closes the instance', () async {
      final FirebaseAppCheck appCheck = create();
      await app.delete();
      await Future<void>.delayed(Duration.zero);
      expect(appCheck.isClosed, isTrue);
    });

    test('autoRefresh is a property', () async {
      final FirebaseAppCheck appCheck = create();
      expect(appCheck.autoRefresh, isFalse);
      appCheck.autoRefresh = true;
      expect(appCheck.autoRefresh, isTrue);
      await appCheck.close();
    });
  });

  group('AppCheckErrorCode', () {
    test('maps every documented code', () {
      for (final AppCheckErrorCode value in AppCheckErrorCode.values) {
        if (value == AppCheckErrorCode.unknown) {
          continue;
        }
        expect(AppCheckErrorCode.fromCode(value.code), value);
        final FirebaseAppCheckException error = FirebaseAppCheckException(
          code: value.code,
          message: 'm',
        );
        expect(error.errorCode, value);
      }
    });

    test('has one value per exported code, in order', () {
      expect(
        AppCheckErrorCode.values
            .where((AppCheckErrorCode c) => c != AppCheckErrorCode.unknown)
            .map((AppCheckErrorCode c) => c.code),
        <String>[
          'fetch-network-error',
          'fetch-timeout',
          'fetch-status-error',
          'fetch-parse-error',
          'throttled',
          'provider-error',
          'provider-timeout',
          'recaptcha-error',
          'app-check-closed',
        ],
      );
    });

    test('an unlisted code is unknown', () {
      const FirebaseAppCheckException error = FirebaseAppCheckException(
        code: 'something-new',
        message: 'm',
      );
      expect(error.errorCode, AppCheckErrorCode.unknown);
    });
  });

  group('AppCheckToken', () {
    final DateTime utc = DateTime.utc(2030, 1, 2, 3, 4, 5);

    test('equal tokens are equal and share a hash code', () {
      final AppCheckToken a = AppCheckToken(token: 't', expireTime: utc);
      final AppCheckToken b = AppCheckToken(token: 't', expireTime: utc);
      expect(a, b);
      expect(a.hashCode, b.hashCode);
    });

    test('a different token or expiry is not equal', () {
      final AppCheckToken a = AppCheckToken(token: 't', expireTime: utc);
      expect(a, isNot(AppCheckToken(token: 'u', expireTime: utc)));
      expect(
        a,
        isNot(
          AppCheckToken(
            token: 't',
            expireTime: utc.add(const Duration(seconds: 1)),
          ),
        ),
      );
    });

    test('expireTime is normalised to UTC and equal across zones', () {
      final AppCheckToken a = AppCheckToken(token: 't', expireTime: utc);
      final AppCheckToken local = AppCheckToken(
        token: 't',
        expireTime: utc.toLocal(),
      );
      expect(local.expireTime.isUtc, isTrue);
      expect(local.expireTime, utc);
      expect(local, a);
      expect(local.hashCode, a.hashCode);
    });

    test('toString does not print the token', () {
      expect(
        AppCheckToken(token: 'secret-text', expireTime: utc).toString(),
        isNot(contains('secret-text')),
      );
    });
  });
}
