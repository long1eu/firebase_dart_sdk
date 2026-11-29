// The argument errors of the public entry points name the argument and say what to pass, and the
// `.test` constructor carries the test hooks.
@TestOn('vm')
library;

import 'package:firebase_database_dart/storage_engine.dart';
import 'package:firebase_database_dart_sqlite/firebase_database_dart_sqlite.dart';
import 'package:test/test.dart';

import 'support/store_fixture.dart';

void main() {
  test('an empty directory is an ArgumentError that names the argument', () {
    expect(
      () => SqlitePersistence(''),
      throwsA(
        isA<ArgumentError>()
            .having((ArgumentError e) => e.name, 'name', 'directory')
            .having(
              (ArgumentError e) => e.message,
              'message',
              contains('must not be empty'),
            ),
      ),
    );
  });

  test('the .test constructor takes the options and checks the directory', () {
    final StoreFixture fixture = StoreFixture();
    addTearDown(fixture.dispose);
    final SqlitePersistence persistence = SqlitePersistence.test(
      fixture.directory,
      options: fixture.options(),
    );
    expect(persistence.directory, fixture.directory);
    expect(
      () => SqlitePersistence.test('', options: fixture.options()),
      throwsArgumentError,
    );
  });

  test('the deprecated options parameter still reaches the store', () async {
    final StoreFixture fixture = StoreFixture();
    addTearDown(fixture.dispose);
    final SqlitePersistence persistence = SqlitePersistence(
      fixture.directory,
      // ignore: deprecated_member_use_from_same_package
      options: fixture.options(),
    );
    final PersistenceStorageEngine engine = await persistence.open(
      PersistenceKey(
        appName: '[DEFAULT]',
        databaseUrl: Uri.parse('https://demo-test-default-rtdb.firebaseio.com'),
      ),
    );
    addTearDown(engine.close);
    // The lease refresh timer comes from the fixture's options, not a real Timer.
    expect(fixture.timers, isNotEmpty);
    expect(
      // ignore: deprecated_member_use_from_same_package
      () => SqlitePersistence('', options: fixture.options()),
      throwsArgumentError,
    );
  });

  test('a URL that is not a database URL is an ArgumentError with the URL', () {
    final Uri url = Uri.parse('https://example.com/not-a-database');
    expect(
      () =>
          clearSqlitePersistence('dir', appName: '[DEFAULT]', databaseUrl: url),
      throwsA(
        isA<ArgumentError>()
            .having((ArgumentError e) => e.name, 'name', 'databaseUrl')
            .having((ArgumentError e) => e.invalidValue, 'value', url),
      ),
    );
  });
}
