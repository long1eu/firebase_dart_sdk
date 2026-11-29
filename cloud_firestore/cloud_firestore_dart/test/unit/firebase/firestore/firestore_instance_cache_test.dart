import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/firestore_multi_db_component.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

import '../../../util/test_hygiene.dart';

FirebaseApp newApp(String name) => FirebaseApp.withOptions(
  const FirebaseOptions(apiKey: 'key', appId: 'appId', projectId: 'projectId'),
  dependencies: null,
  name: name,
);

void main() {
  checkTestsLeaveNothingBehind();

  test(
    'instanceFor returns the cached instance per app and database',
    () async {
      final FirebaseApp app = newApp('cacheTestApp');
      final FirebaseApp other = newApp('cacheTestOtherApp');
      addTearDown(() async {
        await app.delete();
        await other.delete();
      });

      final FirebaseFirestore first = FirebaseFirestore.instanceFor(app: app);
      expect(identical(FirebaseFirestore.instanceFor(app: app), first), isTrue);
      expect(first.app, same(app));

      // Repeated calls return the same instance.
      final List<FirebaseFirestore> both = <FirebaseFirestore>[
        FirebaseFirestore.instanceFor(app: other),
        FirebaseFirestore.instanceFor(app: other),
      ];
      expect(identical(both[0], both[1]), isTrue);
      expect(identical(both[0], first), isFalse);

      final FirebaseFirestore named = FirebaseFirestore.instanceFor(
        app: app,
        databaseId: 'db2',
      );
      expect(identical(named, first), isFalse);
      expect(
        identical(
          FirebaseFirestore.instanceFor(app: app, databaseId: 'db2'),
          named,
        ),
        isTrue,
      );
    },
  );

  test(
    'app and database names that join to the same text are different instances',
    () async {
      // 'a' + 'b/c' and 'a/b' + 'c': with a key of the two names joined by '/', the second call found the instance of
      // the first app under its key and terminated it.
      final FirebaseApp app = newApp('cacheTestJoin');
      final FirebaseApp other = newApp('cacheTestJoin/b');
      addTearDown(() async {
        await app.delete();
        await other.delete();
      });

      final FirebaseFirestore first = FirebaseFirestore.instanceFor(
        app: app,
        databaseId: 'b/c',
      );
      final FirebaseFirestore second = FirebaseFirestore.instanceFor(
        app: other,
        databaseId: 'c',
      );
      expect(identical(first, second), isFalse);
      expect(
        identical(
          FirebaseFirestore.instanceFor(app: app, databaseId: 'b/c'),
          first,
        ),
        isTrue,
      );
      expect(
        identical(
          FirebaseFirestore.instanceFor(app: other, databaseId: 'c'),
          second,
        ),
        isTrue,
      );
      expect(
        FirestoreMultiDbComponent.keyFor('cacheTestJoin', 'b/c'),
        isNot(FirestoreMultiDbComponent.keyFor('cacheTestJoin/b', 'c')),
      );
      // The length prefix cannot be imitated by a name either.
      expect(
        FirestoreMultiDbComponent.keyFor('1:a', 'b'),
        isNot(FirestoreMultiDbComponent.keyFor('a', 'b')),
      );
      expect(
        FirestoreMultiDbComponent.keyFor('a', '1:a/b'),
        isNot(FirestoreMultiDbComponent.keyFor('1:a', 'b')),
      );
      await first.terminate();
      await second.terminate();
    },
  );

  test('shutdown releases the instance', () async {
    final FirebaseApp app = newApp('cacheTestShutdownApp');
    addTearDown(app.delete);

    final FirebaseFirestore first = FirebaseFirestore.instanceFor(app: app);
    await first.terminate();
    final FirebaseFirestore second = FirebaseFirestore.instanceFor(app: app);
    expect(identical(second, first), isFalse);
    await second.terminate();
  });

  test('deleting the app shuts its instances down', () async {
    final FirebaseApp app = newApp('cacheTestDeleteApp');
    final FirebaseFirestore first = FirebaseFirestore.instanceFor(app: app);
    await app.delete();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(() => first.collection('a').get(), throwsA(anything));
  });
}
