// File created by
// Lung Razvan <long1eu>
// on 16/09/2018

import 'dart:async';
import 'dart:convert';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_app_dart/src/firebase_options.dart'
    show checkAndroidIdentity;
import 'package:firebase_app_dart/internal.dart';
import 'package:firebase_app_dart/src/platform_dependencies.dart';
import 'package:meta/meta.dart';
import 'package:rxdart/rxdart.dart';

/// The name of the default app, `[DEFAULT]`.
const String defaultFirebaseAppName = '[DEFAULT]';

/// The FlutterFire entry point: creates and finds [FirebaseApp]s by name.
///
/// [initializeApp] is the asynchronous twin of [FirebaseApp.withOptions], with the shape of
/// FlutterFire's `Firebase.initializeApp`; [app] and [apps] look the apps up.
///
/// ```dart
/// import 'package:firebase_app_dart/firebase_app_dart.dart';
///
/// Future<void> main() async {
///   final FirebaseApp app = await Firebase.initializeApp(
///     options: const FirebaseOptions(
///       apiKey: '<YOUR_API_KEY>',
///       appId: '1:1234567890:dart:example',
///       projectId: 'my-project',
///     ),
///   );
///   print(identical(Firebase.app(), app)); // true
/// }
/// ```
abstract final class Firebase {
  /// Creates the app called [name] (default: the default app) with [options] and
  /// [dependencies], like [FirebaseApp.withOptions].
  ///
  /// When an app with this name exists, it is returned if [options] is null or equal to its
  /// options; otherwise this throws a [FirebaseException] with the code `duplicate-app`. A new app
  /// needs [options]: without them this throws a [FirebaseException] with the code `no-options`
  /// (FlutterFire reads them from the platform files there; these packages have no such files).
  static Future<FirebaseApp> initializeApp({
    String? name,
    FirebaseOptions? options,
    PlatformDependencies? dependencies,
  }) async {
    final String appName = FirebaseApp._normalize(
      name ?? defaultFirebaseAppName,
    );
    final FirebaseApp? existing = FirebaseApp._instances[appName];
    if (existing != null) {
      if (options == null || options == existing.options) {
        return existing;
      }
      throw DuplicateAppException(
        'A Firebase App named "$appName" already exists with other options.',
      );
    }
    if (options == null) {
      throw FirebaseException(
        plugin: 'core',
        code: 'no-options',
        message:
            'Firebase.initializeApp needs options to create the app "$appName".',
      );
    }
    return FirebaseApp.withOptions(
      options,
      name: appName,
      dependencies: dependencies,
    );
  }

  /// The app called [name] (leading and trailing white space is ignored); the default app when
  /// [name] is omitted.
  ///
  /// Throws a [FirebaseException] with the code `no-app`, whose message lists the names of the
  /// existing apps, if there is no app with this name (it was not created, or it was deleted).
  static FirebaseApp app([String name = defaultFirebaseAppName]) {
    final FirebaseApp? firebaseApp =
        FirebaseApp._instances[FirebaseApp._normalize(name)];
    if (firebaseApp != null) {
      return firebaseApp;
    }
    final List<String> availableAppNames = FirebaseApp._getAllAppNames();
    final String availableAppNamesMessage = availableAppNames.isNotEmpty
        ? ' Available app names: ${availableAppNames.join(', ')}.'
        : '';
    throw NoAppException(
      'No Firebase App named "$name" exists.$availableAppNamesMessage',
    );
  }

  /// The apps that exist now (created and not deleted), in the order they were created.
  ///
  /// The list is a copy: changing it does not create or delete apps.
  static List<FirebaseApp> get apps =>
      List<FirebaseApp>.from(FirebaseApp._instances.values);
}

