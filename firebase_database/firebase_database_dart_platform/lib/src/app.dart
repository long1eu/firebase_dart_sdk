import 'dart:async';

import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart' as core;
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart'
    show defaultFirebaseAppName, noAppExists;
import 'package:flutter/foundation.dart';

/// Returns the token provider that the Realtime Database connection of the
/// FlutterFire [app] authenticates with. It must not return null: that throws
/// a [StateError].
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
/// The rule: a `firebase_app_dart` app, its providers and the clients on it
/// serve only the FlutterFire app they were made for.
///
/// When there is no app of that name, one is created with the mapped options
/// and the providers that [tokenProviderFor] and [appCheckProviderFor]
/// return. It carries the FlutterFire app as its `host` (`FirebaseAppHost` of
/// `firebase_app_dart`) and is deleted with it (`FirebaseApp.delete` of
/// `firebase_core`), which closes the clients on it. A FlutterFire app
/// created again under the name, also with the same options, therefore gets
/// a new `firebase_app_dart` app and the factories are asked again: the
/// earlier providers belong to the deleted app (`firebase_auth` disposes the
/// `FirebaseAuth` of a deleted app, and `FirebaseAuth.instanceFor` returns
/// another one for the new app).
///
/// The token provider of [tokenProviderFor] is installed as a
/// [TokenOnChangeProvider] around it, which marks it as installed by this
/// package and passes everything through; a provider that another package
/// installed stays as it is. The Realtime Database connection fetches the
/// token after each change event itself. The provider taken back when the
/// FlutterFire app is deleted is that [TokenOnChangeProvider].
///
/// Without [tokenProviderFor] the token provider is the signed-in user of
/// the auth implementation registered with `HostAuth` of `firebase_app_dart`
/// (`FirebaseAuthDart.use`, `FlutterFireBridge.useAuthForAdapters`), asked
/// with the FlutterFire app wherever the factory would be asked; none when
/// nobody registered or the app opted out there. What it throws goes on like
/// an error of a factory. A [tokenProviderFor] that returns null throws a
/// [StateError], and so does a [tokenProviderFor] that meets an app whose
/// slot holds the default user (another package was used first without a
/// factory): its provider would be ignored and the requests would go as the
/// default user. A default that meets a provider of the application keeps
/// that provider.
///
/// Each factory must return a live provider made for the FlutterFire app it
/// is given. A provider kept from an earlier app of the name (a cache keyed
/// by the name, for example) is disposed or answers for that app's user, and
/// this function cannot tell.
///
/// An existing app of that name without a host, or whose host is this
/// FlutterFire app (one that `FirebaseApp.withOptions`,
/// `cloud_firestore_dart_flutterfire` or another platform package of this
/// repository set up), is used and not deleted here. It keeps the providers
/// it has. When it has no token provider it gets the one that
/// [tokenProviderFor] returns, and when it has no App Check provider the one
/// that [appCheckProviderFor] returns; each is installed with the FlutterFire
/// app as its host (`installAuthProvider`, `installAppCheckProvider`) and
/// taken back when the FlutterFire app is deleted, also when that delete
/// fails, unless somebody replaced it since. A provider in a slot of such an
/// app whose host is gone (`authProviderOutlivedHost`,
/// `appCheckProviderOutlivedHost`) is removed first and the factory is asked.
///
/// An existing app that outlived its host (`outlivedHost`) is deleted, which
/// closes every client on it, also those that another package put on it
/// since, and a new one is created as above.
///
/// Throws a [StateError] when an existing app has other options or the
/// FlutterFire app was created again with other options, and
/// `firebase_core`'s `no-app` [core.FirebaseException] when the FlutterFire
/// app no longer exists: no `firebase_app_dart` app is created for a deleted
/// FlutterFire app. When a factory throws, the app created for the call is
/// deleted, what the call installed on an app it found is taken back, and
/// the error goes on: the next call asks the factories again.
///
/// While `FirebaseApp.delete` runs, this function throws the same `no-app`
/// exception and creates nothing, although `Firebase.app` still returns the
/// app then: `firebase_core` has disposed the app's services, and forgets
/// what is registered from then on without disposing it. That holds from the
/// first call of this copy for the FlutterFire app, and also after a delete
/// of another app than the default one failed, until a delete succeeds. A
/// first call that comes while the delete runs cannot tell, and creates an
/// app when there is none of the name. That app belongs to the FlutterFire
/// app being deleted: it carries that app as its `host`, and the first call
/// of any platform package of this repository for a FlutterFire app created
/// again under the name deletes it, which closes the clients on it, and
/// creates a new one with providers the factories return for the new app.
/// The same goes for a provider that such a call installed on an app it
/// found: the next call of any copy removes it. Until that call, from the end
/// of the delete on, the found app still holds that provider, and code that
/// reads the app directly (not through a copy of this function) gets it:
/// nothing runs at the end of a delete for a service that `firebase_core`
/// forgot. That call does not delete the found app (it has no host): it
/// installs the provider that the factory returns for the new app, which a
/// client of the earlier app still held on the found app may then read. Each
/// platform package keeps its own clients of an earlier app from using it.
/// A client that copied the provider when it was made keeps the one of the
/// window: a `cloud_firestore_dart` instance made then, with its
/// `WriteBatch` and `Transaction` objects, until the next use of the
/// Firestore platform package ends it.
///
/// The app of the default FlutterFire app outside the web has no host, and
/// the providers installed for it have none: `delete()` of that app always
/// fails, after `firebase_core` disposed its services, so nothing is
/// registered for it, its `firebase_app_dart` app is never deleted here and
/// nothing is taken back from it. It keeps its providers after such a
/// delete; one that the delete disposed (that of `firebase_auth`) gives no
/// token from then on, so the requests fail closed instead of going as
/// another user.
///
/// The name is compared without leading and trailing white space, as
/// `firebase_app_dart` keeps it. Two FlutterFire apps whose names differ only
/// there would share one `firebase_app_dart` app and its token providers:
/// while both exist, this function throws a [StateError] for either.
///
/// The Firestore, Storage, Realtime Database and Analytics platform packages
/// of this repository each have a copy of this function:
/// change them together.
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
  // firebase_app_dart keeps a name without leading and trailing white space,
  // so two FlutterFire apps whose names differ only there ("x" and " x") have
  // one firebase_app_dart app, and the second to come would run on the token
  // providers, and so as the user, of the first. Nothing here says for which
  // of them an app that is found was made (the copies of this function share
  // no state): while both exist, neither is served.
  final String trimmedName = app.name.trim();
  for (final core.FirebaseApp other in core.Firebase.apps) {
    if (other.name != app.name && other.name.trim() == trimmedName) {
      throw StateError(
        'The Firebase apps "${app.name}" and "${other.name}" differ only in '
        'leading or trailing white space, which firebase_app_dart does not '
        'keep: they would share one firebase_app_dart app, its token '
        'providers and its user. Give the apps names that differ in more '
        'than white space.',
      );
    }
  }
  // FirebaseApp.delete of firebase_core disposes the services of the app,
  // then awaits the delete of the platform, and only then forgets the
  // services; until then Firebase.app returns the app. A service registered
  // in between is forgotten without being disposed, so nothing is created
  // once this package's service of the app was disposed.
  final _DartAppOfFlutterFireApp? registered = app
      .getService<_DartAppOfFlutterFireApp>();
  if (registered != null && registered.disposed) {
    throw noAppExists(app.name);
  }
  final dart_app.FirebaseOptions options = dartOptionsOf(app.options);
  // firebase_app_dart keeps a name without leading and trailing white space.
  final String name = app.name.trim();
  // Firebase.app(name) of firebase_app_dart throws when there is no app, and
  // Firebase.initializeApp is asynchronous: look the app up in the list.
  dart_app.FirebaseApp? existing = dart_app.Firebase.apps
      .where((dart_app.FirebaseApp candidate) => candidate.name == name)
      .firstOrNull;
  // Made for a FlutterFire app that is gone (in the window of its delete, by
  // any copy of this function): it is not used, whatever is on it by now.
  // Asked once: the answer can change from false to true between two reads.
  if (existing != null && existing.outlivedHost) {
    unawaited(existing.delete());
    existing = null;
  }
  // The service is the host: it exists before the app, so that the app is
  // never listed without it, and before the factories are called.
  final _DartAppOfFlutterFireApp service =
      registered ?? _DartAppOfFlutterFireApp(app.name);
  // firebase_core disposes the services of an app at the start of its
  // delete(), also when the delete then fails: it always does for the default
  // app, except on the web. Nothing is registered for that app, so it has no
  // host: its firebase_app_dart app is kept, and used after such a delete.
  final bool hosted = kIsWeb || app.name != defaultFirebaseAppName;
  final dart_app.FirebaseAppHost? host = hosted ? service : null;
  if (existing == null) {
    final dart_app.FirebaseApp created = dart_app.FirebaseApp.withOptions(
      options,
      name: app.name,
      host: host,
    );
    service.created = created;
    try {
      final dart_app.AuthTokenProvider? provider = _withTokenOnChange(
        _tokenProviderOf(app, tokenProviderFor),
      );
      if (provider != null) {
        created.installAuthProvider(provider, host: host);
        if (tokenProviderFor == null) {
          dart_app.HostAuth.markDefault(created);
        }
      }
      created.installAppCheckProvider(
        appCheckProviderFor?.call(app),
        host: host,
      );
      if (registered == null && hosted) {
        _register(app, service);
      }
    } on Object {
      // Left listed, the app would be taken for one that somebody else set
      // up, by every later call, and nothing would delete it.
      service.created = null;
      if (registered == null) {
        service.past = true;
      }
      unawaited(created.delete());
      rethrow;
    }
    return created;
  }
  if (existing.options != options) {
    throw StateError(
      'A firebase_app_dart app named "${app.name}" exists with other '
      'options than the FlutterFire app.',
    );
  }
  // A provider that a copy of this function installed for a FlutterFire app
  // that is gone (its first call came in the window of that app's delete, so
  // nothing took the provider back) does not serve this one.
  if (existing.authProviderOutlivedHost) {
    existing.authProvider = existing;
  }
  if (existing.appCheckProviderOutlivedHost) {
    existing.appCheckProvider = null;
  }
  // What this function installs on an app that is not the one it created is
  // remembered, to be taken back when the FlutterFire app is deleted.
  final bool found = !identical(existing, service.created);
  try {
    // An app without a token provider answers authProvider with itself.
    if (identical(existing.authProvider, existing)) {
      final dart_app.AuthTokenProvider? provider = _withTokenOnChange(
        _tokenProviderOf(app, tokenProviderFor),
      );
      if (provider != null) {
        if (found) {
          service.installsOn(existing).auth = provider;
        }
        existing.installAuthProvider(provider, host: host);
        if (tokenProviderFor == null) {
          dart_app.HostAuth.markDefault(existing);
        }
      }
    } else if (tokenProviderFor != null &&
        dart_app.HostAuth.isDefault(existing)) {
      // Another package already runs this app as the default user: the
      // provider of this one would be dropped without a word, and its
      // requests would go as that user.
      throw StateError(
        'The Firebase app "${app.name}" already uses the signed-in user of '
        'the registered auth implementation (another platform package was '
        'used first, without tokenProviderFor), and this package was given '
        'a tokenProviderFor. Pass the same tokenProviderFor to every '
        'platform package of the app, or to none.',
      );
    }
    if (existing.appCheckProvider == null) {
      final dart_app.AppCheckTokenProvider? provider = appCheckProviderFor
          ?.call(app);
      if (provider != null) {
        if (found) {
          service.installsOn(existing).appCheck = provider;
        }
        existing.installAppCheckProvider(provider, host: host);
      }
    }
    if (registered == null && hosted) {
      // Registered to be told when the delete of the FlutterFire app starts.
      _register(app, service);
    }
  } on Object {
    if (registered == null) {
      // Nothing will dispose this service: take back now.
      service.past = true;
      _takeBack(service);
    }
    rethrow;
  }
  return existing;
}

