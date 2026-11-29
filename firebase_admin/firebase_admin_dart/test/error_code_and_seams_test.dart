import 'package:firebase_admin_dart/app_check.dart';
import 'package:firebase_admin_dart/auth.dart';
import 'package:test/test.dart';

void main() {
  group('errorCode', () {
    test('maps the code of every exception family', () {
      expect(
        const FirebaseAdminException(
          plugin: 'auth',
          code: 'user-not-found',
          message: 'm',
        ).errorCode,
        FirebaseAdminErrorCode.userNotFound,
      );
      expect(
        const FirebaseAppCheckAdminException(
          code: 'app-check-token-expired',
          message: 'm',
        ).errorCode,
        FirebaseAdminErrorCode.appCheckTokenExpired,
      );
      expect(
        FirebaseAuthAdminException.fromServer('DUPLICATE_LOCAL_ID').errorCode,
        FirebaseAdminErrorCode.uidAlreadyExists,
      );
    });

    test('an unlisted code is unknown', () {
      expect(
        const FirebaseAdminException(
          plugin: 'auth',
          code: 'made-up',
          message: 'm',
        ).errorCode,
        FirebaseAdminErrorCode.unknown,
      );
    });

    test('every value maps back to itself', () {
      for (final FirebaseAdminErrorCode value
          in FirebaseAdminErrorCode.values) {
        expect(FirebaseAdminErrorCode.fromCode(value.code), value);
      }
    });
  });

  group('FirebaseAdminApp.test', () {
    test('uses the clock', () {
      final DateTime fixed = DateTime.utc(2026, 1, 2);
      final FirebaseAdminApp app = FirebaseAdminApp.test(
        projectId: 'demo-test',
        authEmulatorHost: '127.0.0.1:9099',
        clock: () => fixed,
      );
      expect(app.now(), fixed);
      expect(app.isEmulator, isTrue);
    });

    test('refuses neither a credential nor an emulator host', () {
      expect(
        () => FirebaseAdminApp.test(projectId: 'demo-test'),
        throwsArgumentError,
      );
    });

    test('refuses both a credential and an emulator host', () {
      expect(
        () => FirebaseAdminApp.test(
          projectId: 'demo-test',
          credential: AdminCredential.serviceAccount(<String, Object?>{}),
          authEmulatorHost: '127.0.0.1:9099',
        ),
        throwsArgumentError,
      );
    });
  });
}