/// The incarnation of a host app (for example a FlutterFire app) that a [FirebaseApp], or a
/// provider on one, was made for. For host bindings: packages that create a [FirebaseApp] for an
/// app of another framework and delete it with that app. An app you create yourself needs none.
///
/// The host app can be deleted and created again under the same name while the [FirebaseApp]
/// made for the first one is still listed. The binding that makes the app implements this and
/// passes it to [FirebaseApp.withOptions] as `host` (and to [FirebaseApp.installAuthProvider] and
/// [FirebaseApp.installAppCheckProvider] for a provider it puts on an app it found), and every
/// binding asks [FirebaseApp.outlivedHost] before it uses an app it found.
abstract interface class FirebaseAppHost {
  /// Whether the host app is still the one this object was made for: must be false once it was
  /// deleted, also when another one was created under its name. A reader can trust it only as far as
  /// its implementer.
  ///
  /// Once this is false it must stay false: a host never becomes current again, a host app
  /// created again under the name has a host object of its own. The answer can still change
  /// between two reads (from true to false), so a reader asks [FirebaseApp.outlivedHost] once for
  /// each decision and acts on that one answer.
  ///
  /// Read synchronously, possibly often, and it should not throw. If it throws, the readers of
  /// this package ([FirebaseApp.outlivedHost], [FirebaseApp.authProviderOutlivedHost],
  /// [FirebaseApp.appCheckProviderOutlivedHost]) take that as "not current". It may look other
  /// apps up, but must not ask those three readers about the app it is the host of.
  bool get isCurrent;
}

/// Whether [host] is set and no longer current. A host that cannot answer is not current: the
/// caller is about to decide whether to trust an app or a provider, so an error must not read as
/// "still fine".
bool _outlived(FirebaseAppHost? host) {
  if (host == null) {
    return false;
  }
  try {
    return !host.isCurrent;
  } on Object catch (_) {
    return true;
  }
}

/// The entry point of the Firebase SDKs: a named set of [FirebaseOptions] shared by the Firebase
/// services of one project.
///
/// Create one with [FirebaseApp.withOptions]. The app created without a name is the default app,
/// returned by [FirebaseApp.instance]; apps created with a `name` are returned by `Firebase.app`.
/// Each name can be used by one app at a time: [delete] an app to free its name.
///
/// The app also connects the services to the platform they run on. It implements
/// `PlatformDependencies`: every member ([onNetworkConnected], [storage], [authProvider],
/// [appCheckProvider], ...) answers with the value of the `dependencies` passed to
/// [FirebaseApp.withOptions], or with a default when there are none. Firestore reads
/// [authProvider] when it is created, so set it before you create the Firestore instance of the
/// app; Firestore reads [appCheckProvider] at each request (see there for the services that read
/// it once).
///
/// [host], [outlivedHost] and the `install...Provider` methods are for host bindings (see
/// [FirebaseAppHost]); an app that nobody gave a host works without them.
///
/// ```dart
/// import 'package:firebase_app_dart/firebase_app_dart.dart';
///
/// void main() {
///   final FirebaseApp app = FirebaseApp.withOptions(
///     const FirebaseOptions(
///       apiKey: '<YOUR_API_KEY>',
///       appId: '1:1234567890:dart:example',
///       projectId: 'my-project',
///     ),
///   );
///   print(app.name); // [DEFAULT]
///   print(identical(FirebaseApp.instance, app)); // true
///
///   final FirebaseApp other = FirebaseApp.withOptions(
///     const FirebaseOptions(
///       apiKey: '<YOUR_API_KEY>',
///       appId: '1:1234567890:dart:other',
///       projectId: 'other-project',
///     ),
///     name: 'other',
///   );
///   print(identical(Firebase.app('other'), other)); // true
/// }
/// ```
class FirebaseApp with _PlatformDependenciesMixin {
  FirebaseApp._(
    this._name,
    this._options,
    this._dependencies,
    this._dataCollectionDefaultEnabled,
    this.host,
  );