/// The token provider to install for [app]: what [tokenProviderFor] returns
/// when the application passed one (null is refused), else the signed-in
/// user of the registered auth implementation (`HostAuth`), which is null
/// when nobody registered or the app opted out.
dart_app.AuthTokenProvider? _tokenProviderOf(
  core.FirebaseApp app,
  TokenProviderFactory? tokenProviderFor,
) {
  if (tokenProviderFor == null) {
    return dart_app.HostAuth.resolve(app);
  }
  return tokenProviderFor(app) ??
      (throw StateError(
        'tokenProviderFor returned null for the Firebase app "${app.name}". '
        'Return a provider, or leave tokenProviderFor out: the default is '
        'the signed-in user of the registered auth implementation, and no '
        'user when there is none.',
      ));
}

/// This package's mark of the FlutterFire [app] as it is now: an object that
/// stays the same from the first [dartAppFor] call for the app until its
/// delete starts, and is another one for an app created again under the name.
/// Null when there is none: [dartAppFor] was not called for the app as it is
/// now, its delete has started, or it is the default app outside the web.
///
/// A platform class remembers it right after its [dartAppFor] call and reuses
/// the client it then made only while [servesStill] says so.
Object? incarnationOf(core.FirebaseApp app) {
  final _DartAppOfFlutterFireApp? service = app
      .getService<_DartAppOfFlutterFireApp>();
  return service == null || service.disposed ? null : service;
}

