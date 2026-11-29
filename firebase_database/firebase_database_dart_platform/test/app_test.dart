// The firebase_app_dart app that `dartAppFor` gives a FlutterFire app, with a
// `firebase_core` implementation that knows nothing of firebase_app_dart (as
// on Android, iOS, macOS, Windows and the web; the DartFirebaseCore of Linux
// deletes the firebase_app_dart app itself). The Firestore, Storage, Remote
// Config and Analytics platform packages have the same cases, so that their
// copies of `dartAppFor` behave the same whichever creates the shared app.
// This package installs the token provider of `tokenProviderFor` as a
// `TokenOnChangeProvider` around it (cases 1, 4 and 7 check that).

import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:firebase_database_dart_platform/src/app.dart';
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
/// the default app cannot be deleted.
class _PlainCore extends FirebasePlatform {
  final Map<String, _PlainApp> _apps = <String, _PlainApp>{};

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
    if (name == defaultFirebaseAppName) {
      throw noDefaultAppDelete();
    }
    _core._apps.remove(name);
  }
}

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

void main() {
  final List<_Provider> made = <_Provider>[];
  dart_app.AuthTokenProvider? providerFor(FirebaseApp app) {
    final _Provider provider = _Provider('${app.name}#${made.length}');
    made.add(provider);
    return provider;
  }

  dart_app.FirebaseApp appFor(FirebaseApp app) =>
      dartAppFor(app, tokenProviderFor: providerFor);

  // The token provider of tokenProviderFor, as this package installs it.
  Matcher installed(_Provider provider) => isA<TokenOnChangeProvider>().having(
    (TokenOnChangeProvider p) => p.provider,
    'provider',
    same(provider),
  );

  dart_app.FirebaseApp? dartAppNamed(String name) => dart_app.Firebase.apps
      .where((dart_app.FirebaseApp candidate) => candidate.name == name)
      .firstOrNull;

  setUpAll(() {
    FirebasePlatform.instance = _PlainCore();
  });

  setUp(made.clear);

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

  test('a delete() of the default app, which fails, keeps its '
      'firebase_app_dart app', () async {
    final FirebaseApp app = await Firebase.initializeApp(options: _options);
    final dart_app.FirebaseApp first = appFor(app);

    await expectLater(app.delete(), throwsA(isA<FirebaseException>()));
    expect(appFor(app), same(first));
    expect(made, hasLength(1));
    await first.delete();
  });
}

class _OtherPackageHook implements FirebaseService {}