  /// Creates the app called [name] with [options] and registers it, so that `Firebase.app` (and,
  /// for the default app, [instance]) returns it. `Firebase.initializeApp` does the same, with the
  /// shape of FlutterFire.
  ///
  /// * [name] defaults to [defaultFirebaseAppName], which makes this the default app. Leading and trailing
  ///   white space is removed, so `' tool '` and `'tool'` are the same app.
  /// * [dependencies] connect the app to its platform (storage, connectivity, token providers).
  ///   Without them the app keeps its data in memory, reports the network as connected and the
  ///   app as in the foreground, and has no token providers. They are read once, here.
  /// * The value of [isAutomaticDataCollectionEnabled] is read from the storage of [dependencies]
  ///   (default `true`).
  /// * [host] is for host bindings (see [FirebaseAppHost]): the incarnation of the host app this
  ///   app is made for. It can only be given here, so the app is never listed without it. It is
  ///   not asked anything during this call.
  ///
  /// Throws an [ArgumentError] if `options.appId` is empty or an Android field of
  /// `options` is malformed (see [FirebaseOptions.apiKeyHeaders]), and a [StateError] if an app
  /// with this name exists (and was not deleted).
  factory FirebaseApp.withOptions(
    FirebaseOptions options, {
    PlatformDependencies? dependencies,
    String name = defaultFirebaseAppName,
    FirebaseAppHost? host,
  }) {
    final String normalizedName = _normalize(name);

    // The const constructor of [FirebaseOptions] only checks this with an
    // assert, which a release build skips.
    if (options.appId.isEmpty) {
      throw ArgumentError.value(
        options.appId,
        'options.appId',
        'appId must be set.',
      );
    }
    checkAndroidIdentity(options);
    if (_instances.containsKey(normalizedName)) {
      throw DuplicateAppException(
        'FirebaseApp name $normalizedName already exists!',
      );
    }

    final LocalStorage? storage = dependencies?.storage;
    final String dataCollectionDefaultEnabled =
        storage?.get(_dataCollectionDefaultEnabledPreferenceKey) ?? 'true';
    final FirebaseApp firebaseApp = FirebaseApp._(
      normalizedName,
      options,
      dependencies,
      dataCollectionDefaultEnabled == 'true',
      host,
    ).._initPlatformDependencies();
    _instances[normalizedName] = firebaseApp;
    return firebaseApp;
  }

  /// The default app: the one created by [FirebaseApp.withOptions] without a name.
  ///
  /// Throws a [StateError] if there is none (it was not created, or it was deleted).
  static FirebaseApp get instance {
    final FirebaseApp? defaultApp = _instances[defaultFirebaseAppName];
    if (defaultApp == null) {
      throw NoAppException(
        'Default FirebaseApp is not initialized. Make sure to call Firebase.initializeApp() or FirebaseApp.withOptions() first.',
      );
    }

    return defaultApp;
  }

  static final Map<String, FirebaseApp> _instances = <String, FirebaseApp>{};
  static const String _dataCollectionDefaultEnabledPreferenceKey =
      'firebase_data_collection_default_enabled';

  final String _name;
  final FirebaseOptions _options;
  @override
  final PlatformDependencies? _dependencies;

  final StreamController<bool> _dataCollectionChangeSink =
      StreamController<bool>.broadcast();
  final StreamController<String> _deleteSink =
      StreamController<String>.broadcast();

  bool _automaticResourceManagementEnabled = false;
  bool _deleted = false;
  bool _dataCollectionDefaultEnabled;

  /// The incarnation of the host app (for example a FlutterFire app) this app was made for; null
  /// (the default) when it was made for none.
  ///
  /// For host bindings: the `host` given to [FirebaseApp.withOptions] by the code that created
  /// this app for a host app. It never changes. Nothing in this package acts on it: the app stays
  /// listed and usable, and [delete] does not clear it. Reading it works after [delete].
  ///
  /// Compare hosts with `identical`. Two [FirebaseApp]s are `==` when they have the same name, so
  /// `==` on the apps says nothing about which host an app was made for.
  final FirebaseAppHost? host;

