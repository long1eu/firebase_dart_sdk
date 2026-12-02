// What `dartAppFor` gives a FlutterFire app created again after an app, a
// provider or a client was made while the delete of an earlier app of the
// name ran (docs: design note "wrong user after a delete-window use",
// 2026-11-29). "n#k" is the k-th FlutterFire app of one name. The rule: a
// firebase_app_dart app, its providers and the clients on it serve only the
// FlutterFire app they were made for. The Firestore, Storage, Realtime
// Database, Remote Config and Analytics platform packages have the same
// cases. This package installs the token provider of `tokenProviderFor` as a
// `TokenOnChangeProvider` around it: the cases check the installed provider
// with `installed`.

import 'dart:async';

import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:firebase_database_dart_platform/src/app.dart';
import 'package:flutter_test/flutter_test.dart';

// The copy of dartAppFor of another platform package of this repository, as a
// library of its own: its service type is another one than this package's.
// ignore: avoid_relative_lib_imports
import '../../../cloud_firestore/cloud_firestore_dart_platform/lib/src/app.dart'
    as other;

import 'window_core.dart';

const FirebaseOptions _options = FirebaseOptions(
  apiKey: 'test-api-key',
  appId: '1:1:web:1',
  messagingSenderId: '1',
  projectId: 'demo-unit',
);

class _Provider implements dart_app.AuthTokenProvider {
  _Provider(this.uid);

  @override
  final String uid;

  @override
  Future<dart_app.GetTokenResult> getAccessToken({
    required bool forceRefresh,
  }) async => dart_app.GetTokenResult('token-of-$uid');

  @override
  Stream<dart_app.AuthTokenChange> get onTokenChanged =>
      const Stream<dart_app.AuthTokenChange>.empty();
}

class _AppCheck implements dart_app.AppCheckTokenProvider {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  // The providers this package's factory made, and those of the other
  // package's factory.
  final List<_Provider> made = <_Provider>[];
  final List<_Provider> madeByOther = <_Provider>[];
  final List<_AppCheck> madeAppCheck = <_AppCheck>[];

  dart_app.FirebaseApp appFor(FirebaseApp app) => dartAppFor(
    app,
    tokenProviderFor: (FirebaseApp app) {
      final _Provider provider = _Provider('${app.name}#${made.length}');
      made.add(provider);
      return provider;
    },
    appCheckProviderFor: (FirebaseApp app) {
      final _AppCheck provider = _AppCheck();
      madeAppCheck.add(provider);
      return provider;
    },
  );

  dart_app.FirebaseApp otherAppFor(FirebaseApp app, {bool providers = true}) =>
      other.dartAppFor(
        app,
        tokenProviderFor: providers
            ? (FirebaseApp app) {
                final _Provider provider = _Provider(
                  'other-${app.name}#${madeByOther.length}',
                );
                madeByOther.add(provider);
                return provider;
              }
            : null,
      );

  // The token provider of tokenProviderFor, as this package installs it.
  Matcher installed(_Provider? provider) => isA<TokenOnChangeProvider>().having(
    (TokenOnChangeProvider p) => p.provider,
    'provider',
    same(provider),
  );

  dart_app.FirebaseApp? dartAppNamed(String name) => dart_app.Firebase.apps
      .where((dart_app.FirebaseApp candidate) => candidate.name == name)
      .firstOrNull;

  Future<FirebaseApp> create(String name) =>
      Firebase.initializeApp(name: name, options: _options);

  final WindowCore core = WindowCore();
  setUpAll(() {
    FirebasePlatform.instance = core;
  });

  setUp(() {
    made.clear();
    madeByOther.clear();
    madeAppCheck.clear();
    core
      ..holdDelete = null
      ..failNextDelete = false
      ..removeFirst = false;
  });

  tearDown(() async {
    for (final FirebaseApp app in Firebase.apps.toList()) {
      await app.delete();
    }
    for (final dart_app.FirebaseApp app in dart_app.Firebase.apps.toList()) {
      await app.delete();
    }
  });

  /// Makes this package's first call for the app named [name] while the
  /// delete of n#1 runs, and returns what the call returned, after the delete.
  Future<dart_app.FirebaseApp> firstCallInWindow(
    String name, {
    dart_app.FirebaseApp Function(FirebaseApp app)? call,
  }) async {
    final FirebaseApp app = await create(name);
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(app);
    final dart_app.FirebaseApp result = (call ?? appFor)(app);
    window.release();
    await window.deleting;
    return result;
  }

