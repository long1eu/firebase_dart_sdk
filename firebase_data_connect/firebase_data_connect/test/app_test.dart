// dartAppFor of this package, a copy of Storage's: the cases are in
// firebase_storage_dart_platform/test/app_test.dart. This file has the one that guards a user (#485), so
// that this copy cannot lose it unnoticed. The `firebase_core` implementation knows nothing of
// firebase_app_dart, as on Android, iOS, macOS, Windows and the web.
@TestOn('vm')
library;

import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:firebase_data_connect/src/app.dart';
import 'package:flutter_test/flutter_test.dart';

const FirebaseOptions _options = FirebaseOptions(
  apiKey: 'test-api-key',
  appId: '1:1:web:1',
  messagingSenderId: '1',
  projectId: 'demo-unit',
);

/// Keeps the apps in memory, like the method channel implementation with its native side left out.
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

  dart_app.FirebaseApp appFor(FirebaseApp app) =>
      dartAppFor(app, tokenProviderFor: providerFor);

  setUpAll(() {
    FirebasePlatform.instance = _PlainCore();
  });

  setUp(made.clear);

  // " twin" would get the token providers, and so the user, of "twin".
  test(
    'two FlutterFire apps whose names differ only in surrounding white space would share one '
    'firebase_app_dart app: while both exist, neither is served, and the app keeps what it '
    'has',
    () async {
      final FirebaseApp x = await Firebase.initializeApp(
        name: 'twin',
        options: _options,
      );
      final dart_app.FirebaseApp first = appFor(x);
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
      expect(() => appFor(spaced), refused);
      expect(() => appFor(x), refused);
      expect(made, hasLength(1), reason: 'no provider was made for " twin"');
      expect(first.authProvider, same(made.single));

      await spaced.delete();
      expect(appFor(x), same(first));
      await x.delete();
    },
  );
}