  /// Whether this app was made for a [host] and that host says it is no longer current: what is on
  /// the app (providers, clients, cached data) then belongs to an earlier host app. A
  /// binding that finds such an app deletes it and creates a new one instead of using it.
  ///
  /// False for an app with no [host]. Asks [FirebaseAppHost.isCurrent] at each read and does not
  /// remember the answer; when that throws, this is true. Never throws, also after [delete].
  ///
  /// False does not mean that the app can be used: an app with no host, or whose host is still
  /// current, can have been deleted. A reader that holds an app (instead of having just looked it
  /// up) also checks that it is still the listed one, `identical(Firebase.app(name), app)`.
  bool get outlivedHost => _outlived(host);

  /// Emits the new value every time [setAutomaticDataCollectionEnabled] changes it. A broadcast
  /// stream that does not replay: it does not emit the current value when you listen. It closes
  /// when the app is deleted.
  Stream<bool> get onDataCollectionChange => _dataCollectionChangeSink.stream;

  /// Emits the [name] of this app when [delete] is called, once, and then closes. A broadcast
  /// stream; it does not replay: listen before [delete].
  ///
  /// `cloud_firestore_dart` listens to it and shuts down the Firestore instances of the app.
  Stream<String> get onDeleteApp => _deleteSink.stream;

  /// The name of this app: [defaultFirebaseAppName] for the default app.
  ///
  /// Throws a [StateError] after [delete].
  String get name {
    _checkNotDeleted();
    return _name;
  }

  /// The options this app was created with.
  ///
  /// Throws a [StateError] after [delete].
  FirebaseOptions get options {
    _checkNotDeleted();
    return _options;
  }

  /// Deletes this app: it is removed from `Firebase.apps`, [onDeleteApp] emits its name, and reading its
  /// [name] or [options] afterwards throws a [StateError]. Deleting twice is a no-op.
  ///
  /// The name is free again: [FirebaseApp.withOptions] can create a new app with it.
  /// `cloud_firestore_dart` shuts down the Firestore instances of a deleted app; it does not wait
  /// for that, so call `terminate()` on them yourself when you need to know when they are done.
  ///
  /// The providers and the hosts ([host], [authProviderHost], [appCheckProviderHost]) stay as they
  /// are, so [outlivedHost] keeps answering for code that still holds the app.
  ///
  /// The app is deleted when the call returns; the future completes right away.
  Future<void> delete() {
    if (!_deleted) {
      _deleted = true;
      _instances.remove(_name);
      _deleteSink.add(_name);
      _deleteSink.close();
      _dataCollectionChangeSink.close();
    }
    return Future<void>.value();
  }

  /// Kept from the original project; no service of this repository reads it. Disabled by default.
  ///
  /// When the setting changes while [onBackgroundChanged] says the app is in the background,
  /// [onBackgroundChanged] emits again (`true` when [enabled], `false` otherwise).
  ///
  /// Throws a [StateError] after [delete]. The setting changes before the call returns; the future
  /// completes right away.
  // Published API; batch B/C.
  // ignore: avoid_positional_boolean_parameters
  Future<void> setAutomaticResourceManagementEnabled(bool enabled) {
    _checkNotDeleted();

    if (_automaticResourceManagementEnabled != enabled) {
      _automaticResourceManagementEnabled = enabled;

      final bool inBackground = onBackgroundChanged.value;
      if (enabled && inBackground) {
        onBackgroundChanged.add(true);
      } else if (!enabled && inBackground) {
        onBackgroundChanged.add(false);
      }
    }
    return Future<void>.value();
  }

  /// Whether automatic data collection is enabled. Read by `firebase_ai_dart`: it sends the app id
  /// to Firebase AI Logic only while this is true.
  ///
  /// The initial value is the one stored by [setAutomaticDataCollectionEnabled] in the [storage] of
  /// the platform dependencies, or `true`. It does not come from
  /// [FirebaseOptions.dataCollectionEnabled].
  ///
  /// Throws a [StateError] after [delete].
  bool get isAutomaticDataCollectionEnabled {
    _checkNotDeleted();
    return _dataCollectionDefaultEnabled;
  }