/// Whether a client that was made on [dartApp] for the FlutterFire app
/// [stored], when [incarnationOf] answered [incarnation], may be used now:
/// the FlutterFire app of that name exists with the same options, this
/// package's mark of it is still [incarnation], and [dartApp] is listed.
/// Never throws. When it is false the caller closes the client, and makes
/// another one on `dartAppFor(Firebase.app(stored.name))` when that app
/// equals [stored].
bool servesStill(
  core.FirebaseApp stored,
  Object? incarnation,
  dart_app.FirebaseApp dartApp,
) {
  final core.FirebaseApp current;
  try {
    current = core.Firebase.app(stored.name);
  } on Object {
    return false;
  }
  return current == stored &&
      identical(incarnationOf(current), incarnation) &&
      dart_app.Firebase.apps.any(
        (dart_app.FirebaseApp candidate) => identical(candidate, dartApp),
      );
}

/// Has [close] called when the delete of the FlutterFire [app] starts, so
/// that the clients of [owner] made for it end with it, also on a
/// `firebase_app_dart` app that is not deleted with it (one that
/// [dartAppFor] found). One [close] for each [owner]: a later call replaces
/// it. What [close] throws is dropped.
///
/// `FirebaseApp.delete` of `firebase_core` awaits the dispose of this
/// package's service, which awaits every [close]: a terminate or a flush that
/// hangs delays the delete.
///
/// Nothing is kept when [dartAppFor] registered nothing for the app (the
/// default app outside the web, which is not deleted). A [close] given while
/// the delete of the app runs is never called, as `firebase_core` forgets
/// what is registered then: the owner sees that with [servesStill] at its
/// next use.
void closeWithApp(
  core.FirebaseApp app,
  Object owner,
  FutureOr<void> Function() close,
) {
  final _DartAppOfFlutterFireApp? service = app
      .getService<_DartAppOfFlutterFireApp>();
  if (service != null && !service.disposed) {
    service.closers[owner] = close;
  }
}

