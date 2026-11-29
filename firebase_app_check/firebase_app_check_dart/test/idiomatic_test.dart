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

    test(
      'carries the hooks, and the main constructor still accepts them',
      () async {
        final DateTime now = DateTime.utc(2030);
        final AppCheckToken token = AppCheckToken(
          token: 'abc',
          expireTime: now.add(const Duration(hours: 1)),
        );
        final FirebaseAppCheck viaTest = FirebaseAppCheck.test(
          app,
          provider: CustomAppCheckProvider(
            getToken:
                ({
                  required bool limitedUse,
                  required bool forceRefresh,
                }) async => token,
          ),
          autoRefresh: false,
          clock: () => now,
          elapsed: () => Duration.zero,
          random: () => 0.5,
          serverOrigin: Uri.https('example.test'),
        );
        expect(await viaTest.getToken(), token);
        await viaTest.close();

        final FirebaseAppCheck viaMain = FirebaseAppCheck(
          app,
          provider: CustomAppCheckProvider(
            getToken:
                ({
                  required bool limitedUse,
                  required bool forceRefresh,
                }) async => token,
          ),
          autoRefresh: false,
          // ignore: deprecated_member_use_from_same_package
          clock: () => now,
        );
        expect(await viaMain.getToken(), token);
        await viaMain.close();
      },
    );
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
      // ignore: deprecated_member_use_from_same_package
      final List<String> codes = firebaseAppCheckExceptionCodes;
      expect(
        AppCheckErrorCode.values
            .where((AppCheckErrorCode c) => c != AppCheckErrorCode.unknown)
            .map((AppCheckErrorCode c) => c.code),
        codes,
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