  /// Enables or disables automatic data collection (see [isAutomaticDataCollectionEnabled]).
  ///
  /// A change is written to [storage] under the key `firebase_data_collection_default_enabled`
  /// and emitted by [onDataCollectionChange]; setting the current value does nothing.
  ///
  /// Throws a [StateError] after [delete]. The future completes when the value is stored.
  // Published API; batch B/C.
  // ignore: avoid_positional_boolean_parameters
  Future<void> setAutomaticDataCollectionEnabled(bool enabled) {
    _checkNotDeleted();
    if (_dataCollectionDefaultEnabled != enabled) {
      _dataCollectionDefaultEnabled = enabled;
      final Future<void> stored = storage.set(
        _dataCollectionDefaultEnabledPreferenceKey,
        '$enabled',
      );
      _dataCollectionChangeSink.add(enabled);
      return stored;
    }
    return Future<void>.value();
  }

  void _checkNotDeleted() {
    if (_deleted) {
      throw AppDeletedException('FirebaseApp was deleted');
    }
  }

  /// Whether this is the default app (its name is [defaultFirebaseAppName]).
  @visibleForTesting
  bool get isDefaultApp => defaultFirebaseAppName == name;

  /// A key derived from the [name] and the application id of this app, for data that a service
  /// stores per app. Same as [getPersistenceKeyFor].
  ///
  /// Throws a [StateError] after [delete].
  String get persistenceKey {
    return getPersistenceKeyFor(name, options.appId);
  }

  /// Forgets every app without deleting it. For tests only.
  @visibleForTesting
  static void clearInstancesForTest() {
    // TODO(long1eu): also delete, once functionality is implemented.
    _instances.clear();
  }

  /// The [persistenceKey] of the app called [name] with [appId]: both, base64url encoded
  /// without padding, joined by `+`. Works for an app that was deleted.
  static String getPersistenceKeyFor(String name, String appId) {
    final String encodedName = base64Url
        .encode(utf8.encode(name))
        .replaceAll('=', '');
    final String encodedApplicationId = base64Url
        .encode(utf8.encode(appId))
        .replaceAll('=', '');

    return '$encodedName+$encodedApplicationId';
  }

  static List<String> _getAllAppNames() {
    final List<String> allAppNames = <String>[];
    for (final FirebaseApp app in _instances.values) {
      allAppNames.add(app.name);
    }

    allAppNames.sort();
    return allAppNames;
  }

