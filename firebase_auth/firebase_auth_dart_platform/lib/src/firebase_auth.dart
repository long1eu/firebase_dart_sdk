import 'dart:async';

import 'package:_flutterfire_app_binding/_flutterfire_app_binding.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    as dart_auth;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart'
    show noAppExists;
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:http/http.dart' as http;

import 'package:firebase_auth_dart_platform/src/multi_factor.dart';
import 'package:firebase_auth_dart_platform/src/phone.dart';

import 'convert.dart';
import 'oauth_provider.dart';
import 'storage.dart';
import 'user.dart';

/// Returns the storage of the session of the FlutterFire [app] (see
/// `FirebaseAuthDart.use`).
typedef AuthStorageFactory = dart_auth.AuthStorage Function(FirebaseApp app);

/// Returns the loopback providers of the FlutterFire [app] (see
/// `FirebaseAuthDart.use`).
typedef OAuthProvidersFactory =
    Iterable<dart_auth.OAuthLoopbackProvider> Function(FirebaseApp app);

/// [providers] by their Firebase provider id; throws an [ArgumentError] naming
/// [argument] when two have the same id.
Map<String, dart_auth.OAuthLoopbackProvider> providersById(
  Iterable<dart_auth.OAuthLoopbackProvider> providers,
  String argument,
) {
  final Map<String, dart_auth.OAuthLoopbackProvider> byId =
      <String, dart_auth.OAuthLoopbackProvider>{};
  for (final dart_auth.OAuthLoopbackProvider provider in providers) {
    if (byId.containsKey(provider.providerId)) {
      throw ArgumentError.value(
        provider.providerId,
        argument,
        'has two providers with this id',
      );
    }
    byId[provider.providerId] = provider;
  }
  return Map<String, dart_auth.OAuthLoopbackProvider>.unmodifiable(byId);
}

/// What `FirebaseAuthDart.use` configures; read when the instance of an app is
/// created.
class DartAuthConfig {
  /// A configuration; every field left out keeps the default.
  const DartAuthConfig({
    this.storageFor,
    this.httpClient,
    this.oauthProviders = const <String, dart_auth.OAuthLoopbackProvider>{},
    this.oauthProvidersFor,
    this.presenter,
    this.appVerification,
    this.recaptchaEnterprise,
  });

  /// Makes the storage of the signed-in user of an app; null keeps the default
  /// storage.
  final AuthStorageFactory? storageFor;

  /// The HTTP client of the requests to the Auth backend; null uses a client of
  /// its own.
  final http.Client? httpClient;

  /// The providers of `signInWithProvider` and its link and reauthenticate
  /// variants, by Firebase provider id (`google.com`, `github.com`, ...).
  final Map<String, dart_auth.OAuthLoopbackProvider> oauthProviders;

  /// The providers of one app, added to [oauthProviders] for that app; a
  /// provider here replaces the one of [oauthProviders] with the same id.
  final OAuthProvidersFactory? oauthProvidersFor;

  /// Runs the browser flow of a provider sign-in; the client's default
  /// (the presenter of the environment that the flow ranks best: the system
  /// browser on a desktop) when null.
  final dart_auth.SecurePresenter? presenter;

  /// The proof of the phone requests; see `DartFirebaseAuth.appVerification`.
  final dart_auth.AppVerification? appVerification;

  /// The reCAPTCHA Enterprise token source of the clients; on the web
  /// `inPageRecaptchaEnterprise()` when null, elsewhere none.
  final dart_auth.RecaptchaEnterpriseVerification? recaptchaEnterprise;
}

/// The implementation of [FirebaseAuthPlatform] on top of
/// `FirebaseAuth` of `firebase_auth_providers_dart`: one client per
/// FlutterFire app.
///
/// The instance registered as [FirebaseAuthPlatform.instance] has no app; the
/// official `firebase_auth` asks it for the instance of each app
/// ([delegateFor]).
class DartFirebaseAuth extends FirebaseAuthPlatform {
  /// The instance without an app, for [FirebaseAuthPlatform.instance].
  DartFirebaseAuth()
    : _client = null,
      _config = const DartAuthConfig(),
      _oauthProviders = const <String, dart_auth.OAuthLoopbackProvider>{},
      _identity = null,
      _options = null,
      super();

  DartFirebaseAuth._(
    FirebaseApp app,
    this._client,
    this._config,
    this._oauthProviders,
    this._identity,
  ) : _options = app.options,
      super(appInstance: app);

