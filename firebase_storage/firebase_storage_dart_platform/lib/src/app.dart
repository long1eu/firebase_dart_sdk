import 'dart:async';

import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart' as core;
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart'
    show defaultFirebaseAppName, noAppExists;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;

/// Returns the token provider that the Storage requests of the FlutterFire
/// [app] use, or null for requests without a user.
///
/// See `FirebaseStorageDart.use` for how it is called.
typedef TokenProviderFactory =
    dart_app.AuthTokenProvider? Function(core.FirebaseApp app);

/// Returns the App Check token provider of the Storage requests of the
/// FlutterFire [app], or null for requests without an App Check token.
///
/// See `FirebaseStorageDart.use` for how it is called.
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
/// A provider that [tokenProviderFor] or [appCheckProviderFor] returned serves
/// only the FlutterFire app it was asked for. When there is no app of that
/// name, one is created with the mapped options and those providers, and it
/// is deleted with the FlutterFire app (`FirebaseApp.delete` of
/// `firebase_core`), which closes the clients on it. An existing app of that
/// name (one that another package or the program set up) is used and never
/// deleted here. It keeps the providers it has: only an empty slot gets the
/// one of its factory, which is taken back when the FlutterFire app is
/// deleted, unless somebody replaced it since.
///
/// Throws a [StateError] when an existing app has other options or the
/// FlutterFire app was created again with other options, and
/// `firebase_core`'s `no-app` [core.FirebaseException] when the FlutterFire
/// app no longer exists or its delete has started (also after that delete
/// failed, until one succeeds): no `firebase_app_dart` app is created for it.
/// When a factory throws, the app created for the call is deleted, what the
/// call installed is taken back, and the error goes on.
///
/// A first call that comes while the delete runs cannot tell. The next call
/// for an app created again under the name then takes back what it installed
/// and asks the factories again. The app it created stays listed (another
/// package may use it by then) and goes with that next FlutterFire app.
///
/// The delete of the default FlutterFire app always fails, except on the web:
/// nothing is deleted or taken back when it starts.
dart_app.FirebaseApp dartAppFor(
  core.FirebaseApp app, {
  TokenProviderFactory? tokenProviderFor,
  AppCheckProviderFactory? appCheckProviderFor,
}) {
  // FlutterFire's Firebase.app throws no-app when the app was deleted. The
  // app as it is now goes to the factories: [app] may be the earlier one.
  final core.FirebaseApp current = core.Firebase.app(app.name);
  if (current != app) {
    throw StateError(
      'The Firebase app "${app.name}" was deleted and created again with '
      'other options. The instances of the earlier app are not replaced: use '
      'another app name for the new options, or restart the app.',
    );
  }
  final AppService service = AppService._of(current);
  if (service.disposed) {
    throw noAppExists(app.name);
  }
  final dart_app.FirebaseOptions options = dartOptionsOf(current.options);
  // Firebase.app(name) of firebase_app_dart throws when there is no app, and
  // Firebase.initializeApp is asynchronous: look the app up in the list.
  final dart_app.FirebaseApp? existing = dart_app.Firebase.apps
      .where((dart_app.FirebaseApp candidate) => candidate.name == app.name)
      .firstOrNull;
  if (existing != null && existing.options != options) {
    throw StateError(
      'A firebase_app_dart app named "${app.name}" exists with other '
      'options than the FlutterFire app.',
    );
  }
  if (existing != null && service._asking) {
    // A factory uses Storage: it is not asked again for its own answer.
    return existing;
  }
  final dart_app.FirebaseApp dartApp =
      existing ??
      (service._created = dart_app.FirebaseApp.withOptions(
        options,
        name: app.name,
      ));
  final bool asking = service._asking;
  service._asking = true;
  bool installedAuth = false;
  bool installedAppCheck = false;
  try {
    // An app without a token provider answers authProvider with itself.
    if (identical(dartApp.authProvider, dartApp)) {
      final dart_app.AuthTokenProvider? provider = tokenProviderFor?.call(
        current,
      );
      // Asked again: the factory may have made somebody fill the slot.
      if (provider != null && identical(dartApp.authProvider, dartApp)) {
        service._installsOn(dartApp)._auth = provider;
        dartApp.authProvider = provider;
        installedAuth = true;
      }
    }
    if (dartApp.appCheckProvider == null) {
      final dart_app.AppCheckTokenProvider? provider = appCheckProviderFor
          ?.call(current);
      if (provider != null && dartApp.appCheckProvider == null) {
        service._installsOn(dartApp)._appCheck = provider;
        dartApp.appCheckProvider = provider;
        installedAppCheck = true;
      }
    }
    if (!service.isCurrent) {
      // A factory deleted the FlutterFire app.
      throw noAppExists(app.name);
    }
  } on Object {
    // Not what an earlier call installed: its clients go on.
    service._takeBack(auth: installedAuth, appCheck: installedAppCheck);
    if (existing == null) {
      service._created = null;
      unawaited(dartApp.delete());
    }
    rethrow;
  } finally {
    service._asking = asking;
  }
  return dartApp;
}

