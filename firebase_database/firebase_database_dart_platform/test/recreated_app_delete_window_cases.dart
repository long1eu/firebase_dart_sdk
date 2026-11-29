// Sequences around the delete itself, from the review of the other-options
// change (S1, S2, S3, S10 there): a use while FirebaseApp.delete() runs, the
// firebase_app_dart app deleted directly, an app created again with the
// earlier options after other ones. A client is written as in [hosts].

import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:firebase_database_dart/firebase_database_dart.dart' as fs;
import 'package:firebase_database_dart_platform/firebase_database_dart_platform.dart';
import 'package:flutter_test/flutter_test.dart';

import 'harness.dart';
import 'recreated_app_other_options_cases.dart';
import 'recreated_app_pinned_cases.dart';
import 'recreated_app_pinned_support.dart';

void _setUp(FirebaseDatabase database, BeforeDelete setting) =>
    setting == BeforeDelete.emulator
    ? emulator9000(database)
    : persistenceOff(database);

Future<String> _withSetting(
  BeforeDelete setting,
  Future<String> Function() body,
) => setting == BeforeDelete.persistenceOff
    ? withPersistenceFactory(body)
    : body();

/// S1 ([then] = [options]) and S2 ([then] = [otherKey]): the cached object,
/// set up with [setting], used; the delete started; the object used again
/// before the delete finished (the service dispose has dropped its client,
/// the core still has the app); the app created again with [then]; then
/// `clientFor(again)`, `instanceFor(app: again, databaseURL: url)` and with
/// `url/`, and the cached object. The use before the delete finished is
/// refused with no-app (see `dartAppFor`).
Future<String> useDuringDelete(
  String name,
  FirebaseOptions then,
  BeforeDelete setting,
) => _withSetting(setting, () async {
  final FirebaseApp app = await Firebase.initializeApp(
    name: name,
    options: options,
  );
  final FirebaseDatabase db = FirebaseDatabase.instanceFor(app: app);
  _setUp(db, setting);
  await db.goOnline();
  final Future<void> deleting = app.delete();
  final String window = await outcome(db.goOnline);
  await deleting;
  final FirebaseApp again = await Firebase.initializeApp(
    name: name,
    options: then,
  );
  final String viaClientFor = await outcome(
    () => FirebaseDatabaseDart.clientFor(again),
  );
  final String viaUrl = await outcome(
    () => FirebaseDatabase.instanceFor(
      app: again,
      databaseURL: databaseUrl,
    ).ref('a').set(1),
  );
  final String viaSlash = await outcome(
    () => FirebaseDatabase.instanceFor(
      app: again,
      databaseURL: '$databaseUrl/',
    ).ref('a').set(1),
  );
  final String cached = await outcome(db.goOnline);
  return 'during delete $window; clientFor(again) $viaClientFor; '
      'instanceFor(url) set $viaUrl; instanceFor(url/) set $viaSlash; '
      'cached goOnline $cached; ${hosts()}';
});

/// S10: the cached object set up with [setting] and used; the
/// firebase_app_dart app of the name deleted directly (the FlutterFire app
/// is kept); then `clientFor(app)`, `instanceFor(app:, databaseURL: url/)`
/// and the cached object.
Future<String> dartAppDeletedDirectly(String name, BeforeDelete setting) =>
    _withSetting(setting, () async {
      final FirebaseApp app = await Firebase.initializeApp(
        name: name,
        options: options,
      );
      final FirebaseDatabase db = FirebaseDatabase.instanceFor(app: app);
      _setUp(db, setting);
      await db.goOnline();
      for (final dart_app.FirebaseApp a in dart_app.Firebase.apps.toList()) {
        if (a.name == name) {
          await a.delete();
        }
      }
      final String viaClientFor = await outcome(
        () => FirebaseDatabaseDart.clientFor(app),
      );
      final String viaSlash = await outcome(
        () => FirebaseDatabase.instanceFor(
          app: app,
          databaseURL: '$databaseUrl/',
        ).ref('a').set(1),
      );
      final String cached = await outcome(db.goOnline);
      return 'clientFor(app) $viaClientFor; instanceFor(url/) set $viaSlash; '
          'cached goOnline $cached; ${hosts()}';
    });

