import 'dart:async';
import 'dart:math';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:firebase_app_check_dart/src/app_check_seam.dart';
import 'package:firebase_app_check_dart/src/app_check_token.dart';
import 'package:firebase_app_check_dart/src/clocks.dart';
import 'package:firebase_app_check_dart/src/exception.dart';
import 'package:firebase_app_check_dart/src/exchange_client.dart';
import 'package:firebase_app_check_dart/src/logger.dart';
import 'package:firebase_app_check_dart/src/provider.dart';
import 'package:firebase_app_check_dart/src/refresher.dart';
import 'package:firebase_app_check_dart/src/token_manager.dart';
import 'package:firebase_app_check_dart/src/token_record.dart';
import 'package:firebase_app_check_dart/src/token_store.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_installations_dart/firebase_installations_dart.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:secure_flow/secure_flow.dart'
    show InPageRecaptchaPresenter, RecaptchaPresenter;

/// App Check for one [FirebaseApp]: gets App Check tokens from a provider, caches the session
/// token, refreshes it before it expires, and hands it to the Firebase services of the app.
///
/// Create it before the services of the app. Auth and the Realtime Database read the app's token
/// provider once, when they are created; one created earlier sends no App Check token until it is
/// created again. Firestore and the other services ask at each request.
///
/// There is no static instance and no global switch: the provider is a constructor argument.
/// Call [close] when you are done; a program that must exit calls it, because the refresh timer
/// keeps the process alive.
///
/// ```dart
/// import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
/// import 'package:firebase_app_dart/firebase_app_dart.dart';
///
/// Future<void> useAppCheck(FirebaseApp app, String debugToken) async {
///   final FirebaseAppCheck appCheck = FirebaseAppCheck(
///     app,
///     provider: DebugAppCheckProvider(debugToken: debugToken),
///   );
///   final AppCheckToken token = await appCheck.getToken();
///   print('The token expires at ${token.expireTime}.');
///   await appCheck.close();
/// }
/// ```
final class FirebaseAppCheck {
  /// Creates App Check for [app] with [provider]. Reads nothing and sends nothing: the first
  /// token is fetched by the first request that needs one.
  ///
  /// - [store]: where the session token is kept across restarts and shared between the instances
  ///   that use the same store. Null keeps the token in memory only. Pass the store object that
  ///   `FirebaseInstallations` uses, if the app has one. It is never closed here.
  /// - [autoRefresh]: refresh the session token before it stops being usable. See
  ///   [FirebaseAppCheck.autoRefresh].
  /// - [install]: set [tokenProvider] as `app.appCheckProvider`, so the services of the app use
  ///   it. Pass false for a second instance of an app.
  /// - [httpClient]: the client of the token requests of a debug or a reCAPTCHA provider. It is
  ///   not closed here; one created here is closed by [close].
  /// - [logger]: receives the log lines. Without it nothing is logged or printed. What it throws
  ///   is dropped.
  ///
  /// Tests that need to control the clock or the server use [FirebaseAppCheck.test].
  ///
  /// A configuration mistake fails here and not at the first token request. Throws an
  /// [ArgumentError] when the `apiKey`, `appId` or `projectId` of the app is missing, empty or
  /// malformed and [provider] is a [DebugAppCheckProvider] or a
  /// [RecaptchaEnterpriseAppCheckProvider]; its text names the option and never its value. A
  /// [CustomAppCheckProvider] needs none of them.
  ///
  /// With a [RecaptchaEnterpriseAppCheckProvider] nothing is added to the page here either:
  /// Google's script is loaded by the first token request.
  ///
  /// Throws a [StateError] when [install] is true and the app already has a token provider that
  /// is not the one a closed [FirebaseAppCheck] left behind.
  factory FirebaseAppCheck(
    FirebaseApp app, {
    required AppCheckProvider provider,
    KeyValueStore? store,
    bool autoRefresh = true,
    bool install = true,
    http.Client? httpClient,
    AppCheckLogger? logger,
  }) => FirebaseAppCheck._create(
    app,
    provider: provider,
    store: store,
    autoRefresh: autoRefresh,
    install: install,
    httpClient: httpClient,
    logger: logger,
    serverOrigin: null,
    clock: null,
    elapsed: null,
    random: null,
    recaptchaPresenter: null,
  );