  /// Normalizes the app name.
  static String _normalize(String name) {
    return name.trim();
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FirebaseApp &&
          runtimeType == other.runtimeType &&
          _name == other._name;

  @override
  int get hashCode => _name.hashCode * 31;

  @override
  String toString() {
    return (ToStringHelper(runtimeType) //
          ..add('name', name)
          ..add('options', options))
        .toString();
  }
}

// ignore_for_file: close_sinks
mixin _PlatformDependenciesMixin
    implements PlatformDependencies, LocalStorage, AuthTokenProvider {
  final Map<String, String> _map = <String, String>{};

  PlatformDependencies? get _dependencies;

  BehaviorSubject<bool>? _onBackgroundChanged;
  BehaviorSubject<bool>? _onNetworkConnected;
  HeaderBuilder? _headersBuilder;
  LocalStorage? _storage;
  AuthTokenProvider? _authProvider;
  AppCheckTokenProvider? _appCheckProvider;
  FirebaseAppHost? _authProviderHost;
  FirebaseAppHost? _appCheckProviderHost;

  void _initPlatformDependencies() {
    // Without platform dependencies the defaults are created once, so that
    // everything that listens (or adds) works on the same subject.
    _onBackgroundChanged =
        _dependencies?.onBackgroundChanged ??
        BehaviorSubject<bool>.seeded(false);
    _onNetworkConnected =
        _dependencies?.onNetworkConnected ?? BehaviorSubject<bool>.seeded(true);
    _headersBuilder = _dependencies?.headersBuilder;
    _storage = _dependencies?.storage;
    _authProvider = _dependencies?.authProvider;
    _appCheckProvider = _dependencies?.appCheckProvider;
  }

  /// Emits `true` when the app goes to the background and `false` when it comes back.
  ///
  /// The subject of the platform dependencies, read once when the app was created; without
  /// dependencies a subject of its own, seeded with `false`. No service of this repository reads
  /// it.
  @override
  BehaviorSubject<bool> get onBackgroundChanged {
    return _onBackgroundChanged!;
  }

  /// Emits `true` when the device has a network connection and `false` when it lost it.
  ///
  /// The subject of the platform dependencies, read once when the app was created; without
  /// dependencies a subject of its own, seeded with `true`. `cloud_firestore_dart` listens to it
  /// (skipping the current value): a `true` restarts failed streams at once instead of after their
  /// backoff.
  @override
  BehaviorSubject<bool> get onNetworkConnected {
    return _onNetworkConnected!;
  }

  /// The `headersBuilder` of the platform dependencies, or one that returns no headers. No
  /// service of this repository calls it.
  @override
  // ignore: prefer_function_declarations_over_variables
  HeaderBuilder get headersBuilder {
    return _headersBuilder ?? () async => <String, String>{};
  }

  /// The storage of the platform dependencies, or this app itself, which keeps the values in
  /// memory ([get] and [set]).
  @override
  LocalStorage get storage {
    return _storage ?? this;
  }

  /// Where Firestore gets the token it sends with each request: the provider set with the
  /// [authProvider] setter or by the platform dependencies, else this app itself, which has no
  /// user ([getAccessToken] throws). Firestore recognises the app and sends its requests without a
  /// token.
  @override
  AuthTokenProvider get authProvider {
    return _authProvider ?? this;
  }

  /// Replaces the token provider, for example with a `FirebaseUserAuth` or an
  /// `OAuthTokenProvider` of `package:firebase_auth_providers_dart`.
  ///
  /// Set it before the Firestore instance of this app is created: Firestore reads it once. The
  /// setter asks [provider] for a token right away (`forceRefresh: true`) to warm it up; an error
  /// of that request is ignored here, and surfaces when a service asks for a token.
  ///
  /// A provider set here has no host: [authProviderHost] is null afterwards, whatever it was and
  /// whatever [provider] is. A host binding uses [installAuthProvider] instead. So does code that
  /// wraps the provider it read, or sets it again: the wrapped provider is still the one of that
  /// host, and this setter would hide that. Carry the host over:
  /// `app.installAuthProvider(wrapper, host: app.authProviderHost)`.
  set authProvider(AuthTokenProvider provider) => installAuthProvider(provider);

  /// Sets [provider] as the [authProvider] together with the [host] it was made for, in one step:
  /// both are in place before [provider] is asked for its first token (the warm-up of the
  /// [authProvider] setter), and no reader sees the new provider with the previous host.
  ///
  /// For host bindings (see [FirebaseAppHost]): a binding that puts a provider on an app it did
  /// not create passes its own host, so that any binding that later finds the app can tell, with
  /// [authProviderOutlivedHost], that the provider belongs to a host app that is gone. Without
  /// [host] this is the [authProvider] setter. When [provider] is this app itself (the way to
  /// take a provider back: the app has none then), [host] is not kept.
  ///
  /// A [provider] whose `getAccessToken` throws synchronously makes this throw, after both were
  /// written: the provider and its host are installed then. A caller that must not fail wraps the
  /// call. What [provider] does to this slot during that first request (another install, the
  /// setter) stays: this method writes nothing after it.
  void installAuthProvider(
    AuthTokenProvider provider, {
    FirebaseAppHost? host,
  }) {
    _authProvider = provider;
    _authProviderHost = identical(provider, this) ? null : host;
    // Warm up the token; a failing provider must not become an unhandled
    // asynchronous error here, callers see it when they ask for a token.
    provider
        .getAccessToken(forceRefresh: true)
        .then<void>((GetTokenResult _) {}, onError: (Object _) {});
  }

  /// The host that the current [authProvider] was installed for with [installAuthProvider]; null
  /// when it was set in any other way (the [authProvider] setter, the platform dependencies) or
  /// the app has none. It changes only together with the provider.
  FirebaseAppHost? get authProviderHost => _authProviderHost;

  /// Whether the [authProvider] was installed for a host that is no longer current
  /// ([authProviderHost] is set and its [FirebaseAppHost.isCurrent] is false or throws): the
  /// provider belongs to a host app that is gone and must not serve another one. A binding that
  /// sees this takes the provider back with `app.authProvider = app` before it installs its own.
  ///
  /// Nothing in this package removes the provider. Never throws.
  bool get authProviderOutlivedHost => _outlived(_authProviderHost);

  /// The App Check token source, or null when the app has none (the default).
  ///
  /// Firestore sends its token in the `x-firebase-appcheck` header of every request, and
  /// `FirebaseUserAuth` of `package:firebase_auth_providers_dart` in `X-Firebase-AppCheck`.
  @override
  AppCheckTokenProvider? get appCheckProvider => _appCheckProvider;

  /// Replaces the App Check token source; null removes it. `FirebaseUserAuth` and the Realtime
  /// Database read it once, when they are created: set it before. Firestore and the other services
  /// read it at each request.
  ///
  /// A provider set here has no host: [appCheckProviderHost] is null afterwards, whatever it was
  /// and whatever [provider] is. A host binding uses [installAppCheckProvider] instead. So does
  /// code that wraps the provider it read, or sets it again: carry the host over with
  /// `app.installAppCheckProvider(wrapper, host: app.appCheckProviderHost)`.
  set appCheckProvider(AppCheckTokenProvider? provider) =>
      installAppCheckProvider(provider);

  /// Sets [provider] as the [appCheckProvider] together with the [host] it was made for, in one
  /// step. The App Check twin of [installAuthProvider]; without [host] it is the
  /// [appCheckProvider] setter. With a null [provider] the slot is empty and [host] is not kept.
  void installAppCheckProvider(
    AppCheckTokenProvider? provider, {
    FirebaseAppHost? host,
  }) {
    _appCheckProvider = provider;
    _appCheckProviderHost = provider == null ? null : host;
  }

  /// The host that the current [appCheckProvider] was installed for with
  /// [installAppCheckProvider]; null when it was set in any other way or the app has none. It
  /// changes only together with the provider.
  FirebaseAppHost? get appCheckProviderHost => _appCheckProviderHost;

  /// Whether the [appCheckProvider] was installed for a host that is no longer current (see
  /// [authProviderOutlivedHost]). A binding that sees this removes the provider with
  /// `app.appCheckProvider = null` before it installs its own. Never throws.
  bool get appCheckProviderOutlivedHost => _outlived(_appCheckProviderHost);

  // LocalStorage implementation

  /// The value stored in memory under [key], or null. Used when the app has no platform
  /// dependencies with a storage of their own; read [storage] instead of calling this.
  @override
  String? get(String key) {
    return _map[key];
  }

  /// Stores [value] in memory under [key]; null removes it. Used when the app has no platform
  /// dependencies with a storage of their own; use [storage] instead of calling this.
  @override
  Future<void> set(String key, String? value) async {
    if (value == null) {
      _map.remove(key);
    } else {
      _map[key] = value;
    }
  }

  // AuthTokenProvider implementation

  /// Always throws a [StateError]: the app is the token provider of last resort, which has no
  /// user. Call `authProvider.getAccessToken` instead.
  @override
  Future<GetTokenResult> getAccessToken({required bool forceRefresh}) async {
    throw StateError('No AuthTokenProvider has been set on this app.');
  }

  /// Always throws a [StateError] (see [getAccessToken]). Read `authProvider.uid` instead.
  @override
  String get uid =>
      throw StateError('No AuthTokenProvider has been set on this app.');

  /// An empty stream (see [getAccessToken]). Listen to `authProvider.onTokenChanged` instead.
  @override
  Stream<AuthTokenChange> get onTokenChanged =>
      const Stream<AuthTokenChange>.empty();
}
