// The default client factory: without an emulator the main constructor, with one
// `FirebaseDatabase.emulator` on the host and port of the settings' `host:port`.
import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_database_dart/firebase_database_dart.dart' as fs;
import 'package:firebase_database_dart_platform/src/firebase_database.dart';
import 'package:flutter_test/flutter_test.dart';

int _apps = 0;

dart_app.FirebaseApp _app() => dart_app.FirebaseApp.withOptions(
  const dart_app.FirebaseOptions(
    apiKey: 'test-key',
    appId: '1:1234567890:dart:test',
    projectId: 'demo-client',
  ),
  name: 'create-client-${_apps++}',
);

Future<String> _urlOf(DatabaseClientSettings settings) async {
  final fs.FirebaseDatabase db = createClient(_app(), settings);
  final String url = db.databaseUrl.toString();
  await db.close();
  return url;
}

void main() {
  void logger(fs.DatabaseLogLevel level, String message) {}

  test('without an emulator: the production default database', () async {
    expect(
      await _urlOf(DatabaseClientSettings(logger: logger)),
      'https://demo-client-default-rtdb.firebaseio.com',
    );
  });

  test('with an emulator: its host and port', () async {
    expect(
      await _urlOf(
        DatabaseClientSettings(logger: logger, emulatorHost: '10.0.2.2:9000'),
      ),
      'http://10.0.2.2:9000?ns=demo-client-default-rtdb',
    );
  });

  test('with an IPv6 emulator host in brackets', () async {
    expect(
      await _urlOf(
        DatabaseClientSettings(
          logger: logger,
          emulatorHost: '[::1]:9100',
          databaseUrl: 'http://localhost:9100?ns=other',
        ),
      ),
      'http://[::1]:9100?ns=other',
    );
  });

  for (final String bad in <String>[
    'localhost',
    'localhost:abc',
    'localhost:',
    'localhost:+9000',
    'localhost: 9000',
    'localhost:9000 ',
    'localhost:0x10',
    'localhost:-1',
    'localhost:123456',
    'user:secret@localhost:x',
  ]) {
    test('an emulator host $bad that is not host:port: ArgumentError', () {
      expect(
        () => createClient(
          _app(),
          DatabaseClientSettings(logger: logger, emulatorHost: bad),
        ),
        throwsA(
          isA<ArgumentError>()
              .having((ArgumentError e) => e.runtimeType, 'type', ArgumentError)
              .having((ArgumentError e) => e.name, 'name', 'emulatorHost')
              // The value is not repeated: it may hold a secret.
              .having((ArgumentError e) => e.invalidValue, 'invalidValue', isNull)
              .having((ArgumentError e) => '$e', 'text', isNot(contains(bad)))
              .having(
                (ArgumentError e) => e.message,
                'message',
                'Must be host:port.',
              ),
        ),
      );
    });
  }

  for (final String outOfRange in <String>['localhost:0', 'localhost:65536']) {
    test('an emulator port out of range in $outOfRange: ArgumentError', () {
      expect(
        () => createClient(
          _app(),
          DatabaseClientSettings(logger: logger, emulatorHost: outOfRange),
        ),
        throwsA(
          isA<ArgumentError>()
              .having((ArgumentError e) => e.name, 'name', 'port')
              .having(
                (ArgumentError e) => e.message,
                'message',
                'Must be 1 to 65535.',
              ),
        ),
      );
    });
  }

  // The one emulator host rule, through firebase_database_dart (D7 of the design note of
  // 2026-12-06): no client is made, and the host is not repeated.
  for (final String refused in <String>[
    'x.firebaseio.com:443',
    'my-proj-default-rtdb.europe-west1.firebasedatabase.app:443',
    'identitytoolkit.googleapis.com:443',
    'firebasestorage%2egoogleapis%2ecom:443',
    'firebase_emulators:9000',
    'user:secret@localhost:9000',
    '127.1:9000',
  ]) {
    test('the emulator host $refused is refused: ArgumentError', () {
      expect(
        () => createClient(
          _app(),
          DatabaseClientSettings(logger: logger, emulatorHost: refused),
        ),
        throwsA(
          isA<ArgumentError>()
              .having((ArgumentError e) => e.name, 'name', 'host')
              .having((ArgumentError e) => e.invalidValue, 'invalidValue', isNull)
              .having(
                (ArgumentError e) => '$e',
                'text',
                allOf(
                  isNot(contains(refused.substring(0, refused.lastIndexOf(':')))),
                  isNot(contains('secret')),
                ),
              ),
        ),
      );
    });
  }

  test('a production host: the message of the rule', () {
    final dart_app.FirebaseApp app = _app();
    expect(
      () => createClient(
        app,
        DatabaseClientSettings(logger: logger, emulatorHost: 'x.firebaseio.com:443'),
      ),
      throwsA(
        isA<ArgumentError>().having(
          (ArgumentError e) => e.message,
          'message',
          'Emulator address: a production host is not an emulator',
        ),
      ),
    );
  });
}
