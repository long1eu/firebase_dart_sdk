// Fakes of firebase_core for the tests of the identity of an app (#346, #485), next to WindowCore.

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';

import 'window_core.dart';

/// Installs [core] as firebase_core. `Firebase` keeps the core it used first, so both are set: the apps are then
/// made on the core that `FirebasePlatform.instance` is asked about.
void useCore(FirebasePlatform core) {
  FirebasePlatform.instance = core;
  Firebase.delegatePackingProperty = core;
}

/// A WindowCore whose `app(name)` returns a new object at each call, as a fake of firebase_core can: it gives no
/// identity of its apps.
class NoIdentityCore extends WindowCore {
  @override
  FirebaseAppPlatform app([String name = defaultFirebaseAppName]) =>
      _Wrapper(super.app(name));
}

class _Wrapper extends FirebaseAppPlatform {
  _Wrapper(this._inner) : super(_inner.name, _inner.options);

  final FirebaseAppPlatform _inner;

  @override
  Future<void> delete() => _inner.delete();
}

/// A core that keeps one object per name for good: an app that is removed and made again under its name is the
/// same object with other options, so its identity stays current while the app is another one.
class OneObjectCore extends FirebasePlatform {
  final Map<String, _OneObjectApp> _objects = <String, _OneObjectApp>{};
  final Set<String> _live = <String>{};

  @override
  List<FirebaseAppPlatform> get apps => <FirebaseAppPlatform>[
    for (final String name in _live) _objects[name]!,
  ];

  @override
  Future<FirebaseAppPlatform> initializeApp({
    String? name,
    FirebaseOptions? options,
  }) async {
    final String appName = name ?? defaultFirebaseAppName;
    final _OneObjectApp app = _objects[appName] ??= _OneObjectApp(
      this,
      appName,
      options!,
    );
    if (_live.add(appName)) {
      app.current = options!;
    }
    return app;
  }

  @override
  FirebaseAppPlatform app([String name = defaultFirebaseAppName]) =>
      _live.contains(name) ? _objects[name]! : (throw noAppExists(name));

  /// Removes the app of [name] without `FirebaseApp.delete`: nothing of firebase_core or firebase_auth hears of
  /// it.
  void remove(String name) => _live.remove(name);

  /// The app of [name] is removed and made again with [options], without `FirebaseApp.delete`.
  void replace(String name, FirebaseOptions options) {
    _objects[name]!.current = options;
  }
}

class _OneObjectApp extends FirebaseAppPlatform {
  _OneObjectApp(this._core, String name, this.current) : super(name, current);

  final OneObjectCore _core;

  /// The options of the app that has the name now.
  FirebaseOptions current;

  @override
  FirebaseOptions get options => current;

  @override
  Future<void> delete() async => _core.remove(name);
}
