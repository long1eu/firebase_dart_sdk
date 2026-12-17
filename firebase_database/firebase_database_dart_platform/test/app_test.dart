// The firebase_app_dart app that `dartAppFor` gives a FlutterFire app, with a
// `firebase_core` implementation that knows nothing of firebase_app_dart (as
// on Android, iOS, macOS, Windows and the web; the DartFirebaseCore of Linux
// deletes the firebase_app_dart app itself). The Firestore, Storage, Remote
// Config and Analytics platform packages have the same cases, so that their
// copies of `dartAppFor` stay the same code. This package installs the token
// provider of `tokenProviderFor` as a `TokenOnChangeProvider` around it: the
// cases check the installed provider with `installed`.

import 'dart:async';

import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:firebase_database_dart_platform/src/app.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_test/flutter_test.dart';

const FirebaseOptions _options = FirebaseOptions(
  apiKey: 'test-api-key',
  appId: '1:1:web:1',
  messagingSenderId: '1',
  projectId: 'demo-unit',
);

const FirebaseOptions _otherOptions = FirebaseOptions(
  apiKey: 'test-api-key',
  appId: '1:1:web:2',
  messagingSenderId: '1',
  projectId: 'demo-unit',
);

/// Keeps the apps in memory, like the method channel implementation with its
/// native side left out: deleting an app only removes it from the list, and
/// the default app cannot be deleted, except on the web.
class _PlainCore extends FirebasePlatform {
  final Map<String, _PlainApp> _apps = <String, _PlainApp>{};

  /// While set, a delete waits for it before it removes the app, as a native
  /// delete takes its time: `FirebaseApp.delete` has disposed the services of
  /// the app by then, and `Firebase.app` still returns the app.
  Completer<void>? holdDelete;

  /// The next delete fails, after the services of the app were disposed.
  bool failNextDelete = false;

  @override
  List<FirebaseAppPlatform> get apps => _apps.values.toList();

  @override
  Future<FirebaseAppPlatform> initializeApp({
    String? name,
    FirebaseOptions? options,
  }) async {
    final String appName = name ?? defaultFirebaseAppName;
    return _apps[appName] ??= _PlainApp(this, appName, options!);
  }

  @override
  FirebaseAppPlatform app([String name = defaultFirebaseAppName]) =>
      _apps[name] ?? (throw noAppExists(name));
}

class _PlainApp extends FirebaseAppPlatform {
  _PlainApp(this._core, super.name, super.options);

  final _PlainCore _core;

  @override
  Future<void> delete() async {
    if (name == defaultFirebaseAppName && !kIsWeb) {
      throw noDefaultAppDelete();
    }
    // Slower than a microtask, before and after the hold, as a platform
    // channel: a hook that marks its service only after an await of its own
    // is seen in the window.
    await Future<void>.delayed(Duration.zero);
    await _core.holdDelete?.future;
    await Future<void>.delayed(Duration.zero);
    if (_core.failNextDelete) {
      _core.failNextDelete = false;
      throw FirebaseException(plugin: 'core', code: 'unknown');
    }
    _core._apps.remove(name);
  }
}

class _Provider implements dart_app.AuthTokenProvider {
  _Provider(this.uid);

  @override
  final String uid;

  @override
  Future<dart_app.IdTokenResult> getAccessToken({
    required bool forceRefresh,
  }) async => dart_app.IdTokenResult('token-of-$uid');

  @override
  Stream<dart_app.AuthTokenChange> get onTokenChanged =>
      const Stream<dart_app.AuthTokenChange>.empty();
}