  /// The configuration of the instances created from now on.
  static DartAuthConfig config = const DartAuthConfig();

  static final Map<String, DartFirebaseAuth> _instances =
      <String, DartFirebaseAuth>{};

  /// Whether the instance of an app exists, after which [config] no longer
  /// changes anything for that app.
  static bool get anyStarted => _instances.isNotEmpty;

  /// The instance of the app of [app]'s name, created on first use
  /// (`firebase_auth` asks for it at the first call on
  /// `FirebaseAuth.instanceFor(app: app)`). Its client starts to restore the
  /// stored session at once, in the background: [currentUser] is null until
  /// that has finished, and `authStateChanges()` waits for it, so code that
  /// needs the restored user at start awaits `authStateChanges().first`.
  ///
  /// An instance serves one app only. It is built from the app that
  /// `firebase_core` has under that name now (its options, its storage, its
  /// providers), also when [app] is an object kept from an earlier app of the
  /// name, and it remembers that app ([AppIdentity]). Once that app is
  /// deleted, or deleted and made again, the instance is retired: it and its
  /// client have no user, and the next call here makes a new instance for the
  /// new app.
  ///
  /// The instance of the name is returned again only for an app with the
  /// options its client was built from; with other options it is retired
  /// (its `client` throws `no-app`) and a new one is made. That check is
  /// here only: an instance something already holds is checked by its
  /// identity alone until the next call here for the name.
  ///
  /// Every instance has the identity of its app, or it is not made:
  ///
  /// - Throws a [FirebaseException] with the code `no-app` when
  ///   `firebase_core` has no app of that name (it was deleted, or [app] is a
  ///   fake that was never initialized).
  /// - Throws a [FirebaseException] with the code `unsupported-core` when
  ///   `firebase_core` has the app but gives no identity of it: its `app()`
  ///   returns a new object at each call and there is no JavaScript app of
  ///   the name (a fake core, or a `firebase_core_web` this version does not
  ///   know); or the app that would identify it has another name or other
  ///   options than the app `Firebase.app` returned (a replaced
  ///   `FirebasePlatform.instance`, or a fake core next to a JavaScript app of
  ///   the name).
  /// - Anything else `Firebase.app` throws is rethrown as it is.
  ///
  /// In each case nothing is made, and `storageFor` and `oauthProvidersFor`
  /// are not called.
  static DartFirebaseAuth forApp(FirebaseApp app) {
    final String name = app.name;
    final FirebaseApp current;
    try {
      current = Firebase.app(name);
    } on Object catch (e) {
      // firebase_core cannot say which app the name has now, so the instance
      // there is ends if its own lookup agrees, and none is made from [app].
      _instances[name]?._retireIfStale();
      if (e is FirebaseException &&
          (e.code == 'no-app' || e.code == 'not-initialized')) {
        throw noAppExists(name);
      }
      rethrow;
    }
    final DartFirebaseAuth? existing = _instances[name];
    if (existing != null) {
      if (!existing._retireIfStale()) {
        if (existing._options == current.options) {
          return existing;
        }
        // Its identity follows an app that is not the one of Firebase (see
        // AppIdentity.firstOf), or a core changed the options of the app
        // object it keeps: it was made for an earlier app of the name with
        // other options, and is not the instance of this one.
        existing._retire();
      }
    }
    // Before anything is read from the configuration or created, and before
    // the client, which asks it from its first read on. Throws when there is
    // no identity to take, or when it is not the identity of [current].
    final AppIdentity identity = AppIdentity.of(
      name,
      current.options,
      plugin: 'firebase_auth',
      package: 'firebase_auth_dart_platform',
      made: 'an auth instance',
    );
    // Read first: a duplicate id throws before anything is created.
    final Map<String, dart_auth.OAuthLoopbackProvider> providers =
        <String, dart_auth.OAuthLoopbackProvider>{
          ...config.oauthProviders,
          ...providersById(
            config.oauthProvidersFor?.call(current) ??
                const <dart_auth.OAuthLoopbackProvider>[],
            'oauthProvidersFor',
          ),
        };
    final dart_auth.AuthStorage storage =
        config.storageFor?.call(current) ?? defaultStorage();
    final FallbackStorage persistent = FallbackStorage(storage);
    final FallbackStorage? session = sessionStorageFor(
      web: kIsWeb,
      customStorage: config.storageFor != null,
    );
    final String key = storageKeyOf(current);
    DartFirebaseAuth? made;
    final dart_auth.FirebaseAuth userAuth = dart_auth.FirebaseAuth(
      apiKey: current.options.apiKey,
      appId: current.options.appId,
      // So that an API key limited to the app works.
      // FlutterFire's options have no Android values: setAndroidApp does.
      apiKeyHeaders: dart_app.FirebaseOptions(
        apiKey: current.options.apiKey,
        appId: current.options.appId,
        iosBundleId: current.options.iosBundleId,
      ).apiKeyHeaders,
      storage: persistent,
      sessionStorage: session,
      persistence: initialPersistence(session: session, key: key),
      storageKey: key,
      httpClient: config.httpClient,
      recaptchaEnterprise:
          config.recaptchaEnterprise ??
          (kIsWeb ? inPageRecaptchaEnterprise() : null),
      // The client asks at each read of its user and before each token and
      // event; at the first false it disposes itself, so a client that
      // something else holds (a token provider) never serves the next app of
      // the name. The instance leaves the map first.
      isCurrent: () {
        if (identity.isCurrent) {
          return true;
        }
        made?._unpublish();
        return false;
      },
    );
    // The error of a failed restore (an unreadable storage) reaches
    // authStateReady(); the app starts signed out.
    unawaited(userAuth.restore().catchError((Object _) {}));
    return _instances[name] = made = DartFirebaseAuth._(
      current,
      userAuth,
      config,
      Map<String, dart_auth.OAuthLoopbackProvider>.unmodifiable(providers),
      identity,
    );
  }

