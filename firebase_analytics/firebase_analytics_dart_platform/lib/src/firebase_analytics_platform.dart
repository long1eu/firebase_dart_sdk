import 'dart:async';

import 'package:firebase_analytics_dart/firebase_analytics_dart.dart' as fa;
import 'package:firebase_analytics_dart_platform/src/app.dart';
import 'package:firebase_analytics_dart_platform/src/default_store.dart';
import 'package:firebase_analytics_dart_platform/src/errors.dart';
import 'package:firebase_analytics_dart_platform/src/lifecycle.dart';
import 'package:firebase_analytics_dart_platform/src/slot_guard.dart';
import 'package:firebase_analytics_platform_interface/firebase_analytics_platform_interface.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart'
    show noAppExists;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// What `FirebaseAnalyticsDart.configure` sets; read when a per-app instance
/// creates its client.
class DartAnalyticsConfig {
  /// A configuration; null values take the defaults of the client.
  const DartAnalyticsConfig({
    this.measurementId,
    this.transport,
    this.store,
    this.httpClient,
    this.tokenProviderFor,
    this.appCheckProviderFor,
    this.options = const fa.AnalyticsOptions(),
    this.device,
    this.userLocation,
    this.onWarning,
  });

  /// The `G-…` id of the GA4 web data stream; the app's
  /// `FirebaseOptions.measurementId` when null.
  final String? measurementId;

  /// How events reach Google Analytics. There is no default: creating a client
  /// without one throws a [StateError].
  final fa.AnalyticsTransport? transport;

  /// Where the state and the queue are kept; [defaultStore] when null.
  final fa.AnalyticsStore? store;

  /// The HTTP client of the requests; each client creates and closes its own
  /// when null.
  final http.Client? httpClient;

  /// The user whose ID token a relay request carries; no ID token is sent
  /// when null, whatever provider the shared `firebase_app_dart` app has.
  final TokenProviderFactory? tokenProviderFor;

  /// The App Check token a relay request carries.
  final AppCheckProviderFactory? appCheckProviderFor;

  /// The sessions, batching and queue of the client; its session timeout
  /// holds until `setSessionTimeoutDuration` sets another.
  final fa.AnalyticsOptions options;

  /// The `device` block of every request, when set.
  final fa.AnalyticsDevice? device;

  /// The `user_location` block of every request, when set.
  final fa.AnalyticsUserLocation? userLocation;

  /// Receives what the client cannot throw; the client's default when null.
  final fa.AnalyticsWarningHandler? onWarning;
}

/// The implementation of [FirebaseAnalyticsPlatform] on top of
/// `firebase_analytics_dart`: one instance, and one client, per FlutterFire
/// app.
///
/// The instance registered as [FirebaseAnalyticsPlatform.instance] has no app;
/// the official `firebase_analytics` asks it for the instance of each app
/// ([delegateFor]). A per-app instance creates its client on first use, with
/// [config], for the `firebase_app_dart` app of the same name (shared with the
/// other platform packages of this repository).
///
/// Every rule the client enforces (an event name, a parameter, a user
/// property, the user id) is reported as a [FirebaseException] of
/// `firebase_core` with the plugin `firebase_analytics` and the client's code,
/// for example `reserved-name` for `ad_impression` and `in_app_purchase`,
/// which the Measurement Protocol allows for app streams only.
class DartFirebaseAnalytics extends FirebaseAnalyticsPlatform {
  /// The instance without an app, for [FirebaseAnalyticsPlatform.instance].
  DartFirebaseAnalytics() : super();

  DartFirebaseAnalytics._(FirebaseApp app) : super(appInstance: app);

  /// The configuration of the clients created from now on.
  static DartAnalyticsConfig config = const DartAnalyticsConfig();

  static final Map<String, DartFirebaseAnalytics> _instances =
      <String, DartFirebaseAnalytics>{};

  /// Whether a per-app instance has created its client, after which [config]
  /// is no longer read.
  static bool get anyStarted => _instances.values.any(
    (DartFirebaseAnalytics instance) => instance._started,
  );

  /// The instance of [app], created on first use.
  static DartFirebaseAnalytics forApp(FirebaseApp app) =>
      _instances.putIfAbsent(app.name, () => DartFirebaseAnalytics._(app));