  /// Like the main constructor, with the hooks that tests need: [serverOrigin] (the token
  /// endpoint), [clock] (the wall clock), [elapsed] (the time since an arbitrary start, which
  /// never goes back), [random] (a number in [0, 1), for jitter) and [recaptchaPresenter] (what
  /// runs the reCAPTCHA check of a reCAPTCHA provider, in place of the page's own; the only way
  /// to replace it). Not for application code.
  @visibleForTesting
  factory FirebaseAppCheck.test(
    FirebaseApp app, {
    required AppCheckProvider provider,
    KeyValueStore? store,
    bool autoRefresh = true,
    bool install = true,
    http.Client? httpClient,
    AppCheckLogger? logger,
    Uri? serverOrigin,
    DateTime Function()? clock,
    Duration Function()? elapsed,
    double Function()? random,
    RecaptchaPresenter? recaptchaPresenter,
  }) => FirebaseAppCheck._create(
    app,
    provider: provider,
    store: store,
    autoRefresh: autoRefresh,
    install: install,
    httpClient: httpClient,
    logger: logger,
    serverOrigin: serverOrigin,
    clock: clock,
    elapsed: elapsed,
    random: random,
    recaptchaPresenter: recaptchaPresenter,
  );

  factory FirebaseAppCheck._create(
    FirebaseApp app, {
    required AppCheckProvider provider,
    required KeyValueStore? store,
    required bool autoRefresh,
    required bool install,
    required http.Client? httpClient,
    required AppCheckLogger? logger,
    required Uri? serverOrigin,
    required DateTime Function()? clock,
    required Duration Function()? elapsed,
    required double Function()? random,
    required RecaptchaPresenter? recaptchaPresenter,
  }) {
    final Uri origin = checkOrigin(serverOrigin ?? _defaultOrigin);
    final FirebaseOptions options = app.options;
    // Whether the provider trades a credential at the App Check server, and whether that
    // credential comes from a reCAPTCHA check in the page.
    final (bool exchanges, bool debug, bool recaptcha) = switch (provider) {
      DebugAppCheckProvider() => (true, true, false),
      RecaptchaEnterpriseAppCheckProvider() => (true, false, true),
      CustomAppCheckProvider() => (false, false, false),
    };
    if (exchanges) {
      ExchangeClient.checkOptions(options);
    }
    final AppCheckSeam? leftBehind = install ? _seamLeftOn(app) : null;

    final String appName = app.name;
    final Completer<void> closeSignal = Completer<void>();
    final Clocks clocks = _clocksOf(clock, elapsed);
    final double Function() draw = random ?? Random().nextDouble;
    final http.Client? ownedClient = exchanges && httpClient == null
        ? http.Client()
        : null;
    final TokenManager manager = TokenManager(
      provider: provider,
      exchangeClient: _exchangeClientOf(
        exchanges ? httpClient ?? ownedClient : null,
        options,
        origin: origin,
        clocks: clocks,
        closed: closeSignal.future,
      ),
      // One presenter for this instance, called directly: no flow, and never a presenter of
      // another kind (a loopback page would attest a browser on localhost, not the app).
      // Constructing it adds nothing to the page; with another provider there is none at all.
      recaptchaPresenter: recaptcha
          ? recaptchaPresenter ?? InPageRecaptchaPresenter()
          : null,
      tokenStore: _tokenStoreOf(
        store,
        app,
        clocks: clocks,
        logger: logger,
        appName: appName,
      ),
      clocks: clocks,
      random: draw,
      logger: logger,
      appName: appName,
    );
    final TokenRefresher refresher = TokenRefresher(
      manager: manager,
      clocks: clocks,
      random: draw,
      enabled: autoRefresh,
      logger: logger,
      appName: appName,
    );
    if (debug) {
      safeLog(
        logger,
        AppCheckLogLevel.warning,
        debugProviderInUseText(appName),
      );
    }
    // Installing and binding come last, and nothing after them can throw: a constructor that
    // fails leaves no provider on the app and no bound seam object.
    final AppCheckSeam seam = leftBehind ?? AppCheckSeam(app);
    if (install) {
      app.appCheckProvider = seam;
    }
    seam.bind(
      manager: manager,
      events: manager.events,
      clocks: clocks,
      logger: logger,
      appName: appName,
    );
    return FirebaseAppCheck._(
      app: app,
      appName: appName,
      manager: manager,
      refresher: refresher,
      seam: seam,
      closeSignal: closeSignal,
      ownedClient: ownedClient,
    );
  }

