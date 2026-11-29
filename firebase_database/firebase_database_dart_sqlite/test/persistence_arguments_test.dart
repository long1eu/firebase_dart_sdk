// The argument errors of the public entry points name the argument and say what to pass, and the
// `.test` constructor carries the test hooks.
@TestOn('vm')
library;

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