  /// Called with every client this package creates, before it is used. For
  /// tests: a hook that closes the client stands for a client that is closed
  /// as soon as it exists.
  @visibleForTesting
  static void Function(fa.FirebaseAnalytics client)? debugOnClientCreated;

  /// How many times a call tries a client before it gives up with
  /// `unavailable`; see [_use].
  static const int _maxClientAttempts = 3;

  /// Closes every client and forgets the state of every instance, so that
  /// the next call creates a client from [config] again. For tests.
  @visibleForTesting
  static Future<void> debugReset() async {
    for (final DartFirebaseAnalytics instance in _instances.values) {
      await instance._closing;
      final fa.FirebaseAnalytics? client = instance._client;
      instance
        .._client = null
        .._last = null
        .._incarnation = null
        .._provider = null
        .._providerIncarnation = null
        .._started = false
        .._eventLogged = false
        .._sessionTimeout = null
        .._store = null
        .._listening = false;
      if (client != null) {
        await _release(client);
      }
    }
    AppActivity.instance.reset();
  }

  fa.FirebaseAnalytics? _client;

  /// The client created last, also once it was closed: the delete of the
  /// FlutterFire app drops what it left in the store.
  fa.FirebaseAnalytics? _last;

  /// [_incarnation] as it was for [_last].
  Object? _lastIncarnation;

  /// What [incarnationOf] answered for the FlutterFire app when [_client] was
  /// created: the client serves that app only; see [client].
  Object? _incarnation;

  /// Whether this instance created a client.
  bool _started = false;

  /// Set when a client is being closed to create another; no client is
  /// created until it completes.
  Future<void>? _closing;

  /// The store of this instance's clients, chosen when the first is created,
  /// so that a client created again by [setSessionTimeoutDuration] finds the
  /// state of the first.
  fa.AnalyticsStore? _store;

  /// Set by [setSessionTimeoutDuration]; [DartAnalyticsConfig.options]'s session timeout
  /// while null.
  Duration? _sessionTimeout;

  /// Whether an event was logged through this instance in this process.
  bool _eventLogged = false;

  bool _listening = false;

  /// The client of this instance's app, created on first use.
  ///
  /// A client serves the FlutterFire app it was created for and no other: one
  /// that was created for an app deleted since (also when it was created
  /// while that delete ran), or whose `firebase_app_dart` app is gone, is
  /// closed, and a new one is created for the app that holds the name now,
  /// with a provider made for it. That close sends nothing: the events still
  /// queued in the old client are dropped, from the store too, as they would
  /// go with the providers its `firebase_app_dart` app has now, which may be
  /// those of the new app's user. Calls that arrive meanwhile wait for the
  /// close, so one client is created.
  Future<fa.FirebaseAnalytics> client() async {
    AppActivity.instance.attach();
    while (true) {
      while (_closing != null) {
        await _closing;
      }
      if (!_isStale) {
        break;
      }
      // Not sent: the providers of its firebase_app_dart app may answer for
      // the user of the app that holds the name now.
      unawaited(_closeClient(flush: false));
    }
    return _client ?? _createClient();
  }

  /// Whether the client, or the closed one whose queue is still in the store,
  /// is of an app that is gone.
  bool get _isStale {
    final FirebaseApp? app = appInstance;
    if (app == null) {
      return false;
    }
    final fa.FirebaseAnalytics? client = _client;
    return client != null
        ? !servesStill(app, _incarnation, client.app)
        : _last != null && !identical(incarnationOf(app), _lastIncarnation);
  }

  /// Closes the client and forgets it; no client is created until the close
  /// is over. Without [flush] its queued events are dropped; without
  /// [keepUnsent], those that the flush did not deliver, also when the client
  /// was closed before (or is being closed) with its events kept.
  Future<void> _closeClient({bool flush = true, bool keepUnsent = true}) async {
    final bool drops = !flush || !keepUnsent;
    final fa.FirebaseAnalytics? old = _client ?? (drops ? _last : null);
    if (old == null) {
      return _closing;
    }
    if (drops) {
      _last = null;
    }
    _client = null;
    _incarnation = null;
    final Future<void> closing = _release(
      old,
      flush: flush,
      keepUnsent: keepUnsent,
    );
    _closing = closing;
    try {
      await closing;
    } finally {
      if (identical(_closing, closing)) {
        _closing = null;
      }
    }
  }

