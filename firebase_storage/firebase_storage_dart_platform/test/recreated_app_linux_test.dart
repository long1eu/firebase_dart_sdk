// recreated_app_cases.dart on the Dart core of Linux.

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart'
    show FirebasePlatform, defaultFirebaseAppName;
import 'package:firebase_storage_dart_platform/src/core.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'recreated_app_cases.dart';

void main() {
  setUpCases(useDartCore: true);
  setUp(() => expect(FirebasePlatform.instance, isA<LinuxFirebaseCore>()));
  commonCases();

  test('the factory gets the app as it is now, not the one the '
      'FirebaseStorage was made for', () async {
    final FirebaseApp app = await start(newName());
    expect(await sent(app), 'n1');
    final FirebaseStorage storage = storageOf(app);
    await app.delete();
    final FirebaseApp next = await start(app.name);
    await next.setAutomaticDataCollectionEnabled(false);
    asked.clear();
    await storage.ref('a.txt').getMetadata();
    expect(asked.single.isAutomaticDataCollectionEnabled, isFalse);
    await next.delete();
  });

  test('the default app: delete fails and it goes on as it was', () async {
    final FirebaseApp app = await start(defaultFirebaseAppName);
    expect(await sent(app), 'n1');
    for (life = 2; life <= 3; life++) {
      await expectLater(app.delete(), throwsA(isA<FirebaseException>()));
      expect(await sentAgain(await start(defaultFirebaseAppName)), 'n1');
    }
  });
}
