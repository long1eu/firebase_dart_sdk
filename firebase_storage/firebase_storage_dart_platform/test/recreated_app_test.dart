// recreated_app_cases.dart on a core that keeps the firebase_app_dart apps, and
// the delete window of such a core.

import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart'
    show FirebasePlatform, defaultFirebaseAppName;
import 'package:flutter_test/flutter_test.dart';

import 'recreated_app_cases.dart';
import 'window_core.dart';

void main() {
  final WindowCore core = WindowCore();
  FirebasePlatform.instance = core;
  setUpCases(useDartCore: false);
  setUp(() => core.deletesDefault = false);
  commonCases();

  Future<FirebaseApp> recreate(FirebaseApp app) async {
    await app.delete();
    life++;
    return start(app.name);
  }

  test('the default app: delete fails and it goes on as it was', () async {
    final FirebaseApp app = await start(defaultFirebaseAppName);
    expect(await sent(app), 'n1');
    for (life = 2; life <= 3; life++) {
      await expectLater(app.delete(), throwsA(isA<FirebaseException>()));
      expect(await sentAgain(await start(defaultFirebaseAppName)), 'n1');
    }
    await listed(defaultFirebaseAppName)?.delete();
  });

  test('the default app on a core that deletes it: n#1 to n#3', () async {
    core.deletesDefault = true;
    FirebaseApp app = await start(defaultFirebaseAppName);
    // The test above may have left a client.
    life = 1;
    await listed(defaultFirebaseAppName)?.delete();
    expect(await sent(app), 'n1');
    app = await recreate(app);
    expect(await sent(app), 'n2');
    app = await recreate(app);
    expect(await sent(app), 'n3');
    await app.delete();
    await listed(defaultFirebaseAppName)?.delete();
  });

  test('the app Storage created goes with the FlutterFire app, and one that '
      'another package made meanwhile does not', () async {
    final FirebaseApp app = await start(newName());
    await sent(app);
    final dart_app.FirebaseApp created = listed(app.name)!;
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(app);
    expect(listed(app.name), isNull);
    final dart_app.FirebaseApp other = outside(app.name);
    window.release();
    await window.deleting;
    expect(listed(app.name), same(other));
    expect(identical(other, created), isFalse);
    await other.delete();
  });

  test('an app somebody else made in place of the one Storage created is '
      'not deleted', () async {
    final FirebaseApp app = await start(newName());
    await sent(app);
    await listed(app.name)!.delete();
    final dart_app.FirebaseApp theirs = outside(
      app.name,
      provider: LifeToken('theirs'),
    );
    expect(await sentAgain(app), 'theirs');
    await app.delete();
    expect(listed(app.name), same(theirs));
    expect(theirs.authProvider.uid, 'theirs');
    await theirs.delete();
  });

  for (final bool sameOwner in <bool>[true, false]) {
    test(
      'a found app that stays listed: n#1 to n#3, '
      '${sameOwner ? 'Storage filled the slots' : 'somebody replaced them'}',
      () async {
        final String name = newName();
        final dart_app.FirebaseApp found = outside(name);
        FirebaseApp app = await start(name);
        expect(await sent(app), 'n1');
        if (!sameOwner) {
          found.authProvider = LifeToken('theirs');
          found.appCheckProvider = LifeAppCheck('their-check');
        }
        await app.delete();
        expect(listed(name), same(found), reason: 'not deleted');
        if (sameOwner) {
          expect(found.authProvider, same(found), reason: 'taken back');
          expect(found.appCheckProvider, isNull);
        }
        for (life = 2; life <= 3; life++) {
          app = await start(name);
          expect(await sentAgain(app), sameOwner ? 'n$life' : 'theirs');
          expect(appChecks.last, sameOwner ? 'check-n$life' : 'their-check');
          await app.delete();
          expect(listed(name), same(found));
        }
        await found.delete();
      },
    );
  }

  test('a held upload of n#1 on a found app, whose slot another package '
      'filled for n#2, sends nothing', () async {
    final String name = newName();
    final dart_app.FirebaseApp found = outside(name);
    final FirebaseApp app = await start(name);
    await sent(app);
    final Future<Object?> Function() raw = storageOf(
      app,
    ).ref('a.txt').getMetadata;
    final Future<void> Function() rawClient = clientOf(app);
    await app.delete();
    found.authProvider = LifeToken('n2 of another package');
    life = 2;
    authorizations.clear();
    await expectLater(rawClient(), throwsA(anything));
    await expectLater(raw(), throwsA(anything));
    expect(authorizations, isEmpty);
    await start(name);
    await expectLater(rawClient(), throwsA(anything));
    expect(authorizations, isEmpty);
    await Firebase.app(name).delete();
    await found.delete();
  });

  test('a factory that throws on a found app takes back what the call '
      'installed', () async {
    final String name = newName();
    final dart_app.FirebaseApp found = outside(name);
    final FirebaseApp app = await start(name);
    factoryError = StateError('no auth yet');
    expect(await sent(app), 'not sent: StateError');
    expect(listed(name), same(found));
    expect(found.authProvider, same(found));
    expect(found.appCheckProvider, isNull);
    checkError = StateError('no App Check yet');
    expect(await sent(app), 'not sent: StateError');
    expect(found.authProvider, same(found));
    expect(await sent(app), 'n1');
    await app.delete();
    await found.delete();
  });

  test('a factory that throws later leaves the providers of the calls '
      'before it', () async {
    final String name = newName();
    final dart_app.FirebaseApp found = outside(name);
    final FirebaseApp app = await start(name);
    expect(await sent(app), 'n1');
    found.appCheckProvider = null;
    checkError = StateError('no App Check now');
    expect(await sent(app, bucket: 'other'), 'not sent: StateError');
    expect(await sentAgain(app), 'n1');
    await app.delete();
    expect(found.authProvider, same(found));
    await found.delete();
  });

  test('an app that took the place of the found one keeps a provider that '
      'Storage had on the first', () async {
    final String name = newName();
    final dart_app.FirebaseApp first = outside(name);
    final FirebaseApp app = await start(name);
    expect(await sent(app), 'n1');
    final dart_app.AuthTokenProvider shared = first.authProvider;
    await first.delete();
    final dart_app.FirebaseApp second = outside(name, provider: shared);
    expect(await sent(app), 'n1');
    await app.delete();
    expect(second.authProvider, same(shared));
    expect(second.appCheckProvider, isNull);
    await second.delete();
  });

  group('the delete window', () {
    test('used before: no-app and nothing created', () async {
      final FirebaseApp app = await start(newName());
      await sent(app);
      final ({Future<void> deleting, void Function() release}) window =
          await core.startDelete(app);
      authorizations.clear();
      asked.clear();
      expect(await sentAgain(app), 'not sent: no-app');
      expect(asked, isEmpty);
      expect(listed(app.name), isNull);
      expect(authorizations, isEmpty);
      window.release();
      await window.deleting;
      life = 2;
      expect(await sentAgain(await start(app.name)), 'n2');
    });

    test('first used in it: n#2 and n#3 ask the factory again, on the same '
        'app, which another package may use by then', () async {
      final FirebaseApp app = await start(newName());
      final ({Future<void> deleting, void Function() release}) window =
          await core.startDelete(app);
      expect(await sent(app), 'n1');
      final dart_app.FirebaseApp created = listed(app.name)!;
      final Future<void> Function() raw = clientOf(app);
      window.release();
      await window.deleting;
      authorizations.clear();
      await expectLater(raw(), throwsA(anything));
      expect(authorizations, isEmpty);
      life = 2;
      FirebaseApp next = await start(app.name);
      expect(await sentAgain(next), 'n2');
      expect(appChecks.last, 'check-n2');
      expect(listed(app.name), same(created), reason: 'not deleted');
      await expectLater(raw(), throwsA(anything));
      next = await recreate(next);
      expect(listed(app.name), isNull, reason: 'n#2 owned it');
      expect(await sent(next), 'n3');
      await next.delete();
    });

    test('first used in it, on a found app: n#2 asks the factory again, and '
        'a provider set since is kept', () async {
      for (final bool replaced in <bool>[false, true]) {
        life = 1;
        final FirebaseApp app = await start(newName());
        final dart_app.FirebaseApp found = outside(app.name);
        final ({Future<void> deleting, void Function() release}) window =
            await core.startDelete(app);
        expect(await sent(app), 'n1');
        window.release();
        await window.deleting;
        if (replaced) {
          found.authProvider = LifeToken('theirs');
        }
        life = 2;
        final FirebaseApp next = await start(app.name);
        expect(await sent(next), replaced ? 'theirs' : 'n2');
        await next.delete();
        expect(listed(app.name), same(found));
        await found.delete();
      }
    });

    test('a window app whose factory then throws is asked again', () async {
      final FirebaseApp app = await start(newName());
      final ({Future<void> deleting, void Function() release}) window =
          await core.startDelete(app);
      expect(await sent(app), 'n1');
      window.release();
      await window.deleting;
      life = 2;
      final FirebaseApp next = await start(app.name);
      factoryError = StateError('no auth yet');
      expect(await sent(next), 'not sent: StateError');
      expect(await sent(next), 'n2');
      await next.delete();
      expect(listed(app.name), isNull);
    });

    test('a delete that fails: no-app until one succeeds', () async {
      final FirebaseApp app = await start(newName());
      await sent(app);
      core.failNextDelete = true;
      await expectLater(app.delete(), throwsA(isA<FirebaseException>()));
      expect(await sentAgain(app), 'not sent: no-app');
      expect(await sent(await recreate(app)), 'n2');
    });

    test('a core that removes the app first (the web): no-app until the '
        'delete is over, then n#2', () async {
      core.removeFirst = true;
      addTearDown(() => core.removeFirst = false);
      final FirebaseApp app = await start(newName());
      await sent(app);
      final ({Future<void> deleting, void Function() release}) window =
          await core.startDelete(app);
      life = 2;
      final FirebaseApp next = await start(app.name);
      expect(await sent(next), 'not sent: no-app');
      window.release();
      await window.deleting;
      expect(await sent(next), 'n2');
    });
  });
}
