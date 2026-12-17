import 'dart:async';

import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_app_dart/platform_dependencies.dart';
import 'package:firebase_auth/firebase_auth.dart' as flutterfire;
import 'package:firebase_core/firebase_core.dart' as flutterfire;

import 'auth_token_provider.dart';
import 'options.dart';

/// The common case in one call: a `cloud_firestore_dart` instance for a FlutterFire app and its signed-in user.
///
/// ```dart
/// await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
/// final FirebaseFirestore firestore = await FlutterFireBridge.firestore();
/// ```
abstract final class FlutterFireBridge {
  /// The default timeout of [firestore] for the first event of `idTokenChanges()`.
  static const Duration defaultReadyTimeout = Duration(seconds: 5);

  /// The `firebase_app_dart` app with the name and the options of the FlutterFire [app] (default:
  /// `Firebase.app()`), created on the first call and returned by later ones. See [dartAppFor].
  ///
  /// Throws a [StateError] when the `firebase_app_dart` app of that name is the one of another FlutterFire app:
  /// of two apps whose names differ only in surrounding spaces, only the first is served (see [dartAppFor]).
  static FirebaseApp app({
    flutterfire.FirebaseApp? app,
    PlatformDependencies? dependencies,
  }) {
    final flutterfire.FirebaseApp source = app ?? flutterfire.Firebase.app();
    return dartAppFor(source.name, source.options, dependencies: dependencies);
  }

  /// Makes the user of the official `firebase_auth` the default user of the Firestore, Storage and Realtime
  /// Database platform packages of this repository (`cloud_firestore_dart_platform`,
  /// `firebase_storage_dart_platform`, `firebase_database_dart_platform`): a package that was given no
  /// `tokenProviderFor` sends its requests as the user of `FirebaseAuth.instanceFor(app: app)`, through a
  /// [FlutterFireAuthTokenProvider] made for the app when its first product client is made. Call it once at the
  /// start of `main`, before the first use of those products; without it (and without `firebase_auth_dart_platform`,
  /// which registers itself) their requests carry no user.
  ///
  /// ```dart
  /// FlutterFireBridge.useAuthForAdapters();
  /// await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  /// ```
  ///
  /// It works with whatever implements `firebase_auth` on the platform, also `firebase_auth_dart_platform` (on
  /// Linux, say): the last registration before the first use of a product wins, so one `main` serves every
  /// platform.
  ///
  /// [shareUserWithAdapters] is the opt-out: return false for a FlutterFire app whose products send no user.
  /// The unit is the app, not the product; for one product without a user use a second app. The opt-outs add
  /// up: an app that this call or another registration (`FirebaseAuthDart.use`) opted out stays without the
  /// default user, whichever registration came last. A `tokenProviderFor` given to any product package of the
  /// app still applies to all of them: the opt-out keeps the default user away, not a provider of the
  /// application.
  ///
  /// A request issued before the plugin has reported its user waits for that report
  /// ([FlutterFireAuthTokenProvider.ready], up to its `userChangeTimeout`), on the web too, where the stored
  /// session is restored only then. A Firestore **write** issued before it is still queued for no user: await
  /// `FirebaseAuth.instance.authStateChanges().first` before the first write of a start.
  ///
  /// On a `firebase_core` that gives no identity of the app, the provider is not made and the first use of a
  /// product throws its `FirebaseException` (`unsupported-core`, see the constructor of
  /// [FlutterFireAuthTokenProvider]): the requests do not go out without a user instead.
  ///
  /// The provider has no owner: when the FlutterFire app is deleted it closes itself at its next use (see
  /// [FlutterFireAuthTokenProvider]). When the Realtime Database package is the first product used on an app,
  /// the provider sits in its `TokenOnChangeProvider`, and [firestore] and [waitForCurrentUser] throw for that
  /// app (they want a [FlutterFireAuthTokenProvider] in the slot): an app that uses the platform packages does
  /// not need them.
  ///
  /// Throws a [StateError] when one of those products was already used: the source of its user is fixed then.
  static void useAuthForAdapters({
    bool Function(flutterfire.FirebaseApp app)? shareUserWithAdapters,
  }) {
    HostAuth.register(
      (Object hostApp) {
        if (hostApp is! flutterfire.FirebaseApp) {
          throw StateError(
            'FlutterFireBridge was asked for the user of ${hostApp.runtimeType}, which is not a FirebaseApp of '
            'firebase_core.',
          );
        }
        // The FirebaseAuth of the app that exists now, never of an object kept from a deleted one.
        return FlutterFireAuthTokenProvider(
          flutterfire.FirebaseAuth.instanceFor(app: _currentAppOf(hostApp)),
        );
      },
      // Apart from the resolver: it stays when another registration replaces the resolver.
      share: shareUserWithAdapters == null
          ? null
          : (Object hostApp) =>
                hostApp is! flutterfire.FirebaseApp ||
                shareUserWithAdapters(hostApp),
    );
  }