  /// The key of the session of [app] in its storage, the one `forApp` of
  /// `FirebaseAuth` uses: two apps keep two sessions in one file.
  static String storageKeyOf(FirebaseApp app) =>
      'firebase_auth_providers_dart:${app.options.apiKey}:${app.name}';

  /// The client. Its storages: the storage of the app (memory after a failed
  /// write) for LOCAL; on the web when the app passed no `storageFor`, the
  /// `sessionStorage` of the tab with memory behind it for SESSION (see
  /// `sessionStorageFor`), elsewhere memory; and memory for NONE.
  final dart_auth.FirebaseAuth? _client;
  final DartAuthConfig _config;

  /// The loopback providers of this instance's app: those of `use`'s
  /// `oauthProviders` and `oauthProvidersFor`, by provider id.
  final Map<String, dart_auth.OAuthLoopbackProvider> _oauthProviders;
  final Expando<DartUser> _users = Expando<DartUser>();

  /// The platform app this instance was made for. Null only for the
  /// instance without an app, which has no client.
  final AppIdentity? _identity;

  /// The options its client was built from, read once when it was made: the
  /// app object can be one a core changes later. Null with [_identity].
  final FirebaseOptions? _options;

  /// Takes this instance out of the instances by name, when it is the one
  /// there.
  void _unpublish() {
    final String name = app.name;
    if (identical(_instances[name], this)) {
      _instances.remove(name);
    }
  }

  /// Retires this instance when the app of its name is no longer the one it
  /// was made for, and says whether it did: the instance leaves the map
  /// first, then its client is disposed (it has no user from then on; what
  /// the dispose throws is dropped).
  bool _retireIfStale() {
    final AppIdentity? identity = _identity;
    if (identity == null || identity.isCurrent) {
      return false;
    }
    _retire();
    return true;
  }

  /// Retires this instance whatever its identity says, and ends the
  /// identity: [client] throws `no-app` from now on.
  void _retire() {
    _identity?.end();
    _unpublish();
    _client?.dispose().ignore();
  }

  /// The client of this instance's app.
  ///
  /// Throws a [FirebaseException] with the code `no-app` once the app this
  /// instance was made for is deleted, also when another app of the name
  /// exists by then: the instance is retired.
  dart_auth.FirebaseAuth get client {
    final dart_auth.FirebaseAuth? userAuth = _client;
    if (userAuth == null) {
      throw StateError(
        'This is the registered instance of firebase_auth_dart_platform, '
        'which has no app: use FirebaseAuth.instanceFor(app: ...).',
      );
    }
    if (_retireIfStale()) {
      throw FirebaseException(
        plugin: 'firebase_auth',
        code: 'no-app',
        message:
            "The Firebase app '${app.name}' that this FirebaseAuth was made "
            'for has been deleted. Use FirebaseAuth.instanceFor(app: ...) '
            'with the new app. When that throws this error too, the '
            'FirebaseAuth of the name was first used while an app of the '
            'name was being deleted, and firebase_auth keeps it: the name '
            'has no FirebaseAuth until the program restarts.',
      );
    }
    return userAuth;
  }