  group('an app this package made while the delete of n#1 ran', () {
    test('is not handed to n#2: it is deleted, and n#2 gets a new app with '
        'providers the factories made for n#2', () async {
      final dart_app.FirebaseApp orphan = await firstCallInWindow('made');
      expect(dartAppNamed('made'), same(orphan), reason: 'nothing deleted it');
      expect(made, hasLength(1));

      final FirebaseApp second = await create('made');
      final dart_app.FirebaseApp fresh = appFor(second);

      expect(fresh, isNot(same(orphan)), reason: 'the app of n#1 is reused');
      expect(dartAppNamed('made'), same(fresh));
      expect(made, hasLength(2), reason: 'the token factory is asked for n#2');
      expect(fresh.authProvider, installed(made.last));
      expect(madeAppCheck, hasLength(2), reason: 'the App Check factory too');
      expect(fresh.appCheckProvider, same(madeAppCheck.last));
    });

    test('is not handed to n#3 when this package was not used in n#2 '
        '(the provider of n#1 has seen the user of n#2 by then)', () async {
      final dart_app.FirebaseApp orphan = await firstCallInWindow('skipped');
      final FirebaseApp second = await create('skipped');
      await second.delete();

      final FirebaseApp third = await create('skipped');
      final dart_app.FirebaseApp fresh = appFor(third);

      expect(fresh, isNot(same(orphan)), reason: 'the app of n#1 is reused');
      expect(fresh.authProvider, installed(made.last));
      expect(made, hasLength(2), reason: 'the token factory is asked for n#3');
      expect(fresh.appCheckProvider, same(madeAppCheck.last));
      expect(madeAppCheck, hasLength(2));
    });

    test('a use in the window of n#2 too: n#3 gets neither the app of n#1 nor '
        'that of n#2', () async {
      final dart_app.FirebaseApp first = await firstCallInWindow('twice');
      final dart_app.FirebaseApp second = await firstCallInWindow('twice');
      expect(second, isNot(same(first)), reason: 'the app of n#1 is reused');

      final FirebaseApp third = await create('twice');
      final dart_app.FirebaseApp fresh = appFor(third);
      expect(fresh, isNot(same(first)));
      expect(fresh, isNot(same(second)));
      expect(fresh.authProvider, installed(made.last));
      expect(made, hasLength(3));
    });
  });

  group('a token factory that answers by app name, as firebase_auth does', () {
    test('the app made in the window of n#1 is not handed to n#2, although '
        'the factory returns the same provider for n#2', () async {
      final Map<String, _Provider> byName = <String, _Provider>{};
      final List<FirebaseApp> askedFor = <FirebaseApp>[];
      dart_app.FirebaseApp call(FirebaseApp app) => dartAppFor(
        app,
        tokenProviderFor: (FirebaseApp app) {
          askedFor.add(app);
          return byName.putIfAbsent(app.name, () => _Provider(app.name));
        },
      );
      final dart_app.FirebaseApp orphan = await firstCallInWindow(
        'by-name',
        call: call,
      );

      final FirebaseApp second = await create('by-name');
      final dart_app.FirebaseApp fresh = call(second);

      expect(fresh, isNot(same(orphan)), reason: 'the app of n#1 is reused');
      expect(askedFor, hasLength(2), reason: 'the factory is asked for n#2');
      expect(fresh.authProvider, installed(byName['by-name']));
      expect(dartAppNamed('by-name'), same(fresh));
    });
  });

  group('a core that removes the app at the start of its delete (the web)', () {
    test('n#2 is created and used while the delete of n#1 has not finished: '
        'the app made for it then is not handed to n#3', () async {
      core.removeFirst = true;
      final FirebaseApp first = await create('web-order');
      final ({Future<void> deleting, void Function() release}) window =
          await core.startDelete(first);
      // A new app of the core, although FirebaseApp.delete of n#1 still runs:
      // what this package registers for it now is forgotten at the end of
      // that delete.
      final FirebaseApp second = await create('web-order');
      final dart_app.FirebaseApp forSecond = appFor(second);
      window.release();
      await window.deleting;
      expect(Firebase.app('web-order'), second, reason: 'n#2 lives on');
      await second.delete();

      final FirebaseApp third = await create('web-order');
      final dart_app.FirebaseApp fresh = appFor(third);

      expect(fresh, isNot(same(forSecond)), reason: 'the app of n#2 is reused');
      expect(fresh.authProvider, installed(made.last));
      expect(made, hasLength(2), reason: 'the token factory is asked for n#3');
    });
  });

