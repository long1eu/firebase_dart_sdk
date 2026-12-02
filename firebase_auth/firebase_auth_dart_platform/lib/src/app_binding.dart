// Which platform app an auth instance was made for, so that the instance never
// serves another app of the same name. The rule is the one of
// FlutterFireAuthTokenProvider in cloud_firestore_dart_flutterfire (a copy:
// this package cannot depend on that one). Not exported.

import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart'
    show FirebasePlatform, noAppExists;

import 'js_app_io.dart' if (dart.library.js_interop) 'js_app_web.dart';

/// The platform app of a name at the time an auth instance was made.
///
/// The identity is the object of the core: `FirebasePlatform.instance.app(name)`
/// when two lookups return the same object (the method channel core, the Dart
/// cores of this repository, also on the web); otherwise, on the web, the
/// JavaScript app of firebase_core_web (`getApp(name)`, compared with `===`);
/// otherwise none. An app that is deleted and created again under the same
/// name is another object in each of them.
final class AppIdentity {
  AppIdentity._(this._name, this._lookup, this._same, this._app);

  /// No identity: [isCurrent] is always true (a core whose `app()` returns a
  /// new object at each call and that has no JavaScript app, such as a fake).
  AppIdentity.none() : this._('', null, null, null);

  /// The identity of the app of [name] now, for a name `Firebase.app(name)`
  /// just found.
  ///
  /// Throws `no-app` when `FirebasePlatform.instance.app(name)` throws: the
  /// core was replaced after `Firebase` first used another one, and the core
  /// that would be asked about the app does not have it.
  factory AppIdentity.of(String name) {
    try {
      _dartApp(name);
    } on Object {
      throw noAppExists(name);
    }
    return from(name, _dartApp, identical) ??
        from(name, jsAppOf, sameJsApp) ??
        AppIdentity.none();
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
  final Object? Function(String name)? _lookup;
  final bool Function(Object a, Object b)? _same;
  final Object? _app;
  bool _stale = false;

  /// Whether the app of the name is still the one this identity was made
  /// for. False, from then on for good, once a lookup threw or returned
  /// another object (the app was deleted, or deleted and made again, or the
  /// core was replaced). Always true without an identity.
  bool get isCurrent {
    if (_stale) {
      return false;
    }
    final Object? app = _app;
    if (app == null) {
      return true;
    }
    try {
      final Object? now = _lookup!(_name);
      if (now != null && _same!(app, now)) {
        return true;
      }
    } on Object {
      // Stale.
    }
    _stale = true;
    return false;
  }
}
