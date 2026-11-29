// databaseFromConfiguration: the emulator host must be exactly host:port.
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_database_dart/firebase_database_dart.dart';
import 'package:rtdb_presence_worker/database_from_env.dart';
import 'package:test/test.dart';

void main() {
  // A refused configuration creates no app; an accepted one creates the default app.
  tearDown(() async {
    for (final FirebaseApp app in Firebase.apps) {
      await app.delete();
    }
  });

  test('host:port selects the emulator at that host and port', () async {
    final FirebaseDatabase db = databaseFromConfiguration(
      emulatorHost: '127.0.0.1:9000',
      environment: const <String, String>{},
    );
    expect(db.databaseUrl.toString(), startsWith('http://127.0.0.1:9000'));
    await db.close();
  });

  test('a bracketed IPv6 host:port selects that host', () async {
    final FirebaseDatabase db = databaseFromConfiguration(
      emulatorHost: '[::1]:9000',
      environment: const <String, String>{},
    );
    expect(db.databaseUrl.host, '::1');
    expect(db.databaseUrl.port, 9000);
    await db.close();
  });

  for (final String bad in <String>[
    'localhost',
    'user@localhost:9000',
    'localhost:9000/x',
    'localhost:9000?ns=a',
    'localhost:9000#a',
  ]) {
    test('refuses "$bad"', () {
      expect(
        () => databaseFromConfiguration(
          emulatorHost: bad,
          environment: const <String, String>{},
        ),
        throwsA(isA<ConfigurationError>()),
      );
    });
  }
}