/// Registers [service] with the FlutterFire [app], to be told when the delete
/// of that app starts.
void _register(core.FirebaseApp app, _DartAppOfFlutterFireApp service) {
  service.registered = true;
  app.registerService<_DartAppOfFlutterFireApp>(
    service,
    dispose: (_DartAppOfFlutterFireApp service) async {
      // First, and without a gap: dartAppFor reads it while the delete runs.
      service.disposed = true;
      // Each close is called before anything is awaited.
      final List<Future<void>> closing = <Future<void>>[
        for (final FutureOr<void> Function() close
            in service.closers.values.toList())
          _closed(close),
      ];
      service.closers.clear();
      _takeBack(service);
      // Nothing when it is deleted already. Not the app of that name: by
      // then it may be one that another package set up.
      final dart_app.FirebaseApp? created = service.created;
      service.created = null;
      await created?.delete();
      await Future.wait(closing);
    },
  );
}

Future<void> _closed(FutureOr<void> Function() close) async {
  try {
    await close();
  } on Object {
    // The delete goes on.
  }
}

/// Takes the providers that [dartAppFor] installed on the app it found back
/// from that app (not from the app of that name, which may be another one by
/// now), each slot only while it still holds the provider installed.
void _takeBack(_DartAppOfFlutterFireApp service) {
  final dart_app.FirebaseApp? found = service.found;
  if (found == null) {
    return;
  }
  final dart_app.AuthTokenProvider? auth = service.auth;
  final dart_app.AppCheckTokenProvider? appCheck = service.appCheck;
  service
    ..found = null
    ..auth = null
    ..appCheck = null;
  // An app is its own token provider when it has none.
  if (auth != null && identical(found.authProvider, auth)) {
    found.authProvider = found;
  }
  if (appCheck != null && identical(found.appCheckProvider, appCheck)) {
    found.appCheckProvider = null;
  }
}