  /// The [client] while [uid] is its signed-in user. Throws `no-current-user`
  /// once another user (or nobody) is signed in, like the native
  /// implementations.
  dart_auth.FirebaseAuth clientFor(String uid) {
    final dart_auth.FirebaseAuth userAuth = client;
    if (userAuth.uid != uid) {
      throw noCurrentUser();
    }
    return userAuth;
  }

  /// The user of the interface for [user], the same object for the same
  /// snapshot of the client.
  DartUser? userOf(dart_auth.User? user) {
    if (user == null) {
      return null;
    }
    // A UserCredential of the client is a copy of its user; use the user.
    final dart_auth.User source = user is dart_auth.UserCredential
        ? user.user!
        : user;
    return _users[source] ??= DartUser(this, source);
  }

  /// The result of a sign-in, link or reauthentication of the client.
  DartUserCredential resultOf(dart_auth.UserCredential result) =>
      DartUserCredential(
        auth: this,
        additionalUserInfo: additionalUserInfoOf(result.additionalUserInfo),
        credential: credentialOf(result.credential),
        user: userOf(result.user),
      );

  /// The loopback provider registered for [provider]'s id, with the scopes
  /// and custom parameters of [provider] added to its own (the parameters of
  /// [provider] win over those of the registered provider).
  ///
  /// Throws `unimplemented` when no provider is registered for that id and on
  /// the web, where the loopback flow does not exist, and
  /// `operation-not-supported-in-this-environment` (the code the client gives
  /// a flow without a presenter) on a platform without a default browser
  /// launcher (Android, iOS) when `use` got no `presenter`.
  dart_auth.OAuthLoopbackProvider loopbackProviderFor(
    String member,
    AuthProvider provider,
  ) {
    if (kIsWeb) {
      throw unimplemented(member, noLoopbackOnWeb);
    }
    if (_config.presenter == null &&
        !_systemBrowserPlatforms.contains(defaultTargetPlatform)) {
      throw FirebaseAuthException(
        code: 'operation-not-supported-in-this-environment',
        message: '$member: $noPresenter',
      );
    }
    final dart_auth.OAuthLoopbackProvider? registered =
        _oauthProviders[provider.providerId];
    if (registered == null) {
      throw unimplemented(member, noProviderFlowFor(provider.providerId));
    }
    final (List<String> scopes, Map<String, String> parameters) =
        oauthRequestOf(provider);
    if (scopes.isEmpty && parameters.isEmpty) {
      return registered;
    }
    return registered.copyWith(
      scopes: <String>{...registered.scopes, ...scopes}.toList(),
      customParameters: <String, String>{
        ...registered.customParameters,
        ...parameters,
      },
    );
  }

  /// Where the client opens the system browser without a `presenter`.
  static const Set<TargetPlatform> _systemBrowserPlatforms = <TargetPlatform>{
    TargetPlatform.macOS,
    TargetPlatform.linux,
    TargetPlatform.windows,
  };

  /// The presenter of the provider flows passed to `FirebaseAuthDart.use`.
  dart_auth.SecurePresenter? get presenter => _config.presenter;

  /// Set by `setSettings(appVerificationDisabledForTesting: true)`.
  bool _appVerificationDisabled = false;

  /// The proof the phone requests of this app carry: none after
  /// `setSettings(appVerificationDisabledForTesting: true)`, or with the Auth
  /// emulator when `FirebaseAuthDart.use` got no `appVerification` (the
  /// emulator does not check it); else the `appVerification` of `use`, by
  /// default the reCAPTCHA v2 page of the client, shown by the `presenter` of
  /// `use` (the system browser on a desktop when there is none).
  dart_auth.AppVerification get appVerification => appVerificationWith(null);

