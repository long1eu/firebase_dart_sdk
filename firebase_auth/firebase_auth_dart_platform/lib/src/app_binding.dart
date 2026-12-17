// Which platform app an auth instance was made for, so that the instance never
// serves another app of the same name. The sources are those of
// FlutterFireAuthTokenProvider in cloud_firestore_dart_flutterfire (a copy:
// this package cannot depend on that one); unlike it, this package makes no
// instance where neither source gives an identity. Not exported.

import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart'
    show FirebaseException, FirebasePlatform, noAppExists;

import 'js_app_io.dart' if (dart.library.js_interop) 'js_app_web.dart';

/// Where the app of a name can be looked up, and how two answers are
/// compared.
typedef AppSource = ({
  Object? Function(String name) lookup,
  bool Function(Object a, Object b) same,
});

/// The platform app of a name at the time an auth instance was made.
///
/// The identity is the object of the core: `FirebasePlatform.instance.app(name)`
/// when two lookups return the same object (the method channel core, the Dart
/// cores of this repository, also on the web); otherwise, on the web, the
/// JavaScript app of firebase_core_web (`getApp(name)`, compared with `===`).
/// An app that is deleted and created again under the same name is another
/// object in each of them. There is no identity without one of the two: a
/// core that offers neither is refused ([firstOf]).
final class AppIdentity {
  AppIdentity._(this._name, this._lookup, this._same, this._app);

  /// The identity of the app of [name] now, for a name `Firebase.app(name)`
  /// just found.
  ///
  /// Throws `no-app` when `FirebasePlatform.instance.app(name)` throws: the
  /// core was replaced after `Firebase` first used another one, and the core
  /// that would be asked about the app does not have it. Throws
  /// `unsupported-core` when the core has the app and neither the Dart
  /// object nor the JavaScript app identifies it.
  factory AppIdentity.of(String name) {
    try {
      _dartApp(name);
    } on Object {
      throw noAppExists(name);
    }
    return firstOf(name, const <AppSource>[
      (lookup: _dartApp, same: identical),
      (lookup: jsAppOf, same: sameJsApp),
    ]);
  }

  /// The identity of the app of [name] from the first of [sources] that has
  /// one ([from]).
  ///
  /// Throws a [FirebaseException] with the code `unsupported-core` when none
  /// has: without an identity an instance could not tell its app from the
  /// next app of the name and would serve that one with the user of this
  /// one, so nothing is made.
  static AppIdentity firstOf(String name, List<AppSource> sources) {
    for (final AppSource source in sources) {
      final AppIdentity? identity = from(name, source.lookup, source.same);
      if (identity != null) {
        return identity;
      }
    }
    throw FirebaseException(
      plugin: 'firebase_auth',
      code: 'unsupported-core',
      message:
          "firebase_core gives no stable app object for '$name' and there is "
          'no JavaScript app of that name; this version of '
          'firebase_auth_dart_platform cannot tell one app from the next '
          'app of the same name and refuses to make an auth instance. With '
          'a fake of FirebasePlatform, return the same object from app() '
          'for as long as the app lives.',
    );
  }

  /// The identity of the app of [name] that [lookup] returns, when two
  /// lookups give the same object by [same]. Null when they do not, or when a
  /// lookup or the comparison throws: no identity from this source.
  static AppIdentity? from(
    String name,
    Object? Function(String name) lookup,
    bool Function(Object a, Object b) same,
  ) {
    try {
      final Object? first = lookup(name);
      final Object? second = lookup(name);
      if (first != null && second != null && same(first, second)) {
        return AppIdentity._(name, lookup, same, first);
      }
    } on Object {
      // Not this source.
    }
    return null;
  }

  static Object? _dartApp(String name) => FirebasePlatform.instance.app(name);

  final String _name;
  final Object? Function(String name) _lookup;
  final bool Function(Object a, Object b) _same;
  final Object _app;
  bool _stale = false;

  /// Whether the app of the name is still the one this identity was made
  /// for. False, from then on for good, once a lookup threw or returned
  /// another object (the app was deleted, or deleted and made again, or the
  /// core was replaced).
  bool get isCurrent {
    if (_stale) {
      return false;
    }
    try {
      final Object? now = _lookup(_name);
      if (now != null && _same(_app, now)) {
        return true;
      }
    } on Object {
      // Stale.
    }
    _stale = true;
    return false;
  }
}
