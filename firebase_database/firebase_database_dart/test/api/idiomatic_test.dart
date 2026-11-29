// The typed error code and the `.test` constructor of the public API.
import 'package:firebase_database_dart/firebase_database_dart.dart';
import 'package:test/test.dart';

import 'support/fake_time.dart';
import 'support/harness.dart';

void main() {
  group('DatabaseErrorCode', () {
    test('each public code maps both ways', () {
      for (final DatabaseErrorCode value in DatabaseErrorCode.values) {
        expect(DatabaseErrorCode.fromCode(value.code), value);
        final FirebaseDatabaseException e = FirebaseDatabaseException(
          code: value.code,
          message: 'm',
        );
        expect(e.errorCode, value);
        expect(e.code, value.code);
      }
    });

    test('names the codes of the documentation table', () {
      const Map<String, DatabaseErrorCode> expected =
          <String, DatabaseErrorCode>{
            'permission-denied': DatabaseErrorCode.permissionDenied,
            'disconnected': DatabaseErrorCode.disconnected,
            'max-retries': DatabaseErrorCode.maxRetries,
            'overridden-by-set': DatabaseErrorCode.overriddenBySet,
            'unavailable': DatabaseErrorCode.unavailable,
            'network-error': DatabaseErrorCode.networkError,
            'write-canceled': DatabaseErrorCode.writeCanceled,
            'index-not-defined': DatabaseErrorCode.indexNotDefined,
            'operation-failed': DatabaseErrorCode.operationFailed,
            'too-big': DatabaseErrorCode.tooBig,
            'database-closed': DatabaseErrorCode.databaseClosed,
            'data-stale': DatabaseErrorCode.dataStale,
            'unknown': DatabaseErrorCode.unknown,
          };
      expected.forEach((String code, DatabaseErrorCode value) {
        expect(
          FirebaseDatabaseException(code: code, message: 'm').errorCode,
          value,
        );
      });
    });

    test('an unknown string maps to unknown and code is kept', () {
      const FirebaseDatabaseException e = FirebaseDatabaseException(
        code: 'brand-new',
        message: 'm',
      );
      expect(e.errorCode, DatabaseErrorCode.unknown);
      expect(e.code, 'brand-new');
    });
  });

  group('FirebaseDatabase.test', () {
    test('the clock and random seams make push ids deterministic', () {
      String firstKey() => fakeTime((FakeTime time) {
        final FirebaseDatabase db = FirebaseDatabase.test(
          newTestApp(),
          databaseUrl: 'https://demo-default-rtdb.firebaseio.com',
          clock: () => DateTime.utc(2026),
          random: () => 0.5,
        );
        return db.ref('a').push().key!;
      });
      expect(firstKey(), hasLength(20));
      expect(firstKey(), firstKey());
    });

    test('the main constructor still takes the deprecated seams', () {
      String firstKey() => fakeTime((FakeTime time) {
        final FirebaseDatabase db = FirebaseDatabase(
          newTestApp(),
          databaseUrl: 'https://demo-default-rtdb.firebaseio.com',
          // ignore: deprecated_member_use_from_same_package
          clock: () => DateTime.utc(2026),
          // ignore: deprecated_member_use_from_same_package
          random: () => 0.5,
        );
        return db.ref('a').push().key!;
      });
      expect(firstKey(), firstKey());
    });
  });
}
