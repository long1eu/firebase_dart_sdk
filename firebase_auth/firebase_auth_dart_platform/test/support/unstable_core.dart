// K5 of the tests of #346: a core that gives no identity of its apps.

import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';

class _App extends FirebaseAppPlatform {
  _App(this._remove, super.name, super.options);

  final void Function(String name) _remove;

  @override
  Future<void> delete() async => _remove(name);
}

/// A core whose `app()` returns a new object at each call.
class UnstableCore extends FirebasePlatform {
  final Map<String, FirebaseOptions> _options = <String, FirebaseOptions>{};

  @override
  List<FirebaseAppPlatform> get apps => <FirebaseAppPlatform>[
    for (final MapEntry<String, FirebaseOptions> entry in _options.entries)
      _App(_options.remove, entry.key, entry.value),
  ];

  @override
  Future<FirebaseAppPlatform> initializeApp({
    String? name,
    FirebaseOptions? options,
  }) async {
    final String appName = name ?? defaultFirebaseAppName;
    _options[appName] = options!;
    return _App(_options.remove, appName, options);
  }

  @override
  FirebaseAppPlatform app([String name = defaultFirebaseAppName]) {
    final FirebaseOptions? options = _options[name];
    return options == null
        ? (throw noAppExists(name))
        : _App(_options.remove, name, options);
  }
}