class _AppCheck implements dart_app.AppCheckTokenProvider {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Throws `firebase_core`'s `no-app` exception for the app named [name].
Matcher _throwsNoAppFor(String name) => throwsA(
  isA<FirebaseException>()
      .having((FirebaseException e) => e.plugin, 'plugin', 'core')
      .having((FirebaseException e) => e.code, 'code', 'no-app')
      .having(
        (FirebaseException e) => e.message,
        'message',
        noAppExists(name).message,
      ),
);

final Matcher _throwsNoApp = _throwsNoAppFor('in-window');

void main() {
  final List<_Provider> made = <_Provider>[];
  dart_app.AuthTokenProvider? providerFor(FirebaseApp app) {
    final _Provider provider = _Provider('${app.name}#${made.length}');
    made.add(provider);
    return provider;
  }

  final List<_AppCheck> madeAppCheck = <_AppCheck>[];
  dart_app.AppCheckTokenProvider? appCheckFor(FirebaseApp app) {
    final _AppCheck provider = _AppCheck();
    madeAppCheck.add(provider);
    return provider;
  }

  dart_app.FirebaseApp appFor(FirebaseApp app) =>
      dartAppFor(app, tokenProviderFor: providerFor);

  dart_app.FirebaseApp appWithAppCheckFor(FirebaseApp app) => dartAppFor(
    app,
    tokenProviderFor: providerFor,
    appCheckProviderFor: appCheckFor,
  );

  // The token provider of tokenProviderFor, as this package installs it.
  Matcher installed(_Provider provider) => isA<TokenOnChangeProvider>().having(
    (TokenOnChangeProvider p) => p.provider,
    'provider',
    same(provider),
  );

  dart_app.FirebaseApp? dartAppNamed(String name) => dart_app.Firebase.apps
      .where((dart_app.FirebaseApp candidate) => candidate.name == name)
      .firstOrNull;

  final _PlainCore plainCore = _PlainCore();
  setUpAll(() {
    FirebasePlatform.instance = plainCore;
  });

  setUp(() {
    made.clear();
    madeAppCheck.clear();
    plainCore
      ..holdDelete = null
      ..failNextDelete = false;
  });

  /// Starts `app.delete()` and returns once `firebase_core` has disposed the
  /// services of [app] and waits for the delete of the core, which
  /// [release] lets go on.
  Future<({Future<void> deleting, void Function() release})> startDelete(
    FirebaseApp app,
  ) async {
    final Completer<void> hold = Completer<void>();
    plainCore.holdDelete = hold;
    final Future<void> deleting = app.delete();
    await Future<void>.delayed(Duration.zero);
    expect(Firebase.app(app.name), app, reason: 'the core still has the app');
    return (
      deleting: deleting,
      release: () {
        plainCore.holdDelete = null;
        hold.complete();
      },
    );
  }

  test('a firebase_app_dart app deleted alone is created again while the '
      'FlutterFire app exists', () async {
    final FirebaseApp app = await Firebase.initializeApp(
      name: 'dart-app-deleted',
      options: _options,
    );
    final dart_app.FirebaseApp first = appFor(app);
    expect(appFor(app), same(first));
    await first.delete();

    final dart_app.FirebaseApp second = appFor(app);
    expect(second, isNot(same(first)));
    expect(dartAppNamed(app.name), same(second));
    expect(second.authProvider, installed(made.last));
    await app.delete();
    expect(dartAppNamed(app.name), isNull);
  });

  test('a deleted FlutterFire app throws no-app and gets no '
      'firebase_app_dart app', () async {
    final FirebaseApp app = await Firebase.initializeApp(
      name: 'flutterfire-app-deleted',
      options: _options,
    );
    await app.delete();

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
    expect(dartAppNamed(app.name), isNull);
    expect(made, isEmpty);
  });

  test('a FlutterFire app created again with other options throws a '
      'StateError for the earlier app', () async {
    final FirebaseApp app = await Firebase.initializeApp(
      name: 'recreated-other-options',
      options: _options,
    );
    await app.delete();
    final FirebaseApp again = await Firebase.initializeApp(
      name: app.name,
      options: _otherOptions,
    );

    expect(() => appFor(app), throwsStateError);
    expect(dartAppNamed(app.name), isNull);
    expect(appFor(again).options.appId, _otherOptions.appId);
    await again.delete();
  });

  test('the firebase_app_dart app this package created is deleted with the '
      'FlutterFire app, and one created again gets a new app and token '
      'provider', () async {
    final FirebaseApp app = await Firebase.initializeApp(
      name: 'created-here',
      options: _options,
    );
    final dart_app.FirebaseApp first = appFor(app);
    expect(first.authProvider, installed(made.single));

    await app.delete();
    expect(dartAppNamed(app.name), isNull);

    final FirebaseApp again = await Firebase.initializeApp(
      name: app.name,
      options: _options,
    );
    final dart_app.FirebaseApp second = appFor(again);
    expect(second, isNot(same(first)));
    expect(made, hasLength(2));
    expect(second.authProvider, installed(made.last));
    await again.delete();
    expect(dartAppNamed(app.name), isNull);
  });

  test('an app that another package created first is not deleted with the '
      'FlutterFire app', () async {
    final FirebaseApp app = await Firebase.initializeApp(
      name: 'created-elsewhere',
      options: _options,
    );
    final _Provider own = _Provider('own');
    final dart_app.FirebaseApp elsewhere = dart_app.FirebaseApp.withOptions(
      dartOptionsOf(_options),
      name: app.name,
    )..authProvider = own;
    expect(appFor(app), same(elsewhere));
    expect(elsewhere.authProvider, same(own), reason: 'kept');
    expect(made, isEmpty);

    await app.delete();
    expect(dartAppNamed(app.name), same(elsewhere));
    await elsewhere.delete();
  });

  test('an existing app without a token provider gets one', () async {
    final FirebaseApp app = await Firebase.initializeApp(
      name: 'no-token-provider',
      options: _options,
    );
    final dart_app.FirebaseApp elsewhere = dart_app.FirebaseApp.withOptions(
      dartOptionsOf(_options),
      name: app.name,
    );
    expect(elsewhere.authProvider, same(elsewhere));

    expect(appFor(app), same(elsewhere));
    expect(elsewhere.authProvider, installed(made.single));
    // Asked once: the app has a token provider now.
    expect(appFor(app), same(elsewhere));
    expect(made, hasLength(1));

    await app.delete();
    expect(dartAppNamed(app.name), same(elsewhere));
    await elsewhere.delete();
  });

  test('whichever package creates the shared app first, its token provider '
      'is used and a FlutterFire app created again gets a fresh one', () async {
    final FirebaseApp app = await Firebase.initializeApp(
      name: 'created-first-elsewhere',
      options: _options,
    );
    // Another platform package of this repository created the app without a
    // token provider (its own tokenProviderFor was not set) and deletes it
    // with the FlutterFire app, as each copy of dartAppFor does.
    final dart_app.FirebaseApp first = dart_app.FirebaseApp.withOptions(
      dartOptionsOf(_options),
      name: app.name,
    );
    app.registerService<_OtherPackageHook>(
      _OtherPackageHook(),
      dispose: (_) => first.delete(),
    );
    expect(appFor(app), same(first));
    expect(first.authProvider, installed(made.single));

    await app.delete();
    expect(dartAppNamed(app.name), isNull);
    final FirebaseApp again = await Firebase.initializeApp(
      name: app.name,
      options: _options,
    );
    final dart_app.FirebaseApp second = appFor(again);
    expect(second, isNot(same(first)));
    expect(second.authProvider, installed(made.last));
    expect(made, hasLength(2));
    await again.delete();
    expect(dartAppNamed(app.name), isNull);
  });

  test('a name with surrounding white space finds the firebase_app_dart app '
      'it created, which firebase_app_dart keeps under the trimmed '
      'name', () async {
    final FirebaseApp app = await Firebase.initializeApp(
      name: ' padded ',
      options: _options,
    );
    final dart_app.FirebaseApp first = appFor(app);
    expect(first.name, 'padded');
    expect(appFor(app), same(first));
    expect(made, hasLength(1));

    await app.delete();
    expect(dartAppNamed('padded'), isNull);
  });

  // #485: " twin" would get the token providers, and so the user, of "twin".
  test('two FlutterFire apps whose names differ only in surrounding white '
      'space would share one firebase_app_dart app: while both exist, '
      'neither is served, and the app keeps what it has', () async {
    final FirebaseApp x = await Firebase.initializeApp(
      name: 'twin',
      options: _options,
    );
    final dart_app.FirebaseApp first = appFor(x);
    final dart_app.AuthTokenProvider provider = first.authProvider;
    expect(made, hasLength(1));
    final FirebaseApp spaced = await Firebase.initializeApp(
      name: ' twin',
      options: _options,
    );
    final Matcher refused = throwsA(
      isA<StateError>().having(
        (StateError e) => e.message,
        'message',
        allOf(contains('"twin"'), contains('" twin"')),
      ),
    );
    expect(() => appFor(spaced), refused);
    expect(() => appFor(x), refused);
    expect(made, hasLength(1), reason: 'no provider was made for " twin"');
    expect(first.authProvider, same(provider));

    await spaced.delete();
    expect(appFor(x), same(first));
    await x.delete();
  });

  test('a delete() of the default app, which fails, keeps its '
      'firebase_app_dart app', () async {
    final FirebaseApp app = await Firebase.initializeApp(options: _options);
    final dart_app.FirebaseApp first = appFor(app);

    await expectLater(app.delete(), throwsA(isA<FirebaseException>()));
    expect(appFor(app), same(first));
    expect(made, hasLength(1));
    await first.delete();
  }, skip: kIsWeb ? 'the default app is deleted on the web' : null);

  test('on the web the default app is deleted, and its firebase_app_dart app '
      'with it', () async {
    final FirebaseApp app = await Firebase.initializeApp(options: _options);
    final dart_app.FirebaseApp first = appFor(app);

    final ({Future<void> deleting, void Function() release}) window =
        await startDelete(app);
    expect(dartAppNamed(app.name), isNull);
    expect(() => appFor(app), _throwsNoAppFor(defaultFirebaseAppName));
    expect(dartAppNamed(app.name), isNull);
    window.release();
    await window.deleting;

    final FirebaseApp again = await Firebase.initializeApp(options: _options);
    final dart_app.FirebaseApp second = appFor(again);
    expect(second, isNot(same(first)));
    expect(second.authProvider, installed(made.last));
    expect(made, hasLength(2));
    await again.delete();
    expect(dartAppNamed(app.name), isNull);
  }, skip: kIsWeb ? null : 'outside the web the default app is not deleted');

  group('while FirebaseApp.delete runs', () {
    test('a call is refused with no-app and creates nothing; the app created '
        'again gets a new firebase_app_dart app and providers', () async {
      final FirebaseApp app = await Firebase.initializeApp(
        name: 'in-window',
        options: _options,
      );
      final dart_app.FirebaseApp first = appWithAppCheckFor(app);

      final ({Future<void> deleting, void Function() release}) window =
          await startDelete(app);
      expect(dartAppNamed(app.name), isNull, reason: 'deleted by the hook');
      expect(() => appWithAppCheckFor(app), _throwsNoApp);
      expect(dartAppNamed(app.name), isNull);
      expect(made, hasLength(1), reason: 'the factory is not asked');
      expect(madeAppCheck, hasLength(1));
      window.release();
      await window.deleting;
      expect(() => appWithAppCheckFor(app), _throwsNoApp);
      expect(dart_app.Firebase.apps, isEmpty);

      final FirebaseApp again = await Firebase.initializeApp(
        name: app.name,
        options: _options,
      );
      final dart_app.FirebaseApp second = appWithAppCheckFor(again);
      expect(second, isNot(same(first)));
      expect(made, hasLength(2));
      expect(second.authProvider, installed(made.last));
      expect(second.appCheckProvider, same(madeAppCheck.last));
      expect(madeAppCheck, hasLength(2));
      await again.delete();
      expect(dart_app.Firebase.apps, isEmpty);
    });

    test('a call is refused when another package created the app, this one '
        'used it, and the other one deleted it', () async {
      final FirebaseApp app = await Firebase.initializeApp(
        name: 'in-window',
        options: _options,
      );
      final dart_app.FirebaseApp first = dart_app.FirebaseApp.withOptions(
        dartOptionsOf(_options),
        name: app.name,
      );
      app.registerService<_OtherPackageHook>(
        _OtherPackageHook(),
        dispose: (_) => first.delete(),
      );
      expect(appFor(app), same(first));

      final ({Future<void> deleting, void Function() release}) window =
          await startDelete(app);
      expect(dartAppNamed(app.name), isNull);
      expect(() => appFor(app), _throwsNoApp);
      expect(dartAppNamed(app.name), isNull);
      expect(made, hasLength(1));
      window.release();
      await window.deleting;

      final FirebaseApp again = await Firebase.initializeApp(
        name: app.name,
        options: _options,
      );
      final dart_app.FirebaseApp second = appFor(again);
      expect(second, isNot(same(first)));
      expect(second.authProvider, installed(made.last));
      await again.delete();
      expect(dart_app.Firebase.apps, isEmpty);
    });

    test('a call is refused from the moment delete() is called, before any '
        'await', () async {
      final FirebaseApp app = await Firebase.initializeApp(
        name: 'in-window',
        options: _options,
      );
      appFor(app);
      plainCore.holdDelete = Completer<void>();

      final Future<void> deleting = app.delete();
      expect(() => appFor(app), _throwsNoApp);
      await Future<void>.value();
      expect(() => appFor(app), _throwsNoApp);
      await Future<void>.delayed(Duration.zero);
      expect(() => appFor(app), _throwsNoApp);
      expect(dart_app.Firebase.apps, isEmpty);
      expect(made, hasLength(1));
      plainCore.holdDelete!.complete();
      await deleting;
      expect(dart_app.Firebase.apps, isEmpty);
    });

    test('the app that a first call creates while another package deletes its '
        'app is not handed to the app created again: it is deleted, and the '
        'app created again gets a new one with its own providers, deleted '
        'with it', () async {
      final FirebaseApp app = await Firebase.initializeApp(
        name: 'in-window',
        options: _options,
      );
      final dart_app.FirebaseApp first = dart_app.FirebaseApp.withOptions(
        dartOptionsOf(_options),
        name: app.name,
      );
      app.registerService<_OtherPackageHook>(
        _OtherPackageHook(),
        dispose: (_) => first.delete(),
      );

      final ({Future<void> deleting, void Function() release}) window =
          await startDelete(app);
      expect(dartAppNamed(app.name), isNull);
      // This package cannot tell: it has no service of the app yet.
      final dart_app.FirebaseApp orphan = appFor(app);
      expect(orphan.authProvider, installed(made.single));
      expect(orphan.host, isNotNull, reason: 'made for the app being deleted');
      expect(orphan.outlivedHost, isFalse, reason: 'that app is still there');
      // In its window the app serves the calls for the app it was made for.
      expect(appFor(app), same(orphan));
      window.release();
      await window.deleting;
      expect(dartAppNamed(app.name), same(orphan), reason: 'nothing ran');
      expect(orphan.outlivedHost, isTrue);

      final FirebaseApp again = await Firebase.initializeApp(
        name: app.name,
        options: _options,
      );
      expect(orphan.outlivedHost, isTrue, reason: 'never current again');
      final dart_app.FirebaseApp fresh = appFor(again);
      expect(fresh, isNot(same(orphan)));
      expect(dartAppNamed(app.name), same(fresh), reason: 'orphan deleted');
      expect(made, hasLength(2), reason: 'the factory is asked for again');
      expect(fresh.authProvider, installed(made.last));
      expect(identical(fresh.host, orphan.host), isFalse);
      expect(fresh.outlivedHost, isFalse);
      expect(appFor(again), same(fresh));
      await again.delete();
      expect(dart_app.Firebase.apps, isEmpty, reason: 'deleted with again');
      expect(fresh.outlivedHost, isTrue);
    });

    test('a first call in the window that creates nothing: the app set up '
        'from outside is kept, the provider installed on it in the window is '
        'replaced by one made for the app created again, and that one is '
        'taken back when the app created again is deleted', () async {
      final FirebaseApp app = await Firebase.initializeApp(
        name: 'in-window',
        options: _options,
      );
      final dart_app.FirebaseApp first = dart_app.FirebaseApp.withOptions(
        dartOptionsOf(_options),
        name: app.name,
      );
      app.registerService<_OtherPackageHook>(
        _OtherPackageHook(),
        dispose: (_) => first.delete(),
      );

      final ({Future<void> deleting, void Function() release}) window =
          await startDelete(app);
      // Set up from outside while the delete runs; the first call finds it.
      final dart_app.FirebaseApp outside = dart_app.FirebaseApp.withOptions(
        dartOptionsOf(_options),
        name: app.name,
      );
      addTearDown(outside.delete);
      expect(appFor(app), same(outside));
      final _Provider inWindow = made.single;
      expect(outside.authProvider, installed(inWindow));
      expect(outside.host, isNull, reason: 'not this package\'s app');
      expect(outside.authProviderHost, isNotNull);
      expect(outside.authProviderOutlivedHost, isFalse);
      window.release();
      await window.deleting;
      // The stated limit: nothing runs at the end of a delete for a service
      // that firebase_core forgot, so the provider stays until the next call
      // of any copy; the app says that it must not be used.
      expect(outside.authProvider, installed(inWindow));
      expect(outside.authProviderOutlivedHost, isTrue);

      final FirebaseApp again = await Firebase.initializeApp(
        name: app.name,
        options: _options,
      );
      expect(appFor(again), same(outside));
      expect(made, hasLength(2), reason: 'the factory is asked for again');
      expect(outside.authProvider, installed(made.last));
      expect(outside.authProviderOutlivedHost, isFalse);
      await again.delete();
      expect(dartAppNamed(app.name), same(outside), reason: 'not deleted');
      expect(outside.authProvider, same(outside), reason: 'taken back');
      expect(outside.authProviderHost, isNull);
    });

    test('an app created in the window and replaced by another one under the '
        'name: the other one has no host, so it is used with the provider it '
        'has and is not deleted with the app created again', () async {
      final FirebaseApp app = await Firebase.initializeApp(
        name: 'in-window',
        options: _options,
      );
      final dart_app.FirebaseApp first = dart_app.FirebaseApp.withOptions(
        dartOptionsOf(_options),
        name: app.name,
      );
      app.registerService<_OtherPackageHook>(
        _OtherPackageHook(),
        dispose: (_) => first.delete(),
      );

      final ({Future<void> deleting, void Function() release}) window =
          await startDelete(app);
      final dart_app.FirebaseApp orphan = appFor(app);
      window.release();
      await window.deleting;
      await orphan.delete();
      expect(orphan.outlivedHost, isTrue, reason: 'answers after delete()');
      final _Provider own = _Provider('own');
      final dart_app.FirebaseApp replacement = dart_app.FirebaseApp.withOptions(
        dartOptionsOf(_options),
        name: app.name,
      )..authProvider = own;
      addTearDown(replacement.delete);

      final FirebaseApp again = await Firebase.initializeApp(
        name: app.name,
        options: _options,
      );
      expect(appFor(again), same(replacement));
      expect(replacement.authProvider, same(own));
      expect(made, hasLength(1), reason: 'the factory is not asked');
      await again.delete();
      expect(dartAppNamed(app.name), same(replacement), reason: 'not deleted');
      expect(replacement.authProvider, same(own), reason: 'not taken back');
    });

    test('a call is refused although the app of another package is still '
        'there, and that app keeps its provider', () async {
      final FirebaseApp app = await Firebase.initializeApp(
        name: 'in-window',
        options: _options,
      );
      final _Provider own = _Provider('own');
      final dart_app.FirebaseApp elsewhere = dart_app.FirebaseApp.withOptions(
        dartOptionsOf(_options),
        name: app.name,
      )..authProvider = own;
      expect(appFor(app), same(elsewhere));

      final ({Future<void> deleting, void Function() release}) window =
          await startDelete(app);
      expect(() => appFor(app), _throwsNoApp);
      window.release();
      await window.deleting;
      expect(dartAppNamed(app.name), same(elsewhere));
      expect(elsewhere.authProvider, same(own));
      expect(made, isEmpty);
      await elsewhere.delete();
    });

    test('after a delete that failed, calls stay refused until a delete '
        'succeeds, and the hook that runs again deletes no app of another '
        'package', () async {
      final FirebaseApp app = await Firebase.initializeApp(
        name: 'in-window',
        options: _options,
      );
      final dart_app.FirebaseApp first = appFor(app);
      plainCore.failNextDelete = true;
      await expectLater(app.delete(), throwsA(isA<FirebaseException>()));
      expect(Firebase.app(app.name), app);
      expect(dartAppNamed(app.name), isNull);
      expect(() => appFor(app), _throwsNoApp);
      expect(dartAppNamed(app.name), isNull);

      final dart_app.FirebaseApp elsewhere = dart_app.FirebaseApp.withOptions(
        dartOptionsOf(_options),
        name: app.name,
      );
      expect(() => appFor(app), _throwsNoApp);
      await app.delete();
      expect(dartAppNamed(app.name), same(elsewhere));
      expect(elsewhere, isNot(same(first)));
      expect(made, hasLength(1));
      await elsewhere.delete();
    });
  });

  test('the hook of an app this package created does not delete the app '
      'that another package created under the name later', () async {
    final FirebaseApp app = await Firebase.initializeApp(
      name: 'stale-hook',
      options: _options,
    );
    final dart_app.FirebaseApp first = appFor(app);
    await first.delete();
    final _Provider own = _Provider('own');
    final dart_app.FirebaseApp elsewhere = dart_app.FirebaseApp.withOptions(
      dartOptionsOf(_options),
      name: app.name,
    )..authProvider = own;
    expect(appFor(app), same(elsewhere));
    expect(made, hasLength(1));

    await app.delete();
    expect(dartAppNamed(app.name), same(elsewhere));
    expect(elsewhere.authProvider, same(own));

    // The app created again: the earlier hook is gone, the app of the other
    // package is used and stays.
    final FirebaseApp again = await Firebase.initializeApp(
      name: app.name,
      options: _options,
    );
    expect(appFor(again), same(elsewhere));
    await again.delete();
    expect(dartAppNamed(app.name), same(elsewhere));
    await elsewhere.delete();
  });

  group('App Check', () {
    test('an app this package creates gets the provider of the '
        'factory', () async {
      final FirebaseApp app = await Firebase.initializeApp(
        name: 'app-check-created',
        options: _options,
      );
      final dart_app.FirebaseApp created = appWithAppCheckFor(app);
      expect(created.appCheckProvider, same(madeAppCheck.single));
      expect(appWithAppCheckFor(app), same(created));
      expect(madeAppCheck, hasLength(1), reason: 'asked once');
      await app.delete();
    });

    test('an existing app without an App Check provider gets the one of the '
        'factory, once', () async {
      final FirebaseApp app = await Firebase.initializeApp(
        name: 'app-check-missing',
        options: _options,
      );
      final dart_app.FirebaseApp elsewhere = dart_app.FirebaseApp.withOptions(
        dartOptionsOf(_options),
        name: app.name,
      );
      expect(elsewhere.appCheckProvider, isNull);
      // Without a factory it stays without one.
      expect(appFor(app), same(elsewhere));
      expect(elsewhere.appCheckProvider, isNull);

      expect(appWithAppCheckFor(app), same(elsewhere));
      expect(elsewhere.appCheckProvider, same(madeAppCheck.single));
      expect(appWithAppCheckFor(app), same(elsewhere));
      expect(madeAppCheck, hasLength(1));
      await app.delete();
      await elsewhere.delete();
    });

    test('an existing app keeps the App Check provider it has', () async {
      final FirebaseApp app = await Firebase.initializeApp(
        name: 'app-check-kept',
        options: _options,
      );
      final _AppCheck own = _AppCheck();
      final dart_app.FirebaseApp elsewhere = dart_app.FirebaseApp.withOptions(
        dartOptionsOf(_options),
        name: app.name,
      )..appCheckProvider = own;
      expect(appWithAppCheckFor(app), same(elsewhere));
      expect(elsewhere.appCheckProvider, same(own));
      expect(madeAppCheck, isEmpty);
      await app.delete();
      await elsewhere.delete();
    });
  });
}

class _OtherPackageHook implements FirebaseService {}
