// Which platform app an object (an auth instance of firebase_auth_dart_platform,
// a token provider of cloud_firestore_dart_flutterfire) was made for, so that
// it never serves another app of the same name. One implementation for both
// packages, which cannot depend on each other. Nothing is made where neither
// source gives an identity.

import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart'
    show
        FirebaseAppPlatform,
        FirebaseException,
        FirebaseOptions,
        FirebasePlatform,
        noAppExists;

import 'js_app_io.dart' if (dart.library.js_interop) 'js_app_web.dart';

/// Where the app of a name can be looked up, how two answers are compared,
/// and whether an answer is the app of a name with these options.
typedef AppSource = ({
  Object? Function(String name) lookup,
  bool Function(Object a, Object b) same,
  bool Function(Object app, String name, FirebaseOptions options) isApp,
});

/// The platform app of a name at the time an object was made for it.
///
/// The identity is the object of the core: `FirebasePlatform.instance.app(name)`
/// when two lookups return the same object (the method channel core, the Dart
/// cores of this repository, also on the web); otherwise, on the web, the
/// JavaScript app of firebase_core_web (`getApp(name)`, compared with `===`).
/// An app that is deleted and created again under the same name is another
/// object in each of them. There is no identity without one of the two: a
/// core that offers neither is refused ([firstOf]), and so is an identity
/// that is not of the app `Firebase.app(name)` returned.
final class AppIdentity {
  AppIdentity._(this._name, this._lookup, this._same, this._app);

  /// The identity of the app of [name] now, for a name `Firebase.app(name)`
  /// just found with [options].
  ///
  /// Throws `no-app` when `FirebasePlatform.instance.app(name)` throws: the
  /// core was replaced after `Firebase` first used another one, and the core
  /// that would be asked about the app does not have it. Throws
  /// `unsupported-core` when the core has the app and neither the Dart
  /// object nor the JavaScript app identifies it, or when the one that does
  /// is another app than the one with [options].
  ///
  /// [plugin] is the plugin of that exception, [package] the package its text
  /// names, and [made] what is not made, as the text says it ("an auth
  /// instance").
  factory AppIdentity.of(
    String name,
    FirebaseOptions options, {
    required String plugin,
    required String package,
    required String made,
  }) {
    try {
      _dartApp(name);
    } on Object {
      throw noAppExists(name);
    }
    return firstOf(
      name,
      options,
      const <AppSource>[
        (lookup: _dartApp, same: identical, isApp: _isDartApp),
        (lookup: jsAppOf, same: sameJsApp, isApp: _isJsApp),
      ],
      plugin: plugin,
      package: package,
      made: made,
    );
  }

  /// The identity of the app of [name] from the first of [sources] that has
  /// one ([from]).
  ///
  /// Throws a [FirebaseException] of [plugin] with the code
  /// `unsupported-core`:
  ///
  /// - when none has: without an identity an instance could not tell its app
  ///   from the next app of the name and would serve that one with the user
  ///   of this one;
  /// - when the app of that source is not the app of [name] with [options],
  ///   the one `Firebase.app(name)` returned and the instance is built from
  ///   (`FirebasePlatform.instance` was replaced after `Firebase` first used
  ///   another core, and both have the name; or a fake core next to a
  ///   JavaScript app of the name): the identity would follow another app
  ///   and stay current when this one is deleted and made again. The later
  ///   sources are not asked then. Two apps of one name with equal options
  ///   cannot be told apart here.
  ///
  /// Nothing is made in either case.
  static AppIdentity firstOf(
    String name,
    FirebaseOptions options,
    List<AppSource> sources, {
    required String plugin,
    required String package,
    required String made,
  }) {
    for (final AppSource source in sources) {
      final AppIdentity? identity = from(name, source.lookup, source.same);
      if (identity == null) {
        continue;
      }
      bool isApp = false;
      try {
        isApp = source.isApp(identity._app, name, options);
      } on Object {
        // Not known to be the app.
      }
      if (isApp) {
        return identity;
      }
      throw FirebaseException(
        plugin: plugin,
        code: 'unsupported-core',
        message:
            "The app that identifies '$name' (the app of "
            'FirebasePlatform.instance, or on the web the JavaScript app) '
            'is not the app Firebase.app returned: its name or options '
            'differ. FirebasePlatform.instance was replaced after Firebase '
            'first used another core, or a fake core runs next to a '
            'JavaScript app of the same name; $package '
            'refuses to make $made that would follow another '
            'app.',
      );
    }
    throw FirebaseException(
      plugin: plugin,
      code: 'unsupported-core',
      message:
          "firebase_core gives no stable app object for '$name' and there is "
          'no JavaScript app of that name; this version of '
          '$package cannot tell one app from the next '
          'app of the same name and refuses to make $made. With '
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

  static bool _isDartApp(Object app, String name, FirebaseOptions options) =>
      app is FirebaseAppPlatform && app.name == name && app.options == options;

  static bool _isJsApp(Object app, String name, FirebaseOptions options) =>
      jsAppIs(app, name, options.apiKey, options.appId);

  final String _name;
  final Object? Function(String name) _lookup;
  final bool Function(Object a, Object b) _same;
  final Object _app;
  bool _stale = false;

  /// Ends this identity: [isCurrent] is false from now on. For an instance
  /// that is retired while its app lives.
  void end() => _stale = true;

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