  /// [appVerification], except that a [DartInPageRecaptchaVerifier] the app
  /// passed ([verifier], on the web) gives the reCAPTCHA v2 token when
  /// `FirebaseAuthDart.use` got no `appVerification`. Without either, the
  /// default reCAPTCHA v2 flow of the client runs in the app's page on the
  /// web (an invisible widget), in the system browser elsewhere.
  dart_auth.AppVerification appVerificationWith(
    RecaptchaVerifierFactoryPlatform? verifier,
  ) {
    final dart_auth.AppVerification? configured = _config.appVerification;
    if (_appVerificationDisabled ||
        (configured == null && client.emulatorConfig != null)) {
      return const dart_auth.AppVerification.none();
    }
    if (configured != null) {
      return configured;
    }
    if (verifier is DartInPageRecaptchaVerifier) {
      return verifier.appVerification;
    }
    return dart_auth.AppVerification.recaptchaV2Loopback(presenter: presenter);
  }

  // ---- plumbing ----

  @override
  FirebaseAuthPlatform delegateFor({required FirebaseApp app}) => forApp(app);

  /// The initial values come from a native plugin; the client has its own.
  @override
  FirebaseAuthPlatform setInitialValues({
    InternalUserDetails? currentUser,
    String? languageCode,
  }) => this;

  /// Called by `firebase_auth` when its app is deleted: closes the client. The
  /// session stays in the storage.
  @override
  Future<void> dispose() async {
    final dart_auth.FirebaseAuth? userAuth = _client;
    if (userAuth == null) {
      return;
    }
    if (identical(_instances[app.name], this)) {
      _instances.remove(app.name);
    }
    await userAuth.dispose();
  }

  /// The signed-in user. Null until the stored session has been restored,
  /// which starts when this instance is created: await
  /// `authStateChanges().first` for the user at start.
  @override
  UserPlatform? get currentUser => userOf(client.currentUser);

  /// Ignored: the signed-in user is the client's. Only the method channel
  /// implementation sets it.
  @override
  set currentUser(UserPlatform? userPlatform) {}

  /// Ignored: the streams follow the client.
  @override
  void sendAuthChangesEvent(String appName, UserPlatform? userPlatform) {}

  @override
  String? get tenantId => _client == null ? null : client.tenantId;

  @override
  set tenantId(String? tenantId) => client.tenantId = tenantId;

  @override
  String? get languageCode => client.languageCode;

  @override
  Future<void> setLanguageCode(String? languageCode) =>
      client.setLanguageCode(languageCode);

  /// What the client takes for the emulator at [host] and [port]. A [host] that
  /// starts with `http://` or `https://` keeps the scheme and takes [port], as
  /// in `firebase_auth_web`; one with user info, a path, a query or a fragment
  /// is passed on as it is, and the client refuses it.
  static String _emulatorAddress(String host, int port) {
    final Uri? url = Uri.tryParse(host);
    if (url != null && (url.isScheme('http') || url.isScheme('https'))) {
      if (url.userInfo.isNotEmpty ||
          (url.path.isNotEmpty && url.path != '/') ||
          url.hasQuery ||
          url.hasFragment) {
        return host;
      }
      final String name = url.host.contains(':') ? '[${url.host}]' : url.host;
      return '${url.scheme}://$name:$port';
    }
    return host.contains(':') && !host.startsWith('[')
        ? '[$host]:$port'
        : '$host:$port';
  }

  /// Call it first, before anything else is done with the instance, as the
  /// documentation of `firebase_auth` says. [host] may start with `http://` or
  /// `https://` (an emulator behind an HTTPS proxy). The client throws
  /// `emulator-config-failed` once the instance was used (a request, a
  /// sign-out, a change of the persistence), and for a restored session of the
  /// real service that refreshes at once that can be right after the first
  /// `await`. A session is bound to the backend that issued it: the stored
  /// session of the real service is not restored for the emulator, nor sent
  /// to it, and is left in the storage. Completes once the client has read the
  /// storage again for the emulator (`authStateReady`; a failed read leaves
  /// the app signed out, as at start). A bad host is `argument-error`.
  @override
  Future<void> useAuthEmulator(String host, int port) => guard(this, () async {
    final dart_auth.FirebaseAuth userAuth = client;
    userAuth.useAuthEmulator(_emulatorAddress(host, port));
    try {
      await userAuth.authStateReady();
    } on Object catch (_) {
      // As at start: the app starts signed out.
    }
  });