  /// The HTTP client of each client this package created.
  static final Expando<SlotGuardClient> _guards = Expando<SlotGuardClient>();

  /// Closes [client] and then its HTTP client; never throws. A queue that could
  /// not be dropped from the store is not read by the next client, which
  /// has the same store, in this process.
  static Future<void> _release(
    fa.FirebaseAnalytics client, {
    bool flush = true,
    bool keepUnsent = true,
  }) => client
      .close(flush: flush, keepUnsent: keepUnsent)
      .catchError((Object _) {})
      .whenComplete(() => _guards[client]?.close());

  /// The FlutterFire app of this instance and its `firebase_app_dart` app,
  /// made when there is none; throws when no client can be created for it.
  (FirebaseApp, dart_app.FirebaseApp) _resolveApps() {
    final FirebaseApp? stored = appInstance;
    if (stored == null) {
      throw StateError(
        'This is the registered instance of firebase_analytics_dart_platform, '
        'which has no app: use FirebaseAnalytics.instanceFor(app: ...).',
      );
    }
    // FlutterFire's Firebase.app throws no-app when the app was deleted.
    final FirebaseApp app = Firebase.app(stored.name);
    if (app != stored) {
      // Before anything is made for it: the token factory is not asked for
      // an app this instance was not made for.
      throw StateError(
        'The Firebase app "${stored.name}" was deleted and created again '
        'with other options. The instances of the earlier app are not '
        'replaced: use another app name for the new options, or restart the '
        'app.',
      );
    }
    final DartAnalyticsConfig settings = config;
    if (settings.transport == null) {
      throw StateError(
        'firebase_analytics_dart_platform has no transport: call '
        'FirebaseAnalyticsDart.configure(transport: ...) at the start of '
        'main, before Firebase.initializeApp. Events go to a relay you run '
        '(AnalyticsTransport.relay) or, for internal tools only, to Google '
        'Analytics with the API secret (AnalyticsTransport.direct).',
      );
    }
    // No token factory: the user provider of the shared app belongs to the
    // other platform packages (by default the signed-in user), and a relay
    // gets a user's ID token only when this package was given a provider.
    return (
      app,
      dartAppFor(app, appCheckProviderFor: settings.appCheckProviderFor),
    );
  }

  /// The token provider of this incarnation of the FlutterFire app: one
  /// object, made before the first call reads its user, and the one the
  /// client gets, so that the user of an event and its token are answered by
  /// the same provider.
  dart_app.AuthTokenProvider _providerOf(FirebaseApp app) {
    final Object? incarnation = incarnationOf(app);
    final dart_app.AuthTokenProvider? made = _provider;
    if (made != null && identical(_providerIncarnation, incarnation)) {
      return made;
    }
    final TokenProviderFactory? tokenProviderFor = config.tokenProviderFor;
    final dart_app.AuthTokenProvider created = tokenProviderFor == null
        ? _NoUser()
        : tokenProviderFor(app) ??
              (throw StateError(
                'tokenProviderFor returned null for the Firebase app '
                '"${app.name}". Return a provider, or leave tokenProviderFor '
                'out for relay requests without a user.',
              ));
    _providerIncarnation = incarnation;
    return _provider = created;
  }

  dart_app.AuthTokenProvider? _provider;
  Object? _providerIncarnation;

  fa.FirebaseAnalytics _createClient() {
    final (FirebaseApp app, dart_app.FirebaseApp dartApp) = _resolveApps();
    final DartAnalyticsConfig settings = config;
    final Object? incarnation = incarnationOf(app);
    final dart_app.AuthTokenProvider authProvider = _providerOf(app);
    // The client reads the token providers of dartApp at each request:
    // events held past the delete of the FlutterFire app must not go with
    // those that another package installs for the next app.
    final SlotGuardClient guarded = SlotGuardClient(
      settings.httpClient ?? http.Client(),
      app: dartApp,
      incarnation: incarnation,
      ownsInner: settings.httpClient == null,
    );
    final fa.FirebaseAnalytics created;
    try {
      created = fa.FirebaseAnalytics(
        dartApp,
        measurementId: settings.measurementId,
        transport: settings.transport!,
        store: _store ??= settings.store ?? defaultStore(),
        options: settings.options.copyWith(sessionTimeout: _sessionTimeout),
        device: settings.device,
        userLocation: settings.userLocation,
        onWarning: settings.onWarning,
        httpClient: guarded,
        authProvider: authProvider,
      );
    } on Object {
      guarded.close();
      rethrow;
    }
    _guards[created] = guarded;
    _client = created;
    _last = created;
    _lastIncarnation = incarnation;
    _incarnation = incarnation;
    // The delete sends the queue; what it cannot deliver is dropped, as the
    // next app of the name may have another user.
    closeWithApp(app, this, () => _closeClient(keepUnsent: false));
    _started = true;
    debugOnClientCreated?.call(created);
    if (!_listening) {
      _listening = true;
      AppActivity.instance.addListener(_onAppActive);
    }
    final bool? active = AppActivity.instance.active;
    if (active != null) {
      created.setAppActive(active);
    }
    return created;
  }