/// Registered with a FlutterFire app for which [dartAppFor] was called, to be
/// told when the delete of that app starts; also the host of the
/// `firebase_app_dart` app and the providers made for that FlutterFire app.
class _DartAppOfFlutterFireApp
    implements core.FirebaseService, dart_app.FirebaseAppHost {
  _DartAppOfFlutterFireApp(this.name);

  /// The name of the FlutterFire app.
  final String name;

  /// The `firebase_app_dart` app that [dartAppFor] created for the FlutterFire
  /// app and deletes with it; null when it found one.
  dart_app.FirebaseApp? created;

  /// The app that [dartAppFor] found and installed [auth] or [appCheck] on.
  dart_app.FirebaseApp? found;

  /// The token provider installed last on [found], null when none was.
  dart_app.AuthTokenProvider? auth;

  /// The App Check provider installed last on [found], null when none was.
  dart_app.AppCheckTokenProvider? appCheck;

  /// What [closeWithApp] was given, by owner.
  final Map<Object, FutureOr<void> Function()> closers =
      Map<Object, FutureOr<void> Function()>.identity();

  /// Whether [dartAppFor] registered this service with `firebase_core`.
  bool registered = false;

  /// Whether `firebase_core` disposed this service: the delete of the
  /// FlutterFire app has started (and is running, or failed).
  bool disposed = false;

  /// Whether [isCurrent] answered false once, or the [dartAppFor] call that
  /// made this service failed: it answers false from then on.
  bool past = false;

  /// This record, for a provider about to be installed on [app]: what was
  /// installed on another app before is taken back first.
  _DartAppOfFlutterFireApp installsOn(dart_app.FirebaseApp app) {
    if (!identical(found, app)) {
      _takeBack(this);
      found = app;
    }
    return this;
  }

  /// Whether the FlutterFire app is still the one this service was made for:
  /// `firebase_core` did not dispose it and still holds it. A service
  /// registered while a delete ran is forgotten at the end of that delete,
  /// with no call. True while [dartAppFor] is setting up (the factories it
  /// calls may ask); never true again after it was false.
  @override
  bool get isCurrent {
    if (past || disposed) {
      return false;
    }
    if (!registered) {
      return true;
    }
    bool current;
    try {
      current = identical(
        core.Firebase.app(name).getService<_DartAppOfFlutterFireApp>(),
        this,
      );
    } on Object {
      current = false;
    }
    if (!current) {
      past = true;
    }
    return current;
  }
}

/// [provider] as this package installs it: in a [TokenOnChangeProvider],
/// unless it is one already; null for null.
dart_app.AuthTokenProvider? _withTokenOnChange(
  dart_app.AuthTokenProvider? provider,
) => provider == null || provider is TokenOnChangeProvider
    ? provider
    : TokenOnChangeProvider(provider);

/// [provider] as this package installs it: every member is [provider]'s.
///
/// The contract of `AuthTokenChange` in `firebase_app_dart`: an empty token
/// means signed out; any other event means the token or the user changed,
/// and may hold a placeholder in place of the token
/// (`FlutterFireAuthTokenProvider` of `cloud_firestore_dart_flutterfire`
/// emits a fixed marker). The Realtime Database connection takes a non-empty
/// event as a signal only: inside the event it compares [uid] with the user
/// of the credential it holds and sends `unauth` when they differ, then it
/// fetches the token with [getAccessToken] and sends that.
///
/// For this the connection must get each event in the step in which the user
/// changes, so [onTokenChanged] is the stream of [provider] itself: nothing
/// is held back, replaced or dropped. Up to 0.2.3 this class answered each
/// non-empty event with the fetched token, which delivered the event after
/// the fetch, or never when the fetch failed; until then the connection kept
/// the credential of the earlier user.
class TokenOnChangeProvider extends dart_app.AuthTokenProvider {
  /// [provider], installed by this package.
  TokenOnChangeProvider(this.provider);

  /// The provider of the user, the tokens and the change events.
  final dart_app.AuthTokenProvider provider;

  @override
  Future<dart_app.IdTokenResult> getAccessToken({required bool forceRefresh}) =>
      provider.getAccessToken(forceRefresh: forceRefresh);

  @override
  String? get uid => provider.uid;

  /// The stream of [provider], as it is: an event reaches a listener of this
  /// stream in the same synchronous step as a listener of [provider]'s.
  @override
  Stream<dart_app.AuthTokenChange> get onTokenChanged =>
      provider.onTokenChanged;
}