  /// The `cloud_firestore_dart` instance of the database [databaseId] for the FlutterFire [app] (default: `Firebase.app()`),
  /// authenticated as the user of [auth] (default: the `FirebaseAuth` of [app]).
  ///
  /// On the first call for an app it creates the `firebase_app_dart` app with the same name and options
  /// ([dartAppFor]), with a [FlutterFireAuthTokenProvider] for [auth] and [appCheckProvider] (for example a
  /// `FlutterFireAppCheckProvider`) as its token providers. Before it creates the Firestore instance it waits, up
  /// to [readyTimeout], for the plugin to report its user, so that the instance starts with the restored user
  /// instead of switching to it a moment later.
  ///
  /// Later calls return the same instance for the same [databaseId], as `FirebaseFirestore.instanceFor` does; [settings]
  /// and [openDatabase] follow the rules of `FirebaseFirestore.instanceFor`.
  ///
  /// Throws a [StateError] when a `firebase_app_dart` app of that name exists with other options, with a
  /// token provider that is not a [FlutterFireAuthTokenProvider], or with one that is closed (the FlutterFire
  /// app it was made for was deleted): delete that `firebase_app_dart` app first.
  ///
  /// **One `auth` per app.** The provider found in an existing `firebase_app_dart` app is reused only for the
  /// FlutterFire app it was made for: a later call must name the same [auth] as the first (none when the first
  /// had none), and of two FlutterFire apps whose names differ only in surrounding spaces, which share one
  /// `firebase_app_dart` app, only the first is served. Otherwise a [StateError] is thrown and the provider
  /// stays as it is. Before it is reused the provider is also closed when its FlutterFire app has other
  /// options than when the provider was made, and the call then throws the [StateError] of a closed provider.
  /// A provider of [FlutterFireAuthTokenProvider.fromSource] is not checked in either way.
  ///
  /// Throws what the constructor of [FlutterFireAuthTokenProvider] throws when the provider cannot be made: a
  /// `FirebaseException` with the code `unsupported-core` when `firebase_core` gives no identity of the app of
  /// [auth], or `no-app` when that app no longer exists. Nothing is made then: no `firebase_app_dart` app, and
  /// an existing one keeps its providers.
  ///
  /// Also throws a [StateError] when no FlutterFire app of the name of [app] exists now, or when the one that
  /// exists has other options than [app] (it was deleted and created again): pass the current app. Without
  /// [auth], the `FirebaseAuth` is the one of the current app of that name (`Firebase.app(name)`), never of an
  /// [app] object that was deleted.
  static Future<FirebaseFirestore> firestore({
    flutterfire.FirebaseApp? app,
    flutterfire.FirebaseAuth? auth,
    String databaseId = '(default)',
    Settings? settings,
    OpenDatabase? openDatabase,
    PlatformDependencies? dependencies,
    AppCheckTokenProvider? appCheckProvider,
    Duration readyTimeout = defaultReadyTimeout,
  }) async {
    final flutterfire.FirebaseApp source = app ?? flutterfire.Firebase.app();
    final FirebaseApp dartApp;
    FlutterFireAuthTokenProvider? created;
    final FirebaseApp? existing = existingDartApp(source.name);
    if (existing == null) {
      final flutterfire.FirebaseApp current = _currentAppOf(source);
      created = FlutterFireAuthTokenProvider(
        auth ?? flutterfire.FirebaseAuth.instanceFor(app: current),
      );
      try {
        dartApp = dartAppFor(
          source.name,
          source.options,
          dependencies: dependencies,
          authProvider: created,
          appCheckProvider: appCheckProvider,
        );
      } on Object {
        // Nobody holds the provider: it must not go on listening to the FirebaseAuth.
        unawaited(created.dispose());
        rethrow;
      }
    } else {
      final AuthTokenProvider current = existing.authProvider;
      if (identical(current, existing)) {
        // The app has no token provider yet.
        dartApp = dartAppFor(source.name, source.options);
        final flutterfire.FirebaseApp currentApp = _currentAppOf(source);
        // The provider first: when it is refused, the app is left as it was.
        created = FlutterFireAuthTokenProvider(
          auth ?? flutterfire.FirebaseAuth.instanceFor(app: currentApp),
        );
        dartApp.appCheckProvider ??= appCheckProvider;
        dartApp.authProvider = created;
      } else {
        // A provider is reused. In this order: its type; it is of the app asked for; its app still has its
        // options; it is open; the firebase_app_dart app has the options of [source].
        if (current is! FlutterFireAuthTokenProvider) {
          throw StateError(
            'The firebase_app_dart app "${existing.name}" already has the token provider '
            '${current.runtimeType}.',
          );
        }
        // A provider of fromSource has no app: its caller owns the source, and it is reused as it is.
        final String? madeFor = current.appName;
        if (madeFor != null) {
          final String asked = auth?.app.name ?? source.name;
          if (madeFor != asked) {
            // The provider is left as it is: it still serves the app it was made for.
            throw StateError(
              'The token provider of the firebase_app_dart app "${existing.name}" was made for the FlutterFire '
              'app "$madeFor", and this call asks for the user of the FlutterFire app "$asked". A '
              'firebase_app_dart app runs as the user of one FlutterFire app: pass the same auth: as in the '
              'first call of FlutterFireBridge.firestore for this app (none when that call had none). Two '
              'FlutterFire apps whose names differ only in surrounding spaces share one firebase_app_dart app, '
              'and only the first of them can use FlutterFireBridge.firestore.',
            );
          }
          // The provider asks about its own app; nothing is passed in.
          current.closeIfAppChanged();
        }
        if (current.isClosed) {
          throw StateError(
            'The token provider of the firebase_app_dart app "${existing.name}" is closed: the FlutterFire app '
            'it was made for was deleted or has other options by now, or its FirebaseAuth was disposed. Delete '
            'the firebase_app_dart app (FlutterFireBridge.app(app: ...).delete()) and call '
            'FlutterFireBridge.firestore again.',
          );
        }
        dartApp = dartAppFor(source.name, source.options);
        _currentAppOf(source);
      }
    }
    if (created != null) {
      await created.ready.timeout(readyTimeout, onTimeout: () {});
    }
    return FirebaseFirestore.instanceFor(
      app: dartApp,
      databaseId: databaseId,
      settings: settings,
      openDatabase: openDatabase,
    );
  }

