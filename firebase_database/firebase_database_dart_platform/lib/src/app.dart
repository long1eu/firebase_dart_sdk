import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart' as core;
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart'
    show defaultFirebaseAppName, noAppExists;
import 'package:flutter/foundation.dart';

/// Returns the token provider that the Realtime Database connection of the
/// FlutterFire [app] authenticates with, or null for a connection without a
/// user.
///
/// See `FirebaseDatabaseDart.use` for how it is called.
typedef TokenProviderFactory =
    dart_app.AuthTokenProvider? Function(core.FirebaseApp app);

/// Returns the App Check token provider of the Realtime Database connection of
/// the FlutterFire [app], or null for a connection without an App Check token.
///
/// See `FirebaseDatabaseDart.use` for how it is called.
typedef AppCheckProviderFactory =
    dart_app.AppCheckTokenProvider? Function(core.FirebaseApp app);

/// The `firebase_app_dart` options for the FlutterFire [options].
///
/// The same mapping as `dartOptionsOf` of `cloud_firestore_dart_platform`, so
/// that the two packages agree on the `firebase_app_dart` app of a FlutterFire
/// app and can share it. An empty optional value becomes null;
/// `recaptchaSiteKey` has no counterpart and is dropped.
dart_app.FirebaseOptions dartOptionsOf(core.FirebaseOptions options) {
  String? optional(String? value) =>
      value == null || value.isEmpty ? null : value;
  return dart_app.FirebaseOptions(
    apiKey: options.apiKey,
    appId: options.appId,
    messagingSenderId: optional(options.messagingSenderId),
    projectId: optional(options.projectId),
    authDomain: optional(options.authDomain),
    databaseURL: optional(options.databaseURL),
    storageBucket: optional(options.storageBucket),
    measurementId: optional(options.measurementId),
    trackingId: optional(options.trackingId),
    deepLinkURLScheme: optional(options.deepLinkURLScheme),
    androidClientId: optional(options.androidClientId),
    iosClientId: optional(options.iosClientId),
    iosBundleId: optional(options.iosBundleId),
    appGroupId: optional(options.appGroupId),
  );
}

