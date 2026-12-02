import 'package:firebase_app_dart/internal.dart' show AuthTokenProvider, Log;
import 'package:firebase_app_dart/src/firebase_app.dart';
import 'package:meta/meta.dart';

/// Answers the token provider of the signed-in user of a host app (for example a FlutterFire
/// `FirebaseApp`), or null when the requests of that app carry no user by default.
///
/// The provider must be a live one made for [hostApp], the app object the caller has just checked.
/// The host app is an `Object` because this package does not know the host framework: the resolver
/// throws a [StateError] for an object of another type.
typedef HostAuthResolver = AuthTokenProvider? Function(Object hostApp);

/// Where the auth implementation of a host framework says how to get the signed-in user of a host
/// app, and where the host bindings of the products (packages that make a [FirebaseApp] for an app
/// of that framework) ask for it when the application gave them no token provider of their own.
///
/// There is one resolver for the process (an isolate). The last [register] before the first
/// [resolve] wins; from the first [resolve] on the resolver is fixed and [register] throws, so a
/// client that started without a user is never joined by one that has the user. The opt-outs
/// (`share` of [register]) are not replaced: they add up, so a later registration never gives the
/// user to an app that an earlier one kept without. Nothing else is kept: no provider and no app,
/// only the functions.
abstract final class HostAuth {
  static HostAuthResolver? _resolver;
  static final List<bool Function(Object hostApp)> _shares =
      <bool Function(Object hostApp)>[];
  static bool _resolved = false;
  static bool _saidNobody = false;
  static Expando<AuthTokenProvider> _defaults = Expando<AuthTokenProvider>();

  /// Makes [resolver] the source of the signed-in user. Call it at the start of the program,
  /// before the first client of a product is made.
  ///
  /// [share] is the opt-out of the application: false for a host app whose requests carry no
  /// user. It stays when a later [register] replaces the resolver: [resolve] answers null for an
  /// app that the `share` of any registration refused.
  ///
  /// Throws a [StateError] once [resolve] was called: a product client already took its answer.
  static void register(
    HostAuthResolver resolver, {
    bool Function(Object hostApp)? share,
  }) {
    if (_resolved) {
      throw StateError(
        'The source of the signed-in user was already read by a Firebase product (Firestore, '
        'Storage or Realtime Database): register the auth implementation (FirebaseAuthDart.use, '
        'FlutterFireBridge.useAuthForAdapters) at the start of main, before the first use of a '
        'product.',
      );
    }
    _resolver = resolver;
    if (share != null) {
      _shares.add(share);
    }
  }

  /// The provider of the signed-in user of [hostApp]: what the registered resolver answers, or
  /// null when nobody registered (then the requests carry no user, and one line says so, once),
  /// or when the `share` of a registration refused the app (the resolver is not asked then).
  /// What the resolver or a `share` throws goes on. Fixes the resolver: see [register].
  static AuthTokenProvider? resolve(Object hostApp) {
    _resolved = true;
    final HostAuthResolver? resolver = _resolver;
    if (resolver == null) {
      if (!_saidNobody) {
        _saidNobody = true;
        Log.w(
          'HostAuth',
          'No auth implementation is registered: requests carry no signed-in user. Call '
              'FirebaseAuthDart.use() (firebase_auth_dart_platform) or '
              'FlutterFireBridge.useAuthForAdapters() (cloud_firestore_dart_flutterfire) at the '
              'start of main, or pass tokenProviderFor.',
        );
      }
      return null;
    }
    for (final bool Function(Object hostApp) share in _shares) {
      if (!share(hostApp)) {
        return null;
      }
    }
    return resolver(hostApp);
  }

  /// Remembers that the auth provider [app] has now is the one [resolve] answered (or the
  /// binding's wrapper around it). Call it right after `app.installAuthProvider`.
  static void markDefault(FirebaseApp app) {
    _defaults[app] = app.authProvider;
  }

  /// Whether the auth provider of [app] is still the one [markDefault] remembered: it came from
  /// the resolver, not from the application. A binding that was given a token provider of its own
  /// refuses such an app instead of sending the default user's token.
  static bool isDefault(FirebaseApp app) {
    final AuthTokenProvider? marked = _defaults[app];
    return marked != null && identical(marked, app.authProvider);
  }

}

/// For the tests of this package (not exported): forgets the resolver, the opt-outs, that the
/// resolver was read, and the marks.
@visibleForTesting
void resetHostAuth() {
  HostAuth._resolver = null;
  HostAuth._shares.clear();
  HostAuth._resolved = false;
  HostAuth._saidNobody = false;
  HostAuth._defaults = Expando<AuthTokenProvider>();
}