  void _onAppActive(bool active) => _client?.setAppActive(active);

  /// Who calls, read before the first await of a call: the FlutterFire app
  /// (what [incarnationOf] answers for it) and the user signed in on it. The
  /// call can wait for a client that is closing, for as long as its flush
  /// takes; by then another user may be signed in, or the app deleted and
  /// created again.
  (Object?, fa.AnalyticsEventUser) _caller() {
    final dart_app.AuthTokenProvider? given = _provider;
    if (_isStale) {
      // As in [client], before the providers of the next app are installed.
      unawaited(_closeClient(flush: false));
    } else if (_client != null &&
        given != null &&
        identical(_providerIncarnation, _incarnation)) {
      // The provider of the incarnation is the object the client was given.
      return (_incarnation, fa.AnalyticsEventUser.of(() => given));
    }
    final (FirebaseApp app, _) = _resolveApps();
    final dart_app.AuthTokenProvider provider = _providerOf(app);
    return (incarnationOf(app), fa.AnalyticsEventUser.of(() => provider));
  }

  /// Runs [action] on the client, with the user who was signed in when [_use]
  /// was called. When the client this call got is closed,
  /// the call goes to the next client instead of failing with the closed
  /// client's `StateError`, as FlutterFire's calls never fail that way:
  /// [setSessionTimeoutDuration] (or [debugReset]) closed it while the call
  /// waited for it, or its `firebase_app_dart` app was deleted by another
  /// platform package that shares it, and a new client (with a new
  /// `firebase_app_dart` app) is created. [action] runs synchronously after
  /// the check, so a swap cannot slip in between.
  ///
  /// A new client is created only while the FlutterFire app still exists: when
  /// it was deleted, this throws `firebase_core`'s own `no-app` exception, as
  /// FlutterFire does, also when an app of that name was created again while
  /// the call waited: the call was not made for it. After
  /// [_maxClientAttempts] closed clients it throws a [FirebaseException] with
  /// the code `unavailable`.
  Future<T> _use<T>(
    FutureOr<T> Function(
      fa.FirebaseAnalytics client,
      fa.AnalyticsEventUser user,
    )
    action,
  ) async {
    AppActivity.instance.attach();
    final (Object? incarnation, fa.AnalyticsEventUser user) = _caller();
    for (int attempt = 0; attempt < _maxClientAttempts; attempt++) {
      final fa.FirebaseAnalytics current = await client();
      if (!current.isClosed) {
        if (!identical(_incarnation, incarnation)) {
          throw noAppExists(appInstance!.name);
        }
        return action(current, user);
      }
      if (identical(current, _client)) {
        // The client closed by itself: its firebase_app_dart app was deleted.
        // FlutterFire's Firebase.app throws no-app when the app it mirrors is
        // gone too; then nothing is created again.
        final FirebaseApp? stored = appInstance;
        if (stored != null) {
          Firebase.app(stored.name);
        }
        // The next client has the same store, so [client] waits for the
        // close. Not awaited here, so that the calls that wait go on in the
        // order they were made. Its queue is kept, as the FlutterFire app is
        // the same.
        unawaited(_closeClient());
      }
    }
    throw FirebaseException(
      plugin: analyticsPlugin,
      code: 'unavailable',
      message:
          'The firebase_analytics_dart client was closed each time it was '
          'created ($_maxClientAttempts attempts); the call was not sent.',
    );
  }

  @override
  FirebaseAnalyticsPlatform delegateFor({
    required FirebaseApp app,
    Map<String, dynamic>? webOptions,
  }) => forApp(app);

