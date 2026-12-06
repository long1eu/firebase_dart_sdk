// Run by emulator_host_environment_test.dart with `flutter test`, in a process whose
// FIREBASE_STORAGE_EMULATOR_HOST the rule refuses: the first use of the instance throws an
// ArgumentError without the value, and nothing is sent. Its name keeps it out of a plain
// `flutter test`.
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:firebase_storage_dart/firebase_storage_dart.dart' as fs;
import 'package:firebase_storage_dart_platform/firebase_storage_dart_platform.dart';
import 'package:flutter_test/flutter_test.dart';

import '../harness.dart';

void main() {
  registerForTests();

  test('a refused FIREBASE_STORAGE_EMULATOR_HOST: no client, no request', () async {
    final String value = fs.FirebaseStorage.emulatorHostFromEnvironment!;
    tokens['app0'] = 'user-token';
    final FirebaseApp app = await newApp();
    final FirebaseStorage storage = FirebaseStorage.instanceFor(app: app);
    final Matcher refused = throwsA(
      isA<ArgumentError>()
          .having((ArgumentError e) => e.name, 'name', 'emulatorHost')
          .having((ArgumentError e) => e.invalidValue, 'invalidValue', isNull)
          .having((ArgumentError e) => '$e', 'text', isNot(contains(value))),
    );
    expect(() => FirebaseStorageDart.clientFor(app), refused);
    await expectLater(storage.ref('a').getMetadata(), refused);
    await expectLater(storage.ref('a').putString('x'), refused);
    expect(backend.requests, isEmpty);
  });
}
