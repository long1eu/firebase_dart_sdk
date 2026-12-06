// The port of FIRESTORE_EMULATOR_HOST is read as decimal digits only, 1 to 65535. No emulator is needed: nothing is
// sent.

import 'package:cloud_run_job/firestore_from_env.dart';
import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
import 'package:test/test.dart';

void main() {
  test('the ports 1 and 65535 are accepted', () async {
    for (final int port in <int>[1, 65535]) {
      final FirebaseFirestore db = firestoreFromEnvironment(
        environment: <String, String>{
          'FIRESTORE_EMULATOR_HOST': '127.0.0.1:$port',
        },
      );
      expect(db.settings.port, port);
      await db.terminate();
      await db.app.delete();
    }
  });

  for (final String port in <String>[
    '0x1F90',
    '+8080',
    ' 8080 ',
    '0',
    '99999',
    '',
  ]) {
    test('the port "$port" is refused', () {
      expect(
        () => firestoreFromEnvironment(
          environment: <String, String>{
            'FIRESTORE_EMULATOR_HOST': '127.0.0.1:$port',
          },
        ),
        throwsA(isA<ConfigurationError>()),
      );
    });
  }
}