  /// [Persistence.NONE] keeps the session in memory only (until the process
  /// ends); [Persistence.LOCAL] and [Persistence.INDEXED_DB] in the storage of
  /// the app (by default the secure store, and on the web IndexedDB, else
  /// `localStorage`, else memory). [Persistence.SESSION] keeps it in the
  /// `sessionStorage` of the tab on the web when the app passed no
  /// `storageFor`, and in memory otherwise (see `persistenceOf`). The client
  /// moves the current session to the new place (its `setPersistence`): it
  /// is written there first, then deleted from the old place. A tab reloaded
  /// after SESSION starts on its `sessionStorage` (see `initialPersistence`),
  /// so calling SESSION again at start keeps the session.
  @override
  Future<void> setPersistence(Persistence persistence) {
    final dart_auth.FirebaseAuth userAuth = client;
    return guard(
      this,
      () => userAuth.setPersistence(persistenceOf(persistence)),
    );
  }

  /// [appVerificationDisabledForTesting] sends the phone requests without a
  /// proof ([appVerification]), for the test phone numbers of a project and
  /// the emulator. The other settings are for the Android test number
  /// auto-retrieval, the reCAPTCHA flow of Android and the iOS keychain, and
  /// are ignored.
  @override
  Future<void> setSettings({
    bool appVerificationDisabledForTesting = false,
    String? userAccessGroup,
    bool migrateCurrentUser = false,
    String? phoneNumber,
    String? smsCode,
    bool? forceRecaptchaFlow,
  }) async {
    _appVerificationDisabled = appVerificationDisabledForTesting;
  }

  // ---- streams ----

  @override
  Stream<UserPlatform?> authStateChanges() =>
      client.authStateChanges().map(userOf);

  @override
  Stream<UserPlatform?> idTokenChanges() => client.idTokenChanges().map(userOf);

  /// Like `firebase_auth` on the other platforms: the current user when it
  /// is listened to, then one event per sign-in or sign-out, per new ID token
  /// (a refresh) and per change of the user's data.
  ///
  /// It merges the client's [idTokenChanges] and `userChanges()`. One change
  /// of the client (a sign-in, a sign-out, an update that returns a new ID
  /// token) emits the same user object, or null, on both, before the next
  /// timer event: the second of the two is dropped. A refresh emits on
  /// [idTokenChanges] only and a change of the user's data without a new token
  /// on `userChanges()` only, so each of them is one event too.
  @override
  Stream<UserPlatform?> userChanges() {
    final dart_auth.FirebaseAuth userAuth = client;
    // Not paused with the listener: this controller buffers instead, so that
    // the two events of one change still arrive together.
    late final StreamController<UserPlatform?> controller;
    final List<StreamSubscription<dart_auth.User?>> subscriptions =
        <StreamSubscription<dart_auth.User?>>[];
    // The events each stream delivered in the current turn, not yet matched
    // by the other stream.
    final List<dart_auth.User?> fromTokens = <dart_auth.User?>[];
    final List<dart_auth.User?> fromUsers = <dart_auth.User?>[];
    Timer? endOfTurn;

    void on(
      dart_auth.User? user,
      List<dart_auth.User?> mine,
      List<dart_auth.User?> other,
    ) {
      final int match = other.indexWhere(
        (dart_auth.User? u) => identical(u, user),
      );
      if (match >= 0) {
        other.removeAt(match);
        return;
      }
      mine.add(user);
      endOfTurn ??= Timer(Duration.zero, () {
        endOfTurn = null;
        fromTokens.clear();
        fromUsers.clear();
      });
      controller.add(userOf(user));
    }

    controller = StreamController<UserPlatform?>(
      sync: true,
      onListen: () {
        subscriptions
          ..add(
            userAuth.idTokenChanges().listen(
              (dart_auth.User? user) => on(user, fromTokens, fromUsers),
              onError: controller.addError,
            ),
          )
          ..add(
            userAuth.userChanges().listen(
              (dart_auth.User? user) => on(user, fromUsers, fromTokens),
              onError: controller.addError,
            ),
          );
      },
      onCancel: () async {
        endOfTurn?.cancel();
        await Future.wait(<Future<void>>[
          for (final StreamSubscription<dart_auth.User?> s in subscriptions)
            s.cancel(),
        ]);
      },
    );
    return controller.stream;
  }

  // ---- sign-in ----

  @override
  Future<UserCredentialPlatform> signInAnonymously() =>
      guard(this, () async => resultOf(await client.signInAnonymously()));

  @override
  Future<UserCredentialPlatform> createUserWithEmailAndPassword(
    String email,
    String password,
  ) => guard(
    this,
    () async => resultOf(
      await client.createUserWithEmailAndPassword(
        email: email,
        password: password,
      ),
    ),
  );