  group('a slow delete', () {
    test('every use in the window gets the app and the provider of the first '
        'one; an app initialised before the delete has finished is n#1; n#2 '
        'gets its own', () async {
      final FirebaseApp app = await create('slow');
      final ({Future<void> deleting, void Function() release}) window =
          await core.startDelete(app);
      final dart_app.FirebaseApp inWindow = appFor(app);
      for (int turn = 0; turn < 3; turn++) {
        await Future<void>.delayed(Duration.zero);
        expect(appFor(app), same(inWindow));
        expect(inWindow.authProvider, installed(made.single));
      }
      // Asked for before the delete has finished: firebase_core answers with
      // n#1, which is gone a moment later.
      final FirebaseApp early = await create('slow');
      expect(appFor(early), same(inWindow));
      window.release();
      await window.deleting;
      expect(
        () => appFor(early),
        throwsA(
          isA<FirebaseException>().having(
            (FirebaseException e) => e.code,
            'code',
            'no-app',
          ),
        ),
      );
      expect(made, hasLength(1));

      final FirebaseApp second = await create('slow');
      final dart_app.FirebaseApp fresh = appFor(second);
      expect(fresh, isNot(same(inWindow)), reason: 'the app of n#1 is reused');
      expect(fresh.authProvider, installed(made.last));
      expect(made, hasLength(2));
    });
  });

  group('an app set up from outside (FirebaseApp.withOptions)', () {
    test('found in the window of n#1: it is kept for n#3, but the providers '
        'this package installed then are made again for n#3', () async {
      final dart_app.FirebaseApp outside = dart_app.FirebaseApp.withOptions(
        dartOptionsOf(_options),
        name: 'finder',
      );
      expect(await firstCallInWindow('finder'), same(outside));
      expect(outside.authProvider, installed(made.single));
      final FirebaseApp second = await create('finder');
      await second.delete();

      final FirebaseApp third = await create('finder');
      expect(appFor(third), same(outside), reason: 'not this package\'s app');
      expect(made, hasLength(2), reason: 'the token factory is asked for n#3');
      expect(outside.authProvider, installed(made.last));
      expect(madeAppCheck, hasLength(2));
      expect(outside.appCheckProvider, same(madeAppCheck.last));
    });

    test('found by n#1: the providers this package installed are taken back '
        'when n#1 is deleted', () async {
      final dart_app.FirebaseApp outside = dart_app.FirebaseApp.withOptions(
        dartOptionsOf(_options),
        name: 'taken-back',
      );
      final FirebaseApp app = await create('taken-back');
      expect(appFor(app), same(outside));
      expect(outside.authProvider, installed(made.single));
      expect(outside.appCheckProvider, same(madeAppCheck.single));

      await app.delete();

      expect(dartAppNamed('taken-back'), same(outside), reason: 'kept');
      expect(
        outside.authProvider,
        same(outside),
        reason: 'the provider of n#1 is still installed',
      );
      expect(outside.appCheckProvider, isNull);
    });

    test('found by n#1: a provider that somebody else installed since is not '
        'taken back', () async {
      final dart_app.FirebaseApp outside = dart_app.FirebaseApp.withOptions(
        dartOptionsOf(_options),
        name: 'replaced',
      );
      final FirebaseApp app = await create('replaced');
      appFor(app);
      final _Provider own = _Provider('own');
      outside.authProvider = own;

      await app.delete();

      expect(outside.authProvider, same(own));
    });
  });