  FirebaseAppCheck._({
    required this.app,
    required String appName,
    required TokenManager manager,
    required TokenRefresher refresher,
    required AppCheckSeam seam,
    required Completer<void> closeSignal,
    required http.Client? ownedClient,
  }) : _appName = appName,
       _manager = manager,
       _refresher = refresher,
       _seam = seam,
       _closeSignal = closeSignal,
       _ownedClient = ownedClient {
    _events = manager.events.listen(_onEvent);
    _appDeleted = app.onDeleteApp.listen((String _) => unawaited(close()));
  }

  static final Uri _defaultOrigin = Uri.https(
    'firebaseappcheck.googleapis.com',
  );

  /// The app this instance belongs to.
  final FirebaseApp app;

  final String _appName;
  final TokenManager _manager;
  final TokenRefresher _refresher;
  final AppCheckSeam _seam;
  final Completer<void> _closeSignal;
  final http.Client? _ownedClient;
  final StreamController<AppCheckToken> _changes =
      StreamController<AppCheckToken>.broadcast();
  late final StreamSubscription<TokenEvent> _events;
  late final StreamSubscription<String> _appDeleted;

  String? _lastAnnounced;
  Future<void>? _closing;

  /// True once [close] has been called (or the app was deleted). A closed instance throws a
  /// [StateError] from every new call.
  bool get isClosed => _closing != null;

  void _checkOpen() {
    if (_closing != null) {
      throw StateError('This FirebaseAppCheck was closed.');
    }
  }

  /// The object through which Firebase services ask this instance for tokens. With
  /// `install: true` it is also `app.appCheckProvider`.
  ///
  /// It never throws: a failed request gives a result with an error. It stays on the app after
  /// [close] and then answers with an empty token, so services send no App Check header; a later
  /// [FirebaseAppCheck] of the same app takes it over.
  AppCheckTokenProvider get tokenProvider => _seam;

  /// The current session token; a new one is fetched when the cached one has under 5 minutes
  /// left (or under half its lifetime, for a lifetime under 10 minutes).
  ///
  /// Pass [forceRefresh] only when a backend rejected the cached token. A forced call still gets
  /// the cached token while it is usable and younger than 30 s: that bounds how often a backend
  /// that rejects every token can cause a request.
  ///
  /// Throws a [FirebaseAppCheckException] when no token could be had; see its codes. When the
  /// request fails while the cached token has not expired, a call that is not forced gets that
  /// token and a forced one gets the exception. A call that is still waiting when [close] runs
  /// throws `app-check-closed`, never a token. Throws a [StateError] when called after [close].
  Future<AppCheckToken> getToken({bool forceRefresh = false}) async {
    _checkOpen();
    final Outcome outcome = await _manager.obtain(forceRefresh: forceRefresh);
    if (_closing != null) {
      throw appCheckClosed();
    }
    final SessionToken? token = outcome.token;
    final FirebaseAppCheckException? failure = outcome.failure;
    if (failure != null && (token == null || forceRefresh)) {
      throw failure;
    }
    if (token == null) {
      throw appCheckClosed();
    }
    return token.toPublic();
  }

  /// A new limited-use token, for one request to a backend that consumes App Check tokens
  /// (replay protection). Every call fetches one; it is never cached, stored or announced on
  /// [onTokenChange].
  ///
  /// Throws a [FirebaseAppCheckException], or a [StateError] after [close] as [getToken] does.
  Future<AppCheckToken> getLimitedUseToken() async {
    _checkOpen();
    final SessionToken token = await _manager.limitedUse();
    if (_closing != null) {
      throw appCheckClosed();
    }
    return token.toPublic();
  }

  /// Emits each new session token: from a request, from the store, or from another instance on
  /// the same store. A broadcast stream: it does not replay the current token to a new listener,
  /// never emits an error, and is done after [close].
  Stream<AppCheckToken> get onTokenChange => _changes.stream;

  /// Whether the session token is refreshed before it stops being usable. Kept in memory only.
  ///
  /// Off, every token is fetched inside some request. Setting it switches the proactive refresh
  /// at any time: off cancels the timer, on schedules from the cached token, if there is one.
  /// Setting it after [close] throws a [StateError].
  bool get autoRefresh => _refresher.enabled;