  @override
  Future<UserCredentialPlatform> signInWithEmailAndPassword(
    String email,
    String password,
  ) => guard(
    this,
    () async => resultOf(
      await client.signInWithEmailAndPassword(email: email, password: password),
    ),
  );

  @override
  Future<UserCredentialPlatform> signInWithCustomToken(String token) => guard(
    this,
    () async => resultOf(await client.signInWithCustomToken(token)),
  );

  @override
  Future<UserCredentialPlatform> signInWithCredential(
    AuthCredential credential,
  ) => guard(
    this,
    () async => resultOf(
      await client.signInWithCredential(clientCredentialOf(credential)),
    ),
  );

  @override
  Future<UserCredentialPlatform> signInWithEmailLink(
    String email,
    String emailLink,
  ) => guard(
    this,
    () async => resultOf(
      await client.signInWithEmailLink(email: email, emailLink: emailLink),
    ),
  );

  @override
  bool isSignInWithEmailLink(String emailLink) =>
      client.isSignInWithEmailLink(emailLink);

  @override
  Future<void> signOut() => guard(this, () => client.signOut());

  // ---- email actions ----

  @override
  Future<void> sendPasswordResetEmail(
    String email, [
    ActionCodeSettings? actionCodeSettings,
  ]) => guard(
    this,
    () => client.sendPasswordResetEmail(
      email: email,
      actionCodeSettings: actionCodeSettingsOf(actionCodeSettings),
    ),
  );

  @override
  Future<void> sendSignInLinkToEmail(
    String email,
    ActionCodeSettings actionCodeSettings,
  ) => guard(
    this,
    () => client.sendSignInLinkToEmail(
      email: email,
      actionCodeSettings: actionCodeSettingsOf(actionCodeSettings)!,
    ),
  );

  @override
  Future<void> applyActionCode(String code) =>
      guard(this, () => client.applyActionCode(code));

  @override
  Future<ActionCodeInfo> checkActionCode(String code) => guard(
    this,
    () async => actionCodeInfoOf(await client.checkActionCode(code)),
  );

  @override
  Future<void> confirmPasswordReset(String code, String newPassword) => guard(
    this,
    () => client.confirmPasswordReset(code: code, newPassword: newPassword),
  );

  @override
  Future<String> verifyPasswordResetCode(String code) =>
      guard(this, () => client.verifyPasswordResetCode(code));

  @override
  Future<List<String>> fetchSignInMethodsForEmail(String email) =>
      guard(this, () => client.fetchSignInMethodsForEmail(email));

  /// Signs in through the system browser and a loopback redirect, with the
  /// `OAuthLoopbackProvider` passed to `FirebaseAuthDart.use` for the id of
  /// [provider]; the scopes and custom parameters of [provider] are added to
  /// its request. Throws `unimplemented` for a provider id that was not
  /// passed.
  @override
  Future<UserCredentialPlatform> signInWithProvider(AuthProvider provider) =>
      guard(this, () async {
        final dart_auth.OAuthLoopbackProvider loopback = loopbackProviderFor(
          'signInWithProvider',
          provider,
        );
        return resultOf(
          await client.signInWithOAuthLoopback(loopback, presenter: presenter),
        );
      });

  // ---- not available: see the README ----

  @override
  Future<UserCredentialPlatform> signInWithPopup(AuthProvider provider) async =>
      throw unimplemented('signInWithPopup', noBrowserFlow);

  @override
  Future<void> signInWithRedirect(AuthProvider provider) async =>
      throw unimplemented('signInWithRedirect', noBrowserFlow);

  @override
  Future<UserCredentialPlatform> getRedirectResult() async =>
      throw unimplemented('getRedirectResult', noBrowserFlow);

  /// Reads the reCAPTCHA Enterprise configuration of the project (or of the
  /// tenant) through the client (`FirebaseAuth.initializeRecaptchaConfig`):
  /// the requests the project protects then carry a token of the
  /// `recaptchaEnterprise` source of `FirebaseAuthDart.use` (on the web, by
  /// default, reCAPTCHA Enterprise in the app's page).
  @override
  Future<void> initializeRecaptchaConfig() =>
      guard(this, () => client.initializeRecaptchaConfig());

  // ---- phone ----