/// The `firebase_app_dart` app with the name of the FlutterFire [app].
///
/// An existing app of that name (one that another platform package of this
/// repository or `cloud_firestore_dart_flutterfire` set up) keeps the
/// providers it has; when it has no token provider it gets the one that
/// [tokenProviderFor] returns, and when it has no App Check provider the one
/// that [appCheckProviderFor] returns. Otherwise the app is created with the
/// mapped options and the providers that [tokenProviderFor] and
/// [appCheckProviderFor] return. The token provider of [tokenProviderFor] is
/// installed as a [TokenOnChangeProvider], so that its change events carry
/// the token; a provider that another package installed stays as it is (the
/// Realtime Database connection fetches the token after each change event
/// itself). Throws a [StateError] when an existing app has other options or
/// the FlutterFire app was created again with other options, and
/// `firebase_core`'s `no-app` [core.FirebaseException] when the FlutterFire
/// app no longer exists: no `firebase_app_dart` app is created for a deleted
/// FlutterFire app.
///
/// The app this function created is deleted with its FlutterFire app
/// (`FirebaseApp.delete` of `firebase_core`), which closes its
/// `firebase_database_dart` clients. A FlutterFire app created again under
/// the name, also with the same options, therefore gets a new
/// `firebase_app_dart` app and the factories are asked again: the earlier
/// providers belong to the deleted app (`firebase_auth` disposes the
/// `FirebaseAuth` of a deleted app, and `FirebaseAuth.instanceFor` returns
/// another one for the new app). An app that another package set up is not
/// deleted, and neither is that of the default app outside the web, whose
/// `delete()` always fails.
///
/// While `FirebaseApp.delete` runs, this function throws the same `no-app`
/// exception and creates nothing, although `Firebase.app` still returns the
/// app then: `firebase_core` has disposed the app's services, and forgets
/// what is registered from then on without disposing it, so an app created
/// in that time would stay, with the providers of the deleted app, for a
/// FlutterFire app created again under the name. That holds from the first
/// call of this copy for the FlutterFire app. A first call that comes while
/// the delete runs cannot tell, and creates an app when there is none of the
/// name. Its next call for the name, after that delete, finds that app with
/// the options of the FlutterFire app created again, uses it and deletes it
/// with that app, as one it created for it; the app keeps its first
/// providers. A package that reaches the app created again before then uses
/// the same app, as one that another package set up. The refusal also holds
/// after a delete of another app than the default one failed, until a delete
/// succeeds.
///
/// The name is compared without leading and trailing white space, as
/// `firebase_app_dart` keeps it.
///
/// The Firestore, Storage, Realtime Database, Remote Config and Analytics
/// platform packages of this repository each have a copy of this function
/// that behaves the same.
dart_app.FirebaseApp dartAppFor(
  core.FirebaseApp app, {
  TokenProviderFactory? tokenProviderFor,
  AppCheckProviderFactory? appCheckProviderFor,
}) {
  // FlutterFire's Firebase.app throws no-app when the app was deleted.
  if (core.Firebase.app(app.name) != app) {
    throw StateError(
      'The Firebase app "${app.name}" was deleted and created again with '
      'other options. The instances of the earlier app are not replaced: use '
      'another app name for the new options, or restart the app.',
    );
  }
  // FirebaseApp.delete of firebase_core disposes the services of the app,
  // then awaits the delete of the platform, and only then forgets the
  // services; until then Firebase.app returns the app. A service registered
  // in between is forgotten without being disposed, so nothing is created
  // once this package's service of the app was disposed.
  final _DartAppOfFlutterFireApp? service = app
      .getService<_DartAppOfFlutterFireApp>();
  if (service != null && service.disposed) {
    throw noAppExists(app.name);
  }
  // A service of this package that firebase_core no longer has and did not
  // dispose was registered while a delete of an app of this name ran, and
  // forgotten at its end: nothing deletes the app created with it, so this
  // app takes it over. Not deleted here: another package may use it by now.
  final _DartAppOfFlutterFireApp? earlier = _registered[app.name];
  final dart_app.FirebaseApp? forgotten =
      earlier == null || identical(earlier, service) || earlier.disposed
      ? null
      : earlier.created;
  final dart_app.FirebaseOptions options = dartOptionsOf(app.options);
  // firebase_app_dart keeps a name without leading and trailing white space.
  final String name = app.name.trim();
  // Firebase.app(name) of firebase_app_dart throws when there is no app, and
  // Firebase.initializeApp is asynchronous: look the app up in the list.
  final dart_app.FirebaseApp? existing = dart_app.Firebase.apps
      .where((dart_app.FirebaseApp candidate) => candidate.name == name)
      .firstOrNull;
  if (existing != null) {
    if (existing.options != options) {
      throw StateError(
        'A firebase_app_dart app named "${app.name}" exists with other '
        'options than the FlutterFire app.',
      );
    }
    // An app without a token provider answers authProvider with itself.
    if (identical(existing.authProvider, existing)) {
      _setTokenProvider(existing, tokenProviderFor?.call(app));
    }
    existing.appCheckProvider ??= appCheckProviderFor?.call(app);
    if (service == null) {
      // Registered to be told when the delete of the FlutterFire app starts;
      // the app is deleted with it only when this package created it.
      _register(app, identical(existing, forgotten) ? existing : null);
    }
    return existing;
  }
  final dart_app.FirebaseApp created = dart_app.FirebaseApp.withOptions(
    options,
    name: app.name,
  );
  _setTokenProvider(created, tokenProviderFor?.call(app));
  created.appCheckProvider = appCheckProviderFor?.call(app);
  _register(app, created);
  return created;
}