/// S3: created with [options] (emulator on the cached object), again with
/// [otherKey], again with [options]: the uses on each.
Future<String> earlierOptionsAgain(String name) async {
  final Recreated r = await recreate(name, otherKey, beforeUse: emulator9000);
  final String onB = await outcome(r.database.goOnline);
  await r.again.delete();
  final FirebaseApp a3 = await Firebase.initializeApp(
    name: name,
    options: options,
  );
  final String onA = await outcome(r.database.goOnline);
  final String viaClientFor = await outcome(
    () => FirebaseDatabaseDart.clientFor(a3),
  );
  final String viaOld = await outcome(
    () => FirebaseDatabaseDart.clientFor(r.old),
  );
  return 'with other options ${onB == otherOptionsErrorOf(name) ? 'E' : onB}; '
      'with the earlier options again: cached $onA, clientFor(new) '
      '$viaClientFor, clientFor(old) $viaOld; ${hosts()}';
}

/// S11: this package's first use of the app (`clientFor`, which the cached
/// object's client is) made from [duringDelete], while the delete runs; the
/// cached object used after the delete; the app created again and its cached
/// object used; then the app created again deleted. The client made during the delete is reused and closed with the
/// app created again, and its `firebase_app_dart` app deleted with it.
Future<String> firstUseDuringDelete(String name) async {
  final FirebaseApp app = await Firebase.initializeApp(
    name: name,
    options: options,
  );
  final List<fs.FirebaseDatabase> window = <fs.FirebaseDatabase>[];
  String during = 'not reached';
  duringDelete = (String deleting) {
    if (deleting != name) {
      return;
    }
    try {
      window.add(FirebaseDatabaseDart.clientFor(app));
      during = 'ok';
    } on Object catch (e) {
      during = describe(e);
    }
  };
  try {
    await app.delete();
  } finally {
    duringDelete = null;
  }
  final String deleted = await outcome(
    FirebaseDatabase.instanceFor(app: app).goOnline,
  );
  final FirebaseApp again = await Firebase.initializeApp(
    name: name,
    options: options,
  );
  final String used = await outcome(
    FirebaseDatabase.instanceFor(app: again).goOnline,
  );
  final fs.FirebaseDatabase client = FirebaseDatabaseDart.clientFor(again);
  final bool reused = window.isNotEmpty && identical(window.single, client);
  await again.delete();
  final bool windowClosed = window.isEmpty || await isClosed(window.single);
  return 'during delete $during; after it $deleted; again goOnline $used; same client $reused; '
      'after again.delete: dart apps ${_dartAppsNamed(name)}, window client '
      'closed $windowClosed, client closed ${await isClosed(client)}; '
      '${hosts()}';
}

/// S12: the cached object used, the app deleted (no use while the delete
/// runs) and created again, the cached object used again, the app created
/// again deleted.
Future<String> plainRecreate(String name) async {
  final FirebaseApp app = await Firebase.initializeApp(
    name: name,
    options: options,
  );
  final FirebaseDatabase db = FirebaseDatabase.instanceFor(app: app);
  await db.goOnline();
  final fs.FirebaseDatabase first = FirebaseDatabaseDart.clientFor(app);
  await app.delete();
  final bool firstClosed = await isClosed(first);
  final FirebaseApp again = await Firebase.initializeApp(
    name: name,
    options: options,
  );
  final String used = await outcome(db.goOnline);
  final fs.FirebaseDatabase second = FirebaseDatabaseDart.clientFor(again);
  await again.delete();
  return 'first client closed $firstClosed; again goOnline $used; same '
      'client ${identical(first, second)}; after again.delete: dart apps '
      '${_dartAppsNamed(name)}, client closed ${await isClosed(second)}; '
      '${hosts()}';
}

int _dartAppsNamed(String name) => dart_app.Firebase.apps
    .where((dart_app.FirebaseApp candidate) => candidate.name == name)
    .length;