  /// Always true: the client works wherever `package:http` does.
  @override
  Future<bool> isSupported() async => true;

  /// The client id of this installation; null while analytics storage is
  /// denied.
  @override
  Future<String?> getAppInstanceId() =>
      guard(() => _use((fa.FirebaseAnalytics c, _) => c.appInstanceId));

  /// The start time of the current session in seconds; null when there is
  /// none.
  @override
  Future<int?> getSessionId() =>
      guard(() => _use((fa.FirebaseAnalytics c, _) => c.sessionId));

  /// Logs the event through the client's `logEvent`. `screen_view`, which
  /// `FirebaseAnalytics.logScreenView` sends, goes through the client's
  /// `logScreenView` and is sent as `page_view`; it needs a `screen_name`.
  /// [callOptions] (web only) is ignored.
  @override
  Future<void> logEvent({
    required String name,
    Map<String, Object?>? parameters,
    AnalyticsCallOptions? callOptions,
  }) {
    _eventLogged = true;
    if (name == 'screen_view') {
      return _logScreenView(parameters);
    }
    final Map<String, Object?>? copy = _copyOf(parameters);
    return guard(
      () => _use(
        (fa.FirebaseAnalytics c, fa.AnalyticsEventUser user) =>
            c.logEvent(name: name, parameters: copy, user: user),
      ),
    );
  }

  /// [parameters] as they are now: the call may wait, and the caller may reuse
  /// its map and its lists of items for the next user's event.
  static Map<String, Object?>? _copyOf(Map<String, Object?>? parameters) =>
      parameters?.map(
        (String key, Object? value) =>
            MapEntry<String, Object?>(key, _copyOfValue(value)),
      );

  static Object? _copyOfValue(Object? value) => switch (value) {
    final Map<String, Object?> map => _copyOf(map),
    final List<Object?> list => <Object?>[
      for (final Object? item in list) _copyOfValue(item),
    ],
    _ => value,
  };

  Future<void> _logScreenView(Map<String, Object?>? parameters) {
    final Map<String, Object?> rest =
        _copyOf(parameters) ?? <String, Object?>{};
    final Object? screenName = rest.remove('screen_name');
    final Object? screenClass = rest.remove('screen_class');
    if (screenName is! String) {
      return Future<void>.error(
        FirebaseException(
          plugin: analyticsPlugin,
          code: 'invalid-parameter',
          message:
              'logScreenView needs a screenName here: the screen is sent as '
              'page_view, whose page_title and page_location are made from '
              'it.',
        ),
      );
    }
    if (screenClass != null && screenClass is! String) {
      return Future<void>.error(
        FirebaseException(
          plugin: analyticsPlugin,
          code: 'invalid-parameter',
          message: 'The screen class must be a String.',
        ),
      );
    }
    return guard(
      () => _use(
        (fa.FirebaseAnalytics c, fa.AnalyticsEventUser user) => c.logScreenView(
          screenName: screenName,
          screenClass: screenClass as String?,
          parameters: rest.isEmpty ? null : rest,
          user: user,
        ),
      ),
    );
  }

  @override
  Future<void> setAnalyticsCollectionEnabled(bool enabled) => guard(
    () => _use(
      (fa.FirebaseAnalytics c, _) => c.setAnalyticsCollectionEnabled(enabled),
    ),
  );

  /// [callOptions] (web only) is ignored.
  @override
  Future<void> setUserId({String? id, AnalyticsCallOptions? callOptions}) =>
      guard(() => _use((fa.FirebaseAnalytics c, _) => c.setUserId(id: id)));

  /// [callOptions] (web only) is ignored.
  @override
  Future<void> setUserProperty({
    required String name,
    required String? value,
    AnalyticsCallOptions? callOptions,
  }) => guard(
    () => _use(
      (fa.FirebaseAnalytics c, _) =>
          c.setUserProperty(name: name, value: value),
    ),
  );

  @override
  Future<void> resetAnalyticsData() =>
      guard(() => _use((fa.FirebaseAnalytics c, _) => c.resetAnalyticsData()));