/// Registers this package's service with the FlutterFire [app]: [created] is
/// the `firebase_app_dart` app to delete with it, null when the app is one
/// that this package found.
void _register(core.FirebaseApp app, dart_app.FirebaseApp? created) {
  // firebase_core disposes the services of an app at the start of its
  // delete(), also when the delete then fails: it always does for the default
  // app, except on the web. Keep the app in that case, and keep using it.
  if (app.name == defaultFirebaseAppName && !kIsWeb) {
    return;
  }
  final String name = app.name;
  final _DartAppOfFlutterFireApp service = _DartAppOfFlutterFireApp(created);
  _registered[name] = service;
  app.registerService<_DartAppOfFlutterFireApp>(
    service,
    dispose: (_DartAppOfFlutterFireApp service) async {
      // First, and without a gap: dartAppFor reads it while the delete runs.
      service.disposed = true;
      if (identical(_registered[name], service)) {
        _registered.remove(name);
      }
      // Nothing when it is deleted already. Not the app of that name: by
      // then it may be one that another package set up.
      await service.created?.delete();
    },
  );
}

/// The service that this package registered last with the FlutterFire app of
/// each name, until it is disposed; also one that `firebase_core` forgot
/// without disposing it.
final Map<String, _DartAppOfFlutterFireApp> _registered =
    <String, _DartAppOfFlutterFireApp>{};

/// Registered with a FlutterFire app for which [dartAppFor] was called, to be
/// told when the delete of that app starts.
class _DartAppOfFlutterFireApp implements core.FirebaseService {
  _DartAppOfFlutterFireApp(this.created);

  /// The `firebase_app_dart` app that [dartAppFor] created for the FlutterFire
  /// app, null when it found one.
  final dart_app.FirebaseApp? created;

  /// Whether `firebase_core` disposed this service: the delete of the
  /// FlutterFire app has started (and is running, or failed).
  bool disposed = false;
}

void _setTokenProvider(
  dart_app.FirebaseApp app,
  dart_app.AuthTokenProvider? provider,
) {
  if (provider != null) {
    app.authProvider = provider is TokenOnChangeProvider
        ? provider
        : TokenOnChangeProvider(provider);
  }
}

/// [provider] with change events that carry the token itself.
///
/// The contract of `AuthTokenChange` in `firebase_app_dart`: an empty token
/// means signed out; any other event means the token or the user changed,
/// and the token is the one [dart_app.AuthTokenProvider.getAccessToken]
/// returns now. Providers differ in what a non-empty event holds:
/// `FirebaseAuthDart.userAuthFor` emits the new ID token,
/// `FlutterFireAuthTokenProvider` of `cloud_firestore_dart_flutterfire` a
/// fixed marker (its source reports the change without the token). The
/// Realtime Database connection sends the event's token to the server at
/// once, so this class answers each non-empty event with the token of
/// [provider]'s `getAccessToken(forceRefresh: false)`, in event order; an
/// empty event passes as it is. When that call says nobody is signed in the
/// event becomes a sign-out; when it fails otherwise the event is dropped
/// with a `debugPrint`, and the connection fetches the token itself at its
/// next connect.
///
/// [uid] and [getAccessToken] are those of [provider].
class TokenOnChangeProvider extends dart_app.AuthTokenProvider {
  /// The provider that answers the change events of [provider] with its
  /// token.
  TokenOnChangeProvider(this.provider);

  /// The provider of the user and the tokens.
  final dart_app.AuthTokenProvider provider;

  @override
  Future<dart_app.GetTokenResult> getAccessToken({
    required bool forceRefresh,
  }) => provider.getAccessToken(forceRefresh: forceRefresh);

  @override
  String? get uid => provider.uid;

  /// The events of [provider], each non-empty one replaced by the current
  /// token (see the class documentation).
  @override
  Stream<dart_app.AuthTokenChange> get onTokenChanged =>
      provider.onTokenChanged.asyncExpand(_withToken);

  Stream<dart_app.AuthTokenChange> _withToken(
    dart_app.AuthTokenChange change,
  ) async* {
    if (change.token.isEmpty) {
      yield change;
      return;
    }
    try {
      final dart_app.GetTokenResult result = await provider.getAccessToken(
        forceRefresh: false,
      );
      yield dart_app.AuthTokenChange(result.token);
    } on dart_app.FirebaseNoSignedInUserException {
      yield const dart_app.AuthTokenChange('');
    } on Object catch (error) {
      debugPrint(
        'firebase_database_dart_platform: the token provider failed after a '
        'token change (${error.runtimeType}); the Realtime Database '
        'connection fetches the token again when it reconnects.',
      );
    }
  }
}