  /// The FlutterFire app of the name of [source] that exists now. Throws a [StateError] when there is none, or
  /// when its options are not those of [source]: a `FirebaseAuth` is only ever made for the current app.
  static flutterfire.FirebaseApp _currentAppOf(flutterfire.FirebaseApp source) {
    final String name = source.name;
    final flutterfire.FirebaseApp current;
    try {
      current = flutterfire.Firebase.app(name);
    } on Object {
      throw StateError(
        'No FlutterFire app named "$name" exists: it was deleted. Pass the current app to FlutterFireBridge.',
      );
    }
    if (current.options != source.options) {
      throw StateError(
        'The FlutterFire app "$name" that exists now has other options than the app passed to '
        'FlutterFireBridge: that app was deleted and another created under its name. Pass the current '
        'app.',
      );
    }
    return current;
  }

  /// Completes when the Firestore instances of the FlutterFire [app] (default: `Firebase.app()`) work for the
  /// user that `FirebaseAuth.currentUser` returns now. Call it after a sign-in or a sign-out when the next write
  /// must belong to the new user (see [FlutterFireAuthTokenProvider.waitForCurrentUser]).
  ///
  /// ```dart
  /// await FirebaseAuth.instance.signInAnonymously();
  /// await FlutterFireBridge.waitForCurrentUser();
  /// ```
  ///
  /// Throws a [StateError] when the app was not set up by [firestore] (or has another token provider), or when
  /// its `firebase_app_dart` app is the one of another FlutterFire app (a name that differs only in surrounding
  /// spaces, see [dartAppFor]), and a [TimeoutException] when the plugin does not report the user in time.
  static Future<void> waitForCurrentUser({flutterfire.FirebaseApp? app}) {
    final String name = (app ?? flutterfire.Firebase.app()).name;
    final FirebaseApp? existing = existingDartApp(name);
    if (existing != null) {
      // Before the provider is read: it may be the one of another FlutterFire app.
      checkDartAppIsOf(existing, name, claim: false);
    }
    final AuthTokenProvider? provider = existing?.authProvider;
    if (provider is! FlutterFireAuthTokenProvider) {
      throw StateError(
        'The firebase_app_dart app "$name" has no FlutterFireAuthTokenProvider: create it with '
        'FlutterFireBridge.firestore.',
      );
    }
    return provider.waitForCurrentUser();
  }
}