  /// Sets the session timeout of the client. The client takes it as
  /// configuration, so this works only before the first event this app logs
  /// in this process: the client is created again with the new timeout. After
  /// that event it throws a [StateError]; a timeout that is not positive
  /// throws an [ArgumentError].
  @override
  Future<void> setSessionTimeoutDuration(Duration timeout) async {
    if (_eventLogged) {
      throw StateError(
        'setSessionTimeoutDuration was called after the first event: '
        'firebase_analytics_dart takes the session timeout as configuration, '
        'and this app has already logged an event in this process. Call it '
        'at start-up, before the first logEvent or logScreenView, or pass '
        'FirebaseAnalyticsDart.configure(options: AnalyticsOptions(sessionTimeout: ...)).',
      );
    }
    if (timeout <= Duration.zero) {
      throw ArgumentError.value(timeout, 'timeout', 'Must be positive');
    }
    _sessionTimeout = timeout;
    await _closeClient();
  }

  /// Maps the four consent types the client knows:
  /// [adUserDataConsentGranted] and [adPersonalizationSignalsConsentGranted]
  /// are sent as the `consent` of later requests; while
  /// [analyticsStorageConsentGranted] is false nothing is collected or sent;
  /// [adStorageConsentGranted] is kept and changes nothing. The three web
  /// storage types ([functionalityStorageConsentGranted],
  /// [personalizationStorageConsentGranted],
  /// [securityStorageConsentGranted]) are accepted and ignored.
  @override
  Future<void> setConsent({
    bool? adStorageConsentGranted,
    bool? analyticsStorageConsentGranted,
    bool? adPersonalizationSignalsConsentGranted,
    bool? adUserDataConsentGranted,
    bool? functionalityStorageConsentGranted,
    bool? personalizationStorageConsentGranted,
    bool? securityStorageConsentGranted,
  }) => guard(
    () => _use(
      (fa.FirebaseAnalytics c, _) => c.setConsent(
        adUserData: _consent(adUserDataConsentGranted),
        adPersonalization: _consent(adPersonalizationSignalsConsentGranted),
        analyticsStorage: _consent(analyticsStorageConsentGranted),
        adStorage: _consent(adStorageConsentGranted),
      ),
    ),
  );

  static fa.ConsentStatus? _consent(bool? granted) => switch (granted) {
    true => fa.ConsentStatus.granted,
    false => fa.ConsentStatus.denied,
    null => null,
  };

  @override
  Future<void> setDefaultEventParameters(
    Map<String, Object?>? defaultParameters,
  ) {
    final Map<String, Object?>? copy = _copyOf(defaultParameters);
    return guard(
      () => _use(
        (fa.FirebaseAnalytics c, _) => c.setDefaultEventParameters(copy),
      ),
    );
  }

  /// Throws an [UnimplementedError]: on-device conversion measurement is an
  /// ads attribution feature of the native iOS SDK, with no Measurement
  /// Protocol counterpart.
  @override
  Future<void> initiateOnDeviceConversionMeasurement({
    String? emailAddress,
    String? phoneNumber,
    String? hashedEmailAddress,
    String? hashedPhoneNumber,
  }) async {
    throw UnimplementedError(
      'initiateOnDeviceConversionMeasurement is not available in '
      'firebase_analytics_dart_platform: on-device conversion measurement is '
      'an ads attribution feature of the native iOS SDK, and the Measurement '
      'Protocol has no counterpart.',
    );
  }

  /// Throws an [UnimplementedError]: it reports StoreKit 2 transactions,
  /// which only the native SDK on iOS and macOS can read.
  @override
  Future<void> logTransaction({required String transactionId}) async {
    throw UnimplementedError(
      'logTransaction is not available in firebase_analytics_dart_platform: '
      'it reports StoreKit 2 transactions, which only the native SDK on '
      'iOS and macOS can read and which need an app stream.',
    );
  }
}

/// The user of a client that was given no `tokenProviderFor`: nobody. The
/// client would otherwise read the provider of its `firebase_app_dart` app,
/// which another platform package may have set to the signed-in user.
class _NoUser implements dart_app.AuthTokenProvider {
  @override
  Future<dart_app.IdTokenResult> getAccessToken({required bool forceRefresh}) =>
      Future<dart_app.IdTokenResult>.error(
        dart_app.FirebaseNoSignedInUserException('No user is signed in.'),
      );

  @override
  String? get uid => null;

  @override
  Stream<dart_app.AuthTokenChange> get onTokenChanged =>
      const Stream<dart_app.AuthTokenChange>.empty();
}