  /// Sends the SMS code to [phoneNumber] with the proof of
  /// [appVerificationWith] [applicationVerifier] and returns a
  /// [ConfirmationResultPlatform] whose `confirm` signs in with the code. The
  /// verifier gives the token only on the web, where it renders into the page
  /// (see `DartRecaptchaVerifierFactory`).
  @override
  Future<ConfirmationResultPlatform> signInWithPhoneNumber(
    String phoneNumber,
    RecaptchaVerifierFactoryPlatform applicationVerifier,
  ) => guard(this, () async {
    final dart_auth.FirebaseAuth userAuth = client;
    final String verificationId = await userAuth.verifyPhoneNumber(
      phoneNumber,
      appVerification: appVerificationWith(applicationVerifier),
    );
    return DartConfirmationResult(
      this,
      verificationId,
      userAuth.signInWithCredential,
    );
  });

  /// Sends an SMS code with the proof of [appVerification]: to [phoneNumber]
  /// for a sign-in; to [phoneNumber] for an enrolment when
  /// [multiFactorSession] comes from `User.multiFactor.getSession()`; to the
  /// factor [multiFactorInfo] when it is the session of a
  /// `MultiFactorResolver` (a single SMS factor is picked without
  /// [multiFactorInfo]).
  ///
  /// [codeSent] gets the verification id (and no resending token: send again
  /// to resend), [verificationFailed] every error, and
  /// [codeAutoRetrievalTimeout] the verification id after [timeout].
  /// [verificationCompleted] is never called: there is no instant verification
  /// and no automatic reading of the SMS outside Android, so the user types the
  /// code in. [forceResendingToken] and [autoRetrievedSmsCodeForTesting] are
  /// ignored.
  @override
  Future<void> verifyPhoneNumber({
    String? phoneNumber,
    PhoneMultiFactorInfo? multiFactorInfo,
    required PhoneVerificationCompleted verificationCompleted,
    required PhoneVerificationFailed verificationFailed,
    required PhoneCodeSent codeSent,
    required PhoneCodeAutoRetrievalTimeout codeAutoRetrievalTimeout,
    Duration timeout = const Duration(seconds: 30),
    int? forceResendingToken,
    MultiFactorSession? multiFactorSession,
    String? autoRetrievedSmsCodeForTesting,
  }) async {
    final String verificationId;
    try {
      verificationId = await guard(
        this,
        () => _sendCode(phoneNumber, multiFactorInfo, multiFactorSession),
      );
    } on FirebaseAuthException catch (e) {
      verificationFailed(e);
      return;
    } on Object catch (e) {
      // An error that guard does not turn into a FirebaseAuthException (one of
      // a token source of the app, for example). Only its type goes into the
      // message: its text could quote the phone number.
      verificationFailed(
        FirebaseAuthException(
          code: 'internal-error',
          message: 'verifyPhoneNumber failed with ${e.runtimeType}.',
        ),
      );
      return;
    }
    codeSent(verificationId, null);
    Timer(timeout, () => codeAutoRetrievalTimeout(verificationId));
  }

  Future<String> _sendCode(
    String? phoneNumber,
    PhoneMultiFactorInfo? multiFactorInfo,
    MultiFactorSession? session,
  ) => switch (session) {
    null => client.verifyPhoneNumber(
      phoneNumber ?? '',
      appVerification: appVerification,
    ),
    DartMultiFactorSession(:final DartMultiFactor multiFactor) =>
      multiFactor.startPhoneEnrollment(phoneNumber ?? '', appVerification),
    DartMultiFactorSignInSession() => session.startPhoneSignIn(
      multiFactorInfo?.uid,
      appVerification,
    ),
    _ => throw FirebaseAuthException(
      code: 'argument-error',
      message:
          'verifyPhoneNumber takes the session of User.multiFactor.getSession() '
          'or of a MultiFactorResolver of this package.',
    ),
  };

  /// Revokes an Apple access token (`revokeAccessToken` of the client).
  @override
  Future<void> revokeAccessToken(String accessToken) =>
      guard(this, () => client.revokeAccessToken(accessToken));

  /// Revokes the tokens of a Sign in with Apple authorization code
  /// (`revokeTokenWithAuthorizationCode` of the client).
  @override
  Future<void> revokeTokenWithAuthorizationCode(String authorizationCode) =>
      guard(
        this,
        () => client.revokeTokenWithAuthorizationCode(authorizationCode),
      );
}