  set autoRefresh(bool value) {
    _checkOpen();
    _refresher.setEnabled(enabled: value);
  }

  /// Closes this instance: every waiting call is answered (with `app-check-closed`; a service's
  /// call with an empty token), the refresh timer and a request in flight are cancelled, and
  /// [onTokenChange] ends. A custom provider's callback that is running cannot be cancelled; its
  /// answer is dropped.
  ///
  /// [tokenProvider] stays on the app, so that a later [FirebaseAppCheck] reaches the services
  /// that kept it. The store is not closed and the stored token stays until it expires. An
  /// `http.Client` passed to the constructor is not closed.
  ///
  /// Idempotent: later calls return the same future. It also runs when the app is deleted. After
  /// it [isClosed] is true and new calls throw a [StateError]; a call that was already waiting
  /// throws `app-check-closed`.
  Future<void> close() => _closing ??= _close();

  @override
  String toString() => 'FirebaseAppCheck(app: $_appName)';

  Future<void> _close() async {
    _closeSignal.complete();
    _manager.close();
    _refresher.close();
    _seam.unbind();
    unawaited(_events.cancel());
    unawaited(_appDeleted.cancel());
    unawaited(_changes.close());
    // The client created here is closed only after the abort has reached a request in flight.
    // That takes microtasks: the transport's listener on the close signal completes the request's
    // abort trigger, whose own listener then aborts it. The signal's listeners run before this
    // await resumes, and a zero timer runs after every microtask they queued.
    final http.Client? ownedClient = _ownedClient;
    if (ownedClient != null) {
      await _closeSignal.future;
      await Future<void>.delayed(Duration.zero);
      ownedClient.close();
    }
  }

  void _onEvent(TokenEvent event) {
    final String token = event.token.token;
    if (!event.announce || token == _lastAnnounced || _changes.isClosed) {
      return;
    }
    _lastAnnounced = token;
    _changes.add(event.token.toPublic());
  }

  /// The seam object that a closed instance left on [app], or null when the app has no provider.
  ///
  /// Throws a [StateError] for any other provider, a bound seam object included: two instances
  /// would otherwise answer for one app.
  static AppCheckSeam? _seamLeftOn(FirebaseApp app) {
    final AppCheckTokenProvider? installed = app.appCheckProvider;
    if (installed == null) {
      return null;
    }
    if (installed is AppCheckSeam && !installed.isBound) {
      return installed;
    }
    throw StateError(
      'This app already has an App Check provider. Close the other '
      'FirebaseAppCheck first, or pass install: false.',
    );
  }

  /// The injected clocks, or the defaults: the system's wall clock and a stopwatch started now.
  static Clocks _clocksOf(
    DateTime Function()? clock,
    Duration Function()? elapsed,
  ) {
    final Stopwatch stopwatch = Stopwatch()..start();
    return Clocks(
      wall: clock ?? () => DateTime.now().toUtc(),
      elapsed: elapsed ?? () => stopwatch.elapsed,
    );
  }

  /// The exchange client of a debug or a reCAPTCHA provider; [client] is null for a custom
  /// provider, which sends no request. A missing `projectId` is passed on empty: the first exchange refuses it.
  static ExchangeClient? _exchangeClientOf(
    http.Client? client,
    FirebaseOptions options, {
    required Uri origin,
    required Clocks clocks,
    required Future<void> closed,
  }) {
    if (client == null) {
      return null;
    }
    return ExchangeClient(
      client: client,
      origin: origin,
      projectId: options.projectId ?? '',
      appId: options.appId,
      apiKey: options.apiKey,
      apiKeyHeaders: origin == _defaultOrigin
          ? options.apiKeyHeaders
          : const <String, String>{},
      clocks: clocks,
      closed: closed,
    );
  }

  static TokenStore? _tokenStoreOf(
    KeyValueStore? store,
    FirebaseApp app, {
    required Clocks clocks,
    required AppCheckLogger? logger,
    required String appName,
  }) {
    if (store == null) {
      return null;
    }
    return TokenStore(
      store: store,
      key: recordKey(app),
      clocks: clocks,
      logger: logger,
      appName: appName,
    );
  }
}
