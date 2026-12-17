// The firebase_app_dart app of a FlutterFire app that is deleted and created
// again, with a `firebase_core` implementation that knows nothing of
// firebase_app_dart (as on Android, iOS, macOS, Windows and the web; the
// DartFirebaseCore of Linux deletes the firebase_app_dart app itself).

import 'package:cloud_firestore_dart/cloud_firestore_dart.dart' as fs;
import 'package:cloud_firestore_dart_platform/cloud_firestore_dart_platform.dart';
import 'package:cloud_firestore_dart_platform/src/app.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';

const FirebaseOptions _options = FirebaseOptions(
  apiKey: 'test-api-key',
  appId: '1:1:web:1',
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
  Future<dart_app.IdTokenResult> getAccessToken({
    required bool forceRefresh,
  }) async => dart_app.IdTokenResult('token-of-$uid');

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

  bool dartAppNamed(String name) => dart_app.Firebase.apps.any(
    (dart_app.FirebaseApp candidate) => candidate.name == name,
  );

  setUpAll(() {
    FirebasePlatform.instance = _PlainCore();
    CloudFirestoreDart.use(useDartCore: false, tokenProviderFor: providerFor);
  });

  setUp(made.clear);

  test('a FlutterFire app deleted and created again with the same options '
      'gets a new firebase_app_dart app with a new token provider', () async {
    final FirebaseApp app = await Firebase.initializeApp(
      name: 'recreated-same-options',
      options: _options,
    );
    final dart_app.FirebaseApp first = dartAppFor(
      app,
      tokenProviderFor: providerFor,
    );
    expect(first.authProvider, same(made.single));
    // While the FlutterFire app lives, the app and its provider are kept.
    expect(dartAppFor(app, tokenProviderFor: providerFor), same(first));
    expect(made, hasLength(1));

    await app.delete();
    expect(dartAppNamed(app.name), isFalse);

    final FirebaseApp again = await Firebase.initializeApp(
      name: app.name,
      options: _options,
    );
    expect(again, app, reason: 'equal for firebase_core: name and options');
    // Through the object of the earlier app too, which the instances hold.
    final dart_app.FirebaseApp second = dartAppFor(
      app,
      tokenProviderFor: providerFor,
    );
    expect(second, isNot(same(first)));
    expect(made, hasLength(2));
    expect(second.authProvider, same(made.last));
    expect(second.authProvider, isNot(same(first.authProvider)));
    expect(dartAppFor(again, tokenProviderFor: providerFor), same(second));
    expect(made, hasLength(2));

    await again.delete();
    expect(dartAppNamed(app.name), isFalse);
  });

  // #485: " twin" would get the token providers, and so the user, of "twin".
  test('two FlutterFire apps whose names differ only in surrounding white '
      'space would share one firebase_app_dart app: while both exist, '
      'neither is served, and the app keeps what it has', () async {
    final FirebaseApp x = await Firebase.initializeApp(
      name: 'twin',
      options: _options,
    );
    final dart_app.FirebaseApp first = dartAppFor(
      x,
      tokenProviderFor: providerFor,
    );
    expect(first.authProvider, same(made.single));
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
    expect(() => dartAppFor(spaced, tokenProviderFor: providerFor), refused);
    expect(() => dartAppFor(x, tokenProviderFor: providerFor), refused);
    expect(made, hasLength(1), reason: 'no provider was made for " twin"');
    expect(first.authProvider, same(made.single));

    await spaced.delete();
    expect(dartAppFor(x, tokenProviderFor: providerFor), same(first));
    await x.delete();
  });

  test('the instance of the earlier app is shut down, and the next use '
      'starts one on the new app', () async {
    final FirebaseApp app = await Firebase.initializeApp(
      name: 'recreated-instance',
      options: _options,
    );
    final DartFirebaseFirestore platform = DartFirebaseFirestore(app: app);
    final fs.FirebaseFirestore before = platform.delegate;
    expect(before.app.authProvider, same(made.single));

    await app.delete();
    expect(dartAppNamed(app.name), isFalse);
    expect(
      () => platform.delegate,
      throwsA(
        isA<FirebaseException>().having(
          (FirebaseException e) => e.code,
          'code',
          'no-app',
        ),
      ),
    );
    expect(dartAppNamed(app.name), isFalse);

    final FirebaseApp again = await Firebase.initializeApp(
      name: app.name,
      options: _options,
    );
    final fs.FirebaseFirestore after = platform.delegate;
    expect(after, isNot(same(before)));
    expect(after.app, isNot(same(before.app)));
    expect(made, hasLength(2));
    expect(after.app.authProvider, same(made.last));

    await after.terminate();
    await again.delete();
  });

  test('an app that another package set up is not deleted with the '
      'FlutterFire app', () async {
    final FirebaseApp app = await Firebase.initializeApp(
      name: 'set-up-elsewhere',
      options: _options,
    );
    final _Provider own = _Provider('own');
    final dart_app.FirebaseApp elsewhere = dart_app.FirebaseApp.withOptions(
      dartOptionsOf(_options),
      name: app.name,
    )..authProvider = own;
    expect(dartAppFor(app, tokenProviderFor: providerFor), same(elsewhere));
    expect(made, isEmpty);

    await app.delete();
    expect(dartAppNamed(app.name), isTrue);
    expect(elsewhere.authProvider, same(own));
    await elsewhere.delete();
  });

  test('nor one that replaced the app this package created', () async {
    final FirebaseApp app = await Firebase.initializeApp(
      name: 'replaced-elsewhere',
      options: _options,
    );
    final dart_app.FirebaseApp created = dartAppFor(
      app,
      tokenProviderFor: providerFor,
    );
    await created.delete();
    final dart_app.FirebaseApp elsewhere = dart_app.FirebaseApp.withOptions(
      dartOptionsOf(_options),
      name: app.name,
    );

    await app.delete();
    expect(
      dart_app.Firebase.apps.any(
        (dart_app.FirebaseApp candidate) => identical(candidate, elsewhere),
      ),
      isTrue,
    );
    await elsewhere.delete();
  });

  test('a delete() of the default app, which fails, keeps its '
      'firebase_app_dart app', () async {
    final FirebaseApp app = await Firebase.initializeApp(options: _options);
    final dart_app.FirebaseApp first = dartAppFor(
      app,
      tokenProviderFor: providerFor,
    );

    await expectLater(app.delete(), throwsA(isA<FirebaseException>()));
    expect(dartAppFor(app, tokenProviderFor: providerFor), same(first));
    expect(made, hasLength(1));
    await first.delete();
  });
}