/// Registered with a FlutterFire app, as it is until its delete, to be told
/// when that starts: what this package made for that app.
class AppService implements core.FirebaseService {
  AppService._(this._app);

  /// The service of [app] as it is now, registered on the first call.
  factory AppService._of(core.FirebaseApp app) {
    final AppService? registered = app.getService<AppService>();
    if (registered != null) {
      return registered;
    }
    final AppService service = AppService._(app);
    // firebase_core forgets, without disposing it, a service that is
    // registered while the delete of the app runs.
    final AppService? forgotten = _latest[app.name];
    if (forgotten != null) {
      forgotten._takeBack();
      service._created = forgotten._created;
    }
    _latest[app.name] = service;
    app.registerService<AppService>(
      service,
      dispose: (AppService service) => service._dispose(),
    );
    return service;
  }

  /// The service registered last for each name.
  static final Map<String, AppService> _latest = <String, AppService>{};

  final core.FirebaseApp _app;

  /// The app that [dartAppFor] created, null when it found one.
  dart_app.FirebaseApp? _created;

  /// The app that has [_auth] and [_appCheck], if this package installed any.
  dart_app.FirebaseApp? _installed;
  dart_app.AuthTokenProvider? _auth;
  dart_app.AppCheckTokenProvider? _appCheck;

  /// Whether the factories are being asked.
  bool _asking = false;

  /// Whether the delete of the FlutterFire app has started.
  bool disposed = false;

  /// Whether the FlutterFire app is still the one this service was made for.
  bool get isCurrent =>
      !disposed && identical(_app.getService<AppService>(), this);

  /// Throws `firebase_core`'s `no-app` unless [isCurrent].
  void check() {
    if (!isCurrent) {
      throw noAppExists(_app.name);
    }
  }

  AppService _installsOn(dart_app.FirebaseApp app) {
    if (!identical(_installed, app)) {
      _takeBack();
      _installed = app;
    }
    return this;
  }

  /// Empties the slots that still hold what this package installed.
  void _takeBack({bool auth = true, bool appCheck = true}) {
    final dart_app.FirebaseApp? app = _installed;
    if (auth) {
      if (app != null && identical(app.authProvider, _auth)) {
        // An app is its own token provider when it has none.
        app.authProvider = app;
      }
      _auth = null;
    }
    if (appCheck) {
      if (app != null &&
          _appCheck != null &&
          identical(app.appCheckProvider, _appCheck)) {
        app.appCheckProvider = null;
      }
      _appCheck = null;
    }
  }

  Future<void> _dispose() async {
    // firebase_core disposes the services before the delete can fail, and
    // that of the default app always fails, except on the web.
    if (_app.name == defaultFirebaseAppName && !kIsWeb) {
      return;
    }
    disposed = true;
    _takeBack();
    // Not the app of that name, which may be somebody else's by now.
    final dart_app.FirebaseApp? created = _created;
    _created = null;
    await created?.delete();
  }
}

/// Sends the requests of a client while the FlutterFire app it was made for is
/// current, and none after that: the client reads the token providers of its
/// `firebase_app_dart` app at each request, and they may be those of a later
/// FlutterFire app by then.
class AppHttpClient extends http.BaseClient {
  /// Sends with [_inner] while [_service] is current.
  AppHttpClient(this._inner, this._service);

  final http.Client _inner;
  final AppService _service;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    _service.check();
    return _inner.send(request);
  }
}
