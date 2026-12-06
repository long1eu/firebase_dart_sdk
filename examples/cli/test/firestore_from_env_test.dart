// firestoreFromEnvironment: FIRESTORE_EMULATOR_HOST must be host:port of an emulator, and the error does not
// repeat its value. No emulator is needed: nothing is sent.

import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:cli/firestore_from_env.dart';
import 'package:test/test.dart';

void main() {
  // A refused configuration creates no app; an accepted one creates the default app.
  tearDown(() async {
    for (final FirebaseApp app in Firebase.apps) {
      await app.delete();
    }
  });

  test('host:port selects the emulator at that host and port', () async {
    for (final (String value, String host) in <(String, String)>[
      ('127.0.0.1:8080', '127.0.0.1'),
      ('LOCALHOST:8080', 'localhost'),
      ('[::1]:8080', '::1'),
      ('::1:8080', '::1'),
    ]) {
      final FirebaseFirestore db = firestoreFromEnvironment(
        environment: <String, String>{'FIRESTORE_EMULATOR_HOST': value},
      );
      expect(db.settings.host, host, reason: value);
      expect(db.settings.port, 8080, reason: value);
      expect(db.settings.sslEnabled, isFalse, reason: value);
      await db.terminate();
      await db.app.delete();
    }
  });

  for (final String bad in <String>[
    'localhost',
    'localhost:port',
    'localhost:0',
    'localhost:65536',
    'user:pw-secret@localhost:8080',
    'nam5-firestore.googleapis.com:443',
    'firestore.googleapis.com:443',
    'firestore_emulator:8080',
    'my-secret-value',
  ]) {
    test('"$bad" is refused, the error does not repeat it, and no app is '
        'left', () {
      try {
        firestoreFromEnvironment(
          environment: <String, String>{'FIRESTORE_EMULATOR_HOST': bad},
        );
        fail('accepted');
      } on ConfigurationError catch (e) {
        expect(e.toString(), isNot(contains(bad)));
        expect(e.toString(), isNot(contains(bad.split(':').first)));
        expect(e.toString(), contains('FIRESTORE_EMULATOR_HOST'));
      }
      expect(Firebase.apps, isEmpty);
    });
  }
}