/// The tests of this file. The outcomes are the same on every core: while
/// the delete runs, `dartAppFor` refuses with `firebase_core`'s no-app, so no
/// client is made in that time, on a core that deletes the
/// firebase_app_dart app with the FlutterFire app (the Dart core) and on
/// those that do not (the native-like and web-like cores).
///
/// [windowReached] is false on the Dart core, which removes the app before
/// [duringDelete] could run (it has no such hook): no use comes while the
/// delete runs there.
void defineDeleteWindowTests({bool windowReached = true}) {
  const String emu = 'null|localhost:9000|memory';
  const String mem = 'null|null|memory';
  String clients(BeforeDelete s, int n) =>
      '[${List<String>.filled(n, s == BeforeDelete.emulator ? emu : mem).join(', ')}]';

  group('a use during the delete', () {
    for (final BeforeDelete s in BeforeDelete.values) {
      test('S1 same options, ${s.name}: no-app during the delete; every later '
          'path works, every client keeps the setting', () async {
        expect(
          await useDuringDelete('s1-${s.name}', options, s),
          'during delete core/no-app; clientFor(again) ok; instanceFor(url) '
          'set pending; instanceFor(url/) set pending; cached goOnline ok; '
          '${clients(s, 2)}',
        );
      });

      test('S2 other options, ${s.name}: no-app during the delete; the new '
          'paths throw, and so does the cached object', () async {
        final String name = 's2-${s.name}';
        final String got = await useDuringDelete(name, otherKey, s);
        expect(
          got.replaceAll(
            RegExp(
              'StateError: The Firebase app "$name" was deleted and created[^;]*',
            ),
            'E',
          ),
          'during delete core/no-app; clientFor(again) E; instanceFor(url) '
          'set E; instanceFor(url/) set E; cached goOnline E; '
          '${clients(s, 1)}',
        );
      });
    }
  });

  group('the firebase_app_dart app deleted directly', () {
    for (final BeforeDelete s in BeforeDelete.values) {
      test('S10 ${s.name}: one new client, with the setting', () async {
        expect(
          await dartAppDeletedDirectly('s10-${s.name}', s),
          'clientFor(app) ok; instanceFor(url/) set pending; cached goOnline '
          'ok; ${clients(s, 2)}',
        );
      });
    }
  });

  test('S3 created again with the earlier options after other ones: the name '
      'works again', () async {
    expect(
      await earlierOptionsAgain('s3'),
      'with other options E; with the earlier options again: cached ok, '
      'clientFor(new) ok, clientFor(old) ok; [$emu, $emu]',
    );
  });

  group('the first use while the delete runs', () {
    test('S11 the client made then is reused by the app created again and '
        'closed with it, and its firebase_app_dart app deleted', () async {
      final String during = windowReached ? 'ok' : 'not reached';
      expect(
        await firstUseDuringDelete('w1'),
        'during delete $during; after it core/no-app; again goOnline ok; '
        'same client '
        '$windowReached; after again.delete: dart apps 0, window client '
        'closed true, client closed true; [$mem]',
      );
    });

    test('S12 without a use then, the app created again gets a new client, '
        'closed with it', () async {
      expect(
        await plainRecreate('w2'),
        'first client closed true; again goOnline ok; same client false; '
        'after again.delete: dart apps 0, client closed true; [$mem, $mem]',
      );
    });
  });

  group('one app name in two tests of one process', () {
    test(
      'the first test uses a database of the name and deletes the app',
      () async {
        final FirebaseApp app = await Firebase.initializeApp(
          name: 'suite',
          options: options,
        );
        await FirebaseDatabase.instanceFor(app: app).goOnline();
        await app.delete();
      },
    );

    test('a later test creates the name with other options: clientFor throws, '
        'no client', () async {
      final FirebaseApp app = await Firebase.initializeApp(
        name: 'suite',
        options: otherKey,
      );
      expect(() => FirebaseDatabaseDart.clientFor(app), throwsStateError);
      expect(hosts(), isEmpty);
    });
  });
}