  group('an app set up before the delete, without providers, that this '
      'package first uses while the delete of n#1 runs (reachable: this '
      'package has no service then, so nothing refuses the call, and it '
      'installs providers minted for the app being deleted)', () {
    Future<dart_app.FirebaseApp> installedInWindow(String name) async {
      final dart_app.FirebaseApp outside = dart_app.FirebaseApp.withOptions(
        dartOptionsOf(_options),
        name: name,
      );
      expect(outside.authProvider, same(outside), reason: 'an empty slot');
      expect(outside.appCheckProvider, isNull);
      expect(await firstCallInWindow(name), same(outside));
      expect(outside.authProvider, installed(made.single));
      expect(outside.appCheckProvider, same(madeAppCheck.single));
      return outside;
    }

    test('the first call of this package for n#2 leaves no provider of n#1 '
        'in the slots: they hold the providers made for n#2', () async {
      final dart_app.FirebaseApp outside = await installedInWindow('before');
      final dart_app.AuthTokenProvider ofFirst = outside.authProvider;
      final dart_app.AppCheckTokenProvider ofFirstAppCheck =
          madeAppCheck.single;

      final FirebaseApp second = await create('before');
      expect(appFor(second), same(outside), reason: 'not this package\'s app');

      expect(outside.authProvider, isNot(same(ofFirst)));
      expect(outside.appCheckProvider, isNot(same(ofFirstAppCheck)));
      expect(outside.authProvider, installed(made.last));
      expect(outside.appCheckProvider, same(madeAppCheck.last));
      expect(made, hasLength(2));
    });

    test('another package that reaches n#2 first does not take the '
        'provider of n#1 for one that the app was set up with: the slot is '
        'empty or holds a provider made for n#2', () async {
      final dart_app.FirebaseApp outside = await installedInWindow(
        'before-other',
      );
      final dart_app.AuthTokenProvider ofFirst = outside.authProvider;
      final dart_app.AppCheckTokenProvider ofFirstAppCheck =
          madeAppCheck.single;

      final FirebaseApp second = await create('before-other');
      expect(otherAppFor(second), same(outside));

      expect(
        outside.authProvider,
        isNot(same(ofFirst)),
        reason: 'the provider minted in the window of n#1 serves n#2',
      );
      expect(
        outside.authProvider,
        anyOf(same(outside), same(madeByOther.lastOrNull)),
      );
      expect(outside.appCheckProvider, isNot(same(ofFirstAppCheck)));
    });
  });

  group('an app set up from outside, found by n#1 in a normal use', () {
    test('n#3 gets it with providers made for n#3, and they are taken back '
        'when n#3 is deleted', () async {
      final dart_app.FirebaseApp outside = dart_app.FirebaseApp.withOptions(
        dartOptionsOf(_options),
        name: 'again',
      );
      final FirebaseApp first = await create('again');
      appFor(first);
      await first.delete();
      final FirebaseApp second = await create('again');
      await second.delete();

      final FirebaseApp third = await create('again');
      expect(appFor(third), same(outside));
      expect(made, hasLength(2), reason: 'the token factory is asked for n#3');
      expect(outside.authProvider, installed(made.last));
      expect(outside.appCheckProvider, same(madeAppCheck.last));

      await third.delete();
      expect(
        outside.authProvider,
        same(outside),
        reason: 'n#3: not taken back',
      );
      expect(outside.appCheckProvider, isNull);
    });

    test('the providers are taken back from the app that was found, not from '
        'the app of that name', () async {
      final dart_app.FirebaseApp outside = dart_app.FirebaseApp.withOptions(
        dartOptionsOf(_options),
        name: 'renewed',
      );
      final FirebaseApp app = await create('renewed');
      appFor(app);
      final dart_app.AuthTokenProvider ofFirst = outside.authProvider;
      expect(ofFirst, installed(made.single));
      // Whoever set the app up deletes it and sets up another one, which
      // happens to get the same provider object.
      await outside.delete();
      final dart_app.FirebaseApp renewed = dart_app.FirebaseApp.withOptions(
        dartOptionsOf(_options),
        name: 'renewed',
      )..authProvider = ofFirst;

      await app.delete();

      expect(
        outside.authProvider,
        same(outside),
        reason: 'the app that was found keeps the provider of n#1',
      );
      expect(renewed.authProvider, same(ofFirst), reason: 'not this one');
      expect(dartAppNamed('renewed'), same(renewed));
    });

    test('a delete of n#1 that fails takes the providers back all the same, '
        'and the app stays without them', () async {
      final dart_app.FirebaseApp outside = dart_app.FirebaseApp.withOptions(
        dartOptionsOf(_options),
        name: 'fails',
      );
      final FirebaseApp app = await create('fails');
      appFor(app);
      core.failNextDelete = true;

      await expectLater(app.delete(), throwsA(isA<FirebaseException>()));

      expect(Firebase.app('fails'), app, reason: 'the app was not deleted');
      expect(
        outside.authProvider,
        same(outside),
        reason: 'the provider of n#1 is still installed',
      );
      expect(outside.appCheckProvider, isNull);
      // firebase_core has disposed the services of the app: nothing is
      // installed again until a delete succeeds.
      expect(
        () => appFor(app),
        throwsA(
          isA<FirebaseException>().having(
            (FirebaseException e) => e.code,
            'code',
            'no-app',
          ),
        ),
      );
      expect(made, hasLength(1));
      expect(outside.authProvider, same(outside));
    });
  });

  group('a factory that throws', () {
    for (final bool appCheck in <bool>[false, true]) {
      test('the ${appCheck ? 'App Check' : 'token'} factory: no '
          'firebase_app_dart app is left behind, the next call asks the '
          'factories again, and its app is deleted with the FlutterFire '
          'app', () async {
        final FirebaseApp app = await create('throws-$appCheck');
        expect(
          () => dartAppFor(
            app,
            tokenProviderFor: (FirebaseApp app) =>
                appCheck ? _Provider('before') : throw StateError('factory'),
            appCheckProviderFor: (FirebaseApp app) =>
                throw StateError('factory'),
          ),
          throwsA(
            isA<StateError>().having(
              (StateError e) => e.message,
              'message',
              'factory',
            ),
          ),
        );
        expect(
          dartAppNamed('throws-$appCheck'),
          isNull,
          reason: 'the app created before the factory threw is still listed',
        );

        final dart_app.FirebaseApp fresh = appFor(app);
        expect(fresh.authProvider, installed(made.single));
        await app.delete();
        expect(
          dartAppNamed('throws-$appCheck'),
          isNull,
          reason: 'the app is taken for one that somebody else set up',
        );

        final FirebaseApp second = await create('throws-$appCheck');
        final dart_app.FirebaseApp again = appFor(second);
        expect(again, isNot(same(fresh)));
        expect(again.authProvider, installed(made.last));
        expect(made, hasLength(2));
      });
    }
  });

  group('an app another package made while the delete of n#1 ran', () {
    test('found by this package in n#2, before the other package is used '
        'again: it is not used', () async {
      final dart_app.FirebaseApp orphan = await firstCallInWindow(
        'other-first',
        call: otherAppFor,
      );
      expect(orphan.authProvider, same(madeByOther.single));

      final FirebaseApp second = await create('other-first');
      final dart_app.FirebaseApp mine = appFor(second);

      expect(mine, isNot(same(orphan)), reason: 'the app of n#1 is used');
      expect(orphan.authProvider, same(madeByOther.single));
      expect(mine.authProvider, installed(made.single));
      expect(dartAppNamed('other-first'), same(mine));
    });

    test('found by this package in n#3: it is not used', () async {
      final dart_app.FirebaseApp orphan = await firstCallInWindow(
        'other-third',
        call: otherAppFor,
      );
      final FirebaseApp second = await create('other-third');
      await second.delete();

      final FirebaseApp third = await create('other-third');
      final dart_app.FirebaseApp mine = appFor(third);

      expect(mine, isNot(same(orphan)), reason: 'the app of n#1 is used');
      expect(mine.authProvider, installed(made.single));
    });

    test('made without providers and given the provider of n#2 by this '
        'package: n#3 gets neither that app nor that provider', () async {
      final dart_app.FirebaseApp orphan = await firstCallInWindow(
        'no-providers',
        call: (FirebaseApp app) => otherAppFor(app, providers: false),
      );
      expect(orphan.authProvider, same(orphan), reason: 'no provider');

      final FirebaseApp second = await create('no-providers');
      final dart_app.FirebaseApp forSecond = appFor(second);
      final dart_app.AuthTokenProvider ofSecond = forSecond.authProvider;
      await second.delete();

      final FirebaseApp third = await create('no-providers');
      final dart_app.FirebaseApp forThird = appFor(third);

      expect(forSecond, isNot(same(orphan)), reason: 'the app of n#1 is used');
      expect(forThird, isNot(same(orphan)));
      expect(forThird.authProvider, isNot(same(ofSecond)));
      expect(forThird.authProvider, installed(made.last));
      expect(made, hasLength(2));
    });

    test('in the same window the two packages share the app', () async {
      final FirebaseApp app = await create('shared-window');
      final ({Future<void> deleting, void Function() release}) window =
          await core.startDelete(app);
      final dart_app.FirebaseApp theirs = otherAppFor(app);
      expect(appFor(app), same(theirs));
      expect(theirs.authProvider, same(madeByOther.single));
      window.release();
      await window.deleting;
    });
  });
}
