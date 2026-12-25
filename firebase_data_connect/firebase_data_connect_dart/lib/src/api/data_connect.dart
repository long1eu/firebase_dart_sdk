import 'dart:async';
import 'dart:developer' as developer;

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/src/api/connector_config.dart';
import 'package:firebase_data_connect_dart/src/api/refs.dart';
import 'package:firebase_data_connect_dart/src/api/subscriptions.dart';
import 'package:firebase_data_connect_dart/src/cache/cache_store.dart';
import 'package:firebase_data_connect_dart/src/cache/query_cache.dart';
import 'package:firebase_data_connect_dart/src/environment_stub.dart'
    if (dart.library.io) 'package:firebase_data_connect_dart/src/environment_io.dart'
    as environment;
import 'package:firebase_data_connect_dart/src/errors.dart';
import 'package:firebase_data_connect_dart/src/retry.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:firebase_data_connect_dart/src/transport/transport_factory.dart';
import 'package:firebase_data_connect_dart/src/value/canonical_json.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';

const String _productionHost = 'firebasedataconnect.googleapis.com';
const int _productionPort = 443;
const String _emulatorHostVariable = 'FIREBASE_DATA_CONNECT_EMULATOR_HOST';

/// One connector of one app.
///
/// Instances are not shared: each constructor call makes a new instance with its own connection,
/// which is opened by the first call and closed by [close]. Operations run over gRPC on the VM and
/// over REST on the web.
///
/// With `cache` the instance keeps the results of its queries for `QueryRef.execute` with a
/// [FetchPolicy] and for the first event of `QueryRef.subscribe`; see [CacheSettings]. Without
/// it (the default) every query asks the server.
///
/// Each call sends the Auth token of `app.authProvider` and the App Check token of
/// `app.appCheckProvider`, when the app has them. When the service refuses a call that carried an
/// Auth token as `unauthenticated`, the token is refreshed (at most once per minute) and the call
/// is sent once more if a token changed. That holds for mutations too.
///
/// Identical queries in flight at the same time share one request: same operation name, equal
/// variables (in any key order) and the same signed-in user. A later identical query joins the
/// request until its response arrives, and every caller gets that response or that error. No
/// query joins a request that was started before the last event of `authProvider.onTokenChanged`
/// (a sign-in, sign-out, user switch or new token) or before a mutation was sent; the callers
/// that already wait get what the request returns, as a single call would. A mutation is never
/// shared. A query may so get the response of a request that started before it was called.
final class DataConnect {
  /// An instance for the [connector] of the project of [app], in production.
  ///
  /// Use [DataConnect.emulator] for the emulator; [emulatorFromEnvironment] reads the usual
  /// environment variable (this constructor does not).
  ///
  /// [requestTimeout] bounds each attempt of a call, including its wait for the tokens. A call
  /// that is sent a second time after an Auth refusal can take up to twice as long.
  ///
  /// [callerSdkType] is for generated code and changes only a client header. [httpClient] is used
  /// on the web only, and [close] does not close it. [logger] receives warnings: fixed text and
  /// type names, never a token or a URL. Without one they go to the log of `dart:developer`
  /// under the name `firebase_data_connect_dart`.
  ///
  /// [cache] turns the query cache on (see [CacheSettings]); null, the default, means no cache.
  ///
  /// Throws an [ArgumentError] when:
  /// - [cache] has a negative `maxAge`, or a `maxSizeBytes` outside 1 MiB to 1 GiB;
  /// - the project id of [app] is missing, has a `/`, is `.` or `..`, or is not printable ASCII;
  /// - a part of [connector] is not 1 to 63 characters of `a-z`, `0-9` and `-`, or starts or
  ///   ends with `-`;
  /// - the app id or the API key of [app] is set and cannot be sent in a header;
  /// - [requestTimeout] is zero or negative.
  ///
  /// The message of such an error names the option and never repeats its value. A missing app id
  /// or API key is not an error here: it is a [StateError] of the first call that needs it.
  factory DataConnect(
    FirebaseApp app, {
    required ConnectorConfig connector,
    CallerSdkType callerSdkType = CallerSdkType.base,
    Duration requestTimeout = const Duration(seconds: 60),
    http.Client? httpClient,
    void Function(String message)? logger,
    CacheSettings? cache,
  }) => DataConnect._create(
    app,
    connector: connector,
    emulator: null,
    secureEmulator: false,
    callerSdkType: callerSdkType,
    requestTimeout: requestTimeout,
    httpClient: httpClient,
    logger: logger,
    cache: cache,
  );

  /// An instance for the [connector] of the project of [app], served by the Data Connect emulator
  /// at [host] and [port] instead of production.
  ///
  /// [host] is a name or an IP address (an IPv6 address with or without brackets; no scheme, path
  /// or user info) and not a production host of Google or Firebase; [port] is from 1 to 65535.
  /// Tokens are sent to the emulator. Over plaintext (the default), when it is not on this machine
  /// [logger] gets one warning that they travel in clear text; with [secure] it uses TLS.
  ///
  /// The other options are those of the main constructor, which also lists the [ArgumentError]s;
  /// a refused [host] or [port] is one more, and its message never repeats the input.
  ///
  /// ```dart
  /// final DataConnect dc = DataConnect.emulator(app, connector: connector, port: 9399);
  /// ```
  factory DataConnect.emulator(
    FirebaseApp app, {
    required ConnectorConfig connector,
    String host = 'localhost',
    required int port,
    bool secure = false,
    CallerSdkType callerSdkType = CallerSdkType.base,
    Duration requestTimeout = const Duration(seconds: 60),
    http.Client? httpClient,
    void Function(String message)? logger,
    CacheSettings? cache,
  }) => DataConnect._create(
    app,
    connector: connector,
    emulator: _emulatorHost(host, port),
    secureEmulator: secure,
    callerSdkType: callerSdkType,
    requestTimeout: requestTimeout,
    httpClient: httpClient,
    logger: logger,
    cache: cache,
  );

  /// [DataConnect.emulator] at the `host:port` (or `[ipv6]:port`) of the environment variable
  /// `FIREBASE_DATA_CONNECT_EMULATOR_HOST`; null when the variable is unset or empty, and on the
  /// web. The options are those of [DataConnect.emulator].
  ///
  /// Throws an [ArgumentError] that never repeats the variable when it is set to something that
  /// is not a valid address.
  ///
  /// ```dart
  /// final DataConnect dc =
  ///     DataConnect.emulatorFromEnvironment(app, connector: connector) ??
  ///     DataConnect(app, connector: connector);
  /// ```
  static DataConnect? emulatorFromEnvironment(
    FirebaseApp app, {
    required ConnectorConfig connector,
    bool secure = false,
    CallerSdkType callerSdkType = CallerSdkType.base,
    Duration requestTimeout = const Duration(seconds: 60),
    http.Client? httpClient,
    void Function(String message)? logger,
    CacheSettings? cache,
  }) {
    final String? value = environment.environmentVariable(
      _emulatorHostVariable,
    );
    if (value == null) {
      return null;
    }
    return DataConnect._create(
      app,
      connector: connector,
      emulator: EmulatorHost.parse(value),
      secureEmulator: secure,
      callerSdkType: callerSdkType,
      requestTimeout: requestTimeout,
      httpClient: httpClient,
      logger: logger,
      cache: cache,
    );
  }

  /// An instance for tests: [DataConnect] with the seams a test replaces. [emulatorHost]
  /// (`host:port`, an IPv6 host in brackets) selects the emulator, over TLS when [emulatorSecure].
  /// [elapsed] is the clock of the call budgets, [now] the clock of `fetchTime`, and
  /// [transportFactory] makes the transport (a fake, for example).
  @visibleForTesting
  factory DataConnect.test(
    FirebaseApp app, {
    required ConnectorConfig connector,
    String? emulatorHost,
    bool emulatorSecure = false,
    CallerSdkType callerSdkType = CallerSdkType.base,
    Duration requestTimeout = const Duration(seconds: 60),
    http.Client? httpClient,
    void Function(String message)? logger,
    CacheSettings? cache,
    Duration Function()? elapsed,
    DateTime Function()? now,
    OperationTransport Function(TransportConfig config)? transportFactory,
  }) => DataConnect._create(
    app,
    connector: connector,
    emulator: emulatorHost == null ? null : EmulatorHost.parse(emulatorHost),
    secureEmulator: emulatorSecure,
    callerSdkType: callerSdkType,
    requestTimeout: requestTimeout,
    httpClient: httpClient,
    logger: logger,
    cache: cache,
    elapsed: elapsed,
    now: now,
    transportFactory: transportFactory,
  );

  /// The checked emulator address of [host] (brackets around an IPv6 address are dropped) and
  /// [port].
  static EmulatorHost _emulatorHost(String host, int port) {
    final String bare = host.startsWith('[') && host.endsWith(']')
        ? host.substring(1, host.length - 1)
        : host;
    return EmulatorHost(bare, port);
  }

  factory DataConnect._create(
    FirebaseApp app, {
    required ConnectorConfig connector,
    required EmulatorHost? emulator,
    required bool secureEmulator,
    required CallerSdkType callerSdkType,
    required Duration requestTimeout,
    required http.Client? httpClient,
    required void Function(String message)? logger,
    required CacheSettings? cache,
    Duration Function()? elapsed,
    DateTime Function()? now,
    OperationTransport Function(TransportConfig config)? transportFactory,
  }) {
    if (requestTimeout <= Duration.zero) {
      throw ArgumentError('requestTimeout must be positive');
    }
    if (cache != null) {
      QueryCache.checkSettings(cache);
    }
    // A warning must not depend on the application passing a logger: the clear-text warning of a
    // remote emulator is the only sign that tokens leave the machine unencrypted.
    final void Function(String message) warn = logger ?? debugDefaultLogger;
    connector.check();
    final FirebaseOptions options = app.options;
    final String projectId = _checkedProjectId(options.projectId);
    final String? appId = _checkedOption('appId', options.appId);
    final String? apiKey = _checkedOption('apiKey', options.apiKey);
    final EmulatorHost? emulatorHost = emulator;
    final TransportConfig config = TransportConfig(
      host: emulatorHost?.host ?? _productionHost,
      port: emulatorHost?.port ?? _productionPort,
      secure: emulatorHost == null || secureEmulator,
      connectorResourceName: connector.resourceName(projectId),
      location: connector.location,
      projectId: projectId,
      serviceId: connector.serviceId,
      appId: appId,
      apiKey: apiKey,
      callerSdkType: callerSdkType,
      httpClient: httpClient,
    );
    final TokenSource tokenSource = TokenSource(
      app,
      origins: <Uri>[
        Uri(scheme: 'https', host: _productionHost),
        // An emulator behind TLS is one more HTTPS origin: its tokens are not in clear text, so
        // it is not declared as an emulator, which would log the clear-text warning.
        if (emulatorHost != null && secureEmulator)
          Uri(
            scheme: 'https',
            host: emulatorHost.host,
            port: emulatorHost.port,
          ),
      ],
      emulator: secureEmulator ? null : emulatorHost,
      onWarning: warn,
      // The shared package marks its clock argument as test-only; this passes on the test-only
      // argument of this constructor, which is null outside tests.
      // ignore: invalid_use_of_visible_for_testing_member
      elapsed: elapsed,
    );
    final Duration Function() clock = elapsed ?? _stopwatchClock();
    final DateTime Function() wallClock = now ?? _utcNow;
    return DataConnect._(
      app,
      connector,
      config: config,
      tokenSource: tokenSource,
      requestTimeout: requestTimeout,
      elapsed: clock,
      now: wallClock,
      transportFactory: transportFactory ?? createTransport,
      logger: warn,
      cache: cache == null
          ? null
          : QueryCache(
              settings: cache,
              // Production and each emulator address are scopes of their own, and so is each
              // app name and each connector.
              scopeKey: cacheScopeKey(
                appName: app.name,
                projectId: projectId,
                location: connector.location,
                serviceId: connector.serviceId,
                connector: connector.connector,
                hostAndPort: '${config.host}:${config.port}',
                secure: config.secure,
              ),
              elapsed: clock,
              now: wallClock,
              warn: warn,
            ),
    );
  }

  DataConnect._(
    this.app,
    this.connector, {
    required TransportConfig config,
    required TokenSource tokenSource,
    required Duration requestTimeout,
    required Duration Function() elapsed,
    required this.now,
    required OperationTransport Function(TransportConfig config)
    transportFactory,
    required void Function(String message) logger,
    required QueryCache? cache,
  }) : _config = config,
       _transportFactory = transportFactory,
       _logger = logger,
       _cache = cache {
    _runner = OperationRunner(
      tokenSource: tokenSource,
      requestTimeout: requestTimeout,
      elapsed: elapsed,
      isClosed: _isClosedOrClose,
      caller: _caller,
      authEvents: () {
        // A provider that is not listened to cannot be heard: one installed since the last
        // reading is watched, and counted, now.
        _watchAuth();
        return _authEvents;
      },
      hadUser: (Object provider) => _hadUser[provider] ?? false,
    );
    _deleteSubscription = app.onDeleteApp.listen((String _) => _closeQuietly());
  }

  /// The app whose project and tokens this instance uses.
  final FirebaseApp app;

  /// The connector this instance calls.
  final ConnectorConfig connector;

  final TransportConfig _config;
  final OperationTransport Function(TransportConfig config) _transportFactory;
  final void Function(String message) _logger;

  /// The query cache; null without `cache` settings.
  final QueryCache? _cache;
  late final OperationRunner _runner;
  late final StreamSubscription<String> _deleteSubscription;

  /// The clock of `fetchTime`: read when a response arrives.
  @internal
  final DateTime Function() now;

  /// The query requests in flight that an identical query may still join, by signed-in user and
  /// `operationId`. An entry leaves when its request ends, and every entry leaves when a mutation
  /// is sent or the Auth provider announces a token change.
  final Map<(String?, String), Future<FetchedResponse>> _sharedQueries =
      <(String?, String), Future<FetchedResponse>>{};

  /// The Auth provider whose `onTokenChanged` clears [_sharedQueries] and the data the
  /// subscription streams keep, and that subscription.
  AuthTokenProvider? _watchedAuth;
  StreamSubscription<AuthTokenChange>? _authSubscription;

  /// The user id of [_watchedAuth] when it was last announced (or first watched): an event under
  /// which it differs is a change of user, not a new token of the same one.
  String? _watchedUid;

  /// How many events (and errors) the watched providers announced, plus one per replaced
  /// provider: while another provider was watched, the events of the first were not heard, so a
  /// wait across a replacement there and back is not quiet. [OperationRunner] compares it before
  /// and after a token wait.
  int _authEvents = 0;

  /// The Auth providers that ever showed a user id to this instance: providers with users, whose
  /// token is never that of "no user".
  final Expando<bool> _hadUser = Expando<bool>();

  /// The streams of `QueryRef.subscribe()` on this instance; [close] closes them.
  @internal
  late final SubscriptionHub subscriptions = SubscriptionHub(
    uid: _uid,
    beforeJoin: _watchAuthOfJoin,
    cached: _cache == null ? null : _cachedForSubscribe,
  );

  final Completer<void> _closeDone = Completer<void>();
  OperationTransport? _transport;
  bool _closed = false;

  /// Whether [close] was called or the app was deleted (which closes the instance).
  ///
  /// Reading it has no effect. A call made on a closed instance throws a [StateError]; a call in
  /// flight when it closes fails with [DataConnectExceptionCode.clientClosed].
  bool get isClosed => _closed || _isAppDeleted;

  /// [isClosed], and when the app was deleted but its event has not arrived yet, closes the
  /// instance now: a call made in between must already find it closed. For the code that starts
  /// or continues a call.
  bool _isClosedOrClose() {
    if (_closed) {
      return true;
    }
    if (_isAppDeleted) {
      _closeQuietly();
      return true;
    }
    return false;
  }

  /// Runs the query [operationName] with [variables] and gives the `data` map of the response.
  ///
  /// [variables] may hold `null`, `bool`, `int`, `double`, `String`, lists, and maps with
  /// `String` keys, nested up to 100 deep; a double must be finite and an `int` within
  /// ±(2^53 − 1). Anything else is an [ArgumentError] that names the path of the value.
  ///
  /// [fetchPolicy] is that of `QueryRef.execute`.
  ///
  /// Throws a [DataConnectOperationException] when the response lists GraphQL errors, and a
  /// [DataConnectException] for every other failure; `client-closed` when [close] runs while it is
  /// in flight; `cache-miss` for [FetchPolicy.cacheOnly] without a cached result. Throws an
  /// [ArgumentError] when [operationName] is empty, and a [StateError] after
  /// [close], or when the app has no app id, or on the web no API key.
  Future<Map<String, Object?>> executeQuery(
    String operationName, {
    Map<String, Object?>? variables,
    FetchPolicy fetchPolicy = FetchPolicy.preferCache,
  }) async {
    final QueryRef<Map<String, Object?>, Map<String, Object?>> ref =
        query<Map<String, Object?>, Map<String, Object?>>(
          operationName,
          decode: _sameMap,
          variables: variables,
          encodeVariables: _sameMap,
        );
    return (await ref.execute(fetchPolicy: fetchPolicy)).data;
  }

  /// Runs the mutation [operationName] with [variables] and gives the `data` map of the response.
  ///
  /// [variables] and the errors are those of [executeQuery]. A mutation whose response lists
  /// GraphQL errors may have written. A mutation that the service refused as `unauthenticated`
  /// is sent once more when the Auth token was refreshed.
  Future<Map<String, Object?>> executeMutation(
    String operationName, {
    Map<String, Object?>? variables,
  }) async {
    final MutationRef<Map<String, Object?>, Map<String, Object?>> ref =
        mutation<Map<String, Object?>, Map<String, Object?>>(
          operationName,
          decode: _sameMap,
          variables: variables,
          encodeVariables: _sameMap,
        );
    return (await ref.execute()).data;
  }

  /// A reference to the query [operationName] with [variables].
  ///
  /// [decode] turns the `data` map of a response into `Data`. [encodeVariables] turns [variables]
  /// into the map that is sent; without it, [variables] must be a map already, or null.
  ///
  /// Throws an [ArgumentError] when [operationName] is empty, and a [StateError] after [close].
  QueryRef<Data, Variables> query<Data, Variables>(
    String operationName, {
    required Data Function(Map<String, Object?> data) decode,
    Variables? variables,
    Map<String, Object?> Function(Variables variables)? encodeVariables,
  }) {
    _checkOpen();
    return newQueryRef<Data, Variables>(
      this,
      operationName,
      decode: decode,
      variables: variables,
      encodeVariables: encodeVariables,
    );
  }

  /// A reference to the mutation [operationName] with [variables].
  ///
  /// [decode] and [encodeVariables] are those of [query].
  ///
  /// Throws an [ArgumentError] when [operationName] is empty, and a [StateError] after [close].
  MutationRef<Data, Variables> mutation<Data, Variables>(
    String operationName, {
    required Data Function(Map<String, Object?> data) decode,
    Variables? variables,
    Map<String, Object?> Function(Variables variables)? encodeVariables,
  }) {
    _checkOpen();
    return newMutationRef<Data, Variables>(
      this,
      operationName,
      decode: decode,
      variables: variables,
      encodeVariables: encodeVariables,
    );
  }

  /// Sends the operation [operationName] of [kind] and gives the response of the service, with
  /// its GraphQL errors, if any, still in it.
  ///
  /// The references call it. [variables] must already follow the value rules: they are sent as
  /// they are. Each attempt gets its own tokens; see [OperationRunner] for the one retry.
  ///
  /// Throws a [StateError] after [close], and a [DataConnectException]: `client-closed` when
  /// [close] runs while it is in flight; the status of a
  /// failed call in kebab case (`unauthenticated`, `not-found`, `unavailable`, …);
  /// `invalid-response` when the response could not be read; `deadline-exceeded` when an attempt
  /// ran out of time; `aborted`, with nothing sent for the new user, when the signed-in user or
  /// the Auth provider changed while the call waited for its tokens or before its retry (a call
  /// made with no user is sent without an Auth token instead when a user signs in meanwhile), or
  /// when no token fetch gave a token known to be the signed-in user's (see [OperationRunner]). No
  /// such exception has a `cause`, and its message names only the failure.
  /// Throws a [StateError] when the app has no app id, or on the web no API key; nothing is sent
  /// then.
  @internal
  Future<WireResponse> send(
    OperationKind kind,
    String operationName,
    Map<String, Object?>? variables,
  ) async => (await _send(kind, operationName, variables)).response;

  /// [send], with what the attempt that was answered carried (see [RunOutcome]).
  Future<_Sent> _send(
    OperationKind kind,
    String operationName,
    Map<String, Object?>? variables, {
    void Function()? onSend,
  }) async {
    if (_isClosedOrClose()) {
      throw _closedError();
    }
    final bool mutation = kind == OperationKind.mutation;
    if (mutation) {
      // A query that starts after this mutation must not get a response the service produced
      // before it, and no cached result whose request started before it is fresh.
      _sharedQueries.clear();
      _cache?.mutated();
    }
    try {
      _checkOptionsPresent();
      // The runner counts what the provider announces during its token waits.
      _watchAuth();
      final OperationTransport transport = _transport ??= _transportFactory(
        _config,
      );
      final RunOutcome outcome = await _runner.run(
        transport,
        kind,
        operationName,
        variables,
        onSend: onSend,
      );
      final WireResult result = outcome.result;
      switch (result) {
        case WireResponse():
          return (
            response: result,
            sentWithAuth: outcome.sentWithAuth,
            authUserId: outcome.authUserId,
          );
        case WireFailure():
          throw exceptionOfFailure(result);
      }
    } finally {
      if (mutation) {
        // Whatever the outcome (a timeout too): a query that straddled the mutation is not
        // fresh either.
        _cache?.mutated();
      }
    }
  }

  /// The result of the query [operationName] with [variables] by [policy]: from the cache, or
  /// from the server through [sendQuery].
  ///
  /// Without a cache, [FetchPolicy.preferCache] and [FetchPolicy.serverOnly] ask the server.
  /// [FetchPolicy.cacheOnly] never sends: it throws `cache-miss` when the cache has no entry
  /// for the caller, or the instance has no cache. A cache hit joins no request and reaches no
  /// `subscribe()` stream.
  ///
  /// Throws a [StateError] after [close], and what [sendQuery] throws.
  @internal
  Future<FetchedQuery> fetchQuery(
    String operationName,
    Map<String, Object?>? variables,
    FetchPolicy policy,
  ) async {
    if (_isClosedOrClose()) {
      throw _closedError();
    }
    if (policy != FetchPolicy.serverOnly) {
      final CacheHit? hit = _cache == null
          ? null
          : await _readCache(
              operationIdOf(operationName, variables),
              staleAllowed: policy == FetchPolicy.cacheOnly,
            );
      if (hit != null) {
        return (
          response: WireResponse(
            data: hit.data,
            errors: const <GraphqlError>[],
          ),
          fetchTime: hit.fetchTime,
          source: DataSource.cache,
        );
      }
      if (policy == FetchPolicy.cacheOnly) {
        throw DataConnectException(
          DataConnectExceptionCode.cacheMiss,
          message: _cache == null
              ? 'This instance has no cache, so cacheOnly never has a result.'
              : 'The cache has no result of this query for the caller.',
        );
      }
    }
    final FetchedResponse fetched = await sendQuery(operationName, variables);
    return (
      response: fetched.response,
      fetchTime: fetched.fetchTime,
      source: DataSource.server,
    );
  }

  /// The cached entry of [operationId] for the caller of now, fresh or (with [staleAllowed])
  /// not; null for a miss and when the cache may not answer this caller.
  ///
  /// For a signed-in user the caller is read, its partition taken and the entry read in one
  /// synchronous turn. A caller without a user is answered only after its Auth provider said
  /// that it holds no token ([QueryCache.holdsNoToken]); that is a wait, so the caller is read
  /// again after it and the read made in that turn. A user who signed in meanwhile gets a miss.
  ///
  /// Throws `client-closed` when the instance closes during that wait.
  ///
  /// [onHit] is called with a hit in the turn of its read, before this future completes.
  Future<CacheHit?> _readCache(
    String operationId, {
    required bool staleAllowed,
    void Function(CacheHit hit)? onHit,
  }) async {
    final QueryCache cache = _cache!;
    if (!_watchAuthForCache()) {
      return null;
    }
    final Caller caller = _caller();
    IdentityPartition? partition = cache.partitionFor(caller);
    if (partition == null) {
      return null;
    }
    final Object provider = caller.provider;
    // An app without an Auth provider answers as its own and has no token to give.
    if (caller.uid == null &&
        provider is AuthTokenProvider &&
        !identical(provider, app)) {
      final bool tokenless = await cache.holdsNoToken(provider);
      if (_isClosedOrClose()) {
        throw clientClosedException();
      }
      if (!_watchAuthForCache()) {
        return null;
      }
      final Caller now = _caller();
      partition = cache.partitionFor(now);
      if (!tokenless ||
          partition == null ||
          now.uid != null ||
          !identical(now.provider, provider)) {
        return null;
      }
    }
    final CacheHit? hit = cache.read(
      partition,
      operationId,
      staleAllowed: staleAllowed,
    );
    if (hit != null) {
      onHit?.call(hit);
    }
    return hit;
  }

  /// Hands the cached entry of [operationId], however old, to [deliver] for the first listener
  /// of a `subscribe()` group, in the turn it was read for the caller of that turn. Never
  /// throws.
  Future<void> _cachedForSubscribe(
    String operationId,
    void Function(CacheHit hit) deliver,
  ) async {
    if (_isClosedOrClose()) {
      return;
    }
    try {
      await _readCache(operationId, staleAllowed: true, onHit: deliver);
    } on Object {
      // Closed during the wait, or a decode of the stream's own: nothing from the cache.
    }
  }

  /// [_watchAuth] before a cache read. When the provider cannot be listened to, a sign-out
  /// would not be seen: the instance then runs without a cache, and false is returned.
  bool _watchAuthForCache() {
    try {
      _watchAuth();
      return true;
    } on Object catch (error) {
      _cache?.disableUnwatched(error);
      return false;
    }
  }

  /// Deletes every cached result of this instance's scope (this app, connector and server
  /// address): those of the signed-in user, those fetched with nobody signed in, and what
  /// earlier users left in the store, in memory and on disk.
  ///
  /// Responses of requests in flight are not stored afterwards. Does nothing without a cache.
  /// A store that cannot delete logs a warning; nothing is thrown for it.
  ///
  /// Throws a [StateError] after [close].
  Future<void> clearCache() async {
    _checkOpen();
    _cache?.clear();
  }

  /// Sends the query [operationName] with [variables], or joins the request of an identical
  /// query in flight: same [variables] by `operationIdOf` and same signed-in user. Every caller
  /// of one request gets the same response and arrival time, or the same error of [send].
  ///
  /// A response without GraphQL errors and with data also reaches the `subscribe()` streams of
  /// its id, once per request, when the signed-in user did not change since the request started
  /// (also not there and back) and no request of the id that started later has published already. A caller that stops waiting does not stop the
  /// request: it ends when its `requestTimeout` does, or with the Auth retry of [OperationRunner]
  /// after up to about twice that.
  ///
  /// After [close] it fails with a [StateError] at once and joins nothing.
  @internal
  Future<FetchedResponse> sendQuery(
    String operationName,
    Map<String, Object?>? variables,
  ) {
    if (_isClosedOrClose()) {
      return Future<FetchedResponse>.error(_closedError());
    }
    _watchAuth();
    final String operationId = operationIdOf(operationName, variables);
    final Caller caller = _caller();
    final (String?, String) key = (caller.uid, operationId);
    final Future<FetchedResponse>? shared = _sharedQueries[key];
    if (shared != null) {
      return shared;
    }
    final Future<FetchedResponse> request = _sendQuery(
      caller,
      // The partition of the caller the runner reads in this turn: the only one the response
      // may be stored in.
      _cache?.partitionFor(caller),
      operationId,
      operationName,
      variables,
    );
    _sharedQueries[key] = request;
    void leave() {
      if (identical(_sharedQueries[key], request)) {
        _sharedQueries.remove(key);
      }
    }

    request.then<void>((_) => leave(), onError: (Object _) => leave());
    return request;
  }

  /// Listens to `onTokenChanged` of the current Auth provider, which the app may have replaced
  /// since the last call.
  ///
  /// A token change ends every share and drops the data kept for later `subscribe()` listeners:
  /// both came from the token before. A replaced provider does the same and also keeps the
  /// responses of its requests in flight from the streams: two providers may both have no user
  /// id, so the id cannot tell their data apart. The cache follows both
  /// ([QueryCache.authChanged]).
  ///
  /// The provider counts as watched only once the listen succeeded. When it throws (a
  /// single-subscription stream that is already listened to), the error reaches the caller and
  /// the next call tries again; no query runs unwatched.
  void _watchAuth() {
    final AuthTokenProvider provider = app.authProvider;
    if (identical(provider, _watchedAuth)) {
      return;
    }
    _sharedQueries.clear();
    subscriptions.forget(inFlight: true);
    _authEvents++;
    // The partition of the provider before is left now; a user's is deleted, and so is what
    // the store holds for the user watched before. At the first watch there is no such user.
    _cache?.authChanged(
      _caller(),
      previousUid: _watchedUid,
      replaced: _watchedUid != null,
    );
    _watchedUid = null;
    unawaited(_authSubscription?.cancel());
    _authSubscription = null;
    _watchedAuth = null;
    _authSubscription = provider.onTokenChanged.listen(
      (AuthTokenChange _) => _forgetToken(),
      onError: (Object _) => _forgetToken(),
    );
    _watchedAuth = provider;
    _watchedUid = _uid();
  }

  /// The watched provider announced a change (or an error): a new token, or another user.
  ///
  /// When the user id differs from the one last announced, the responses of the requests in
  /// flight are kept from the streams too: the data of a user must not reach the listeners once
  /// that user was signed out, also when the same user is signed in again by the time the
  /// response arrives. A new token of the same user leaves them, as the Auth retry of a request
  /// causes one itself.
  ///
  /// This relies on the announcements: a change of user there and back that the provider never
  /// announced is not seen here. The request itself went out for its user (see
  /// [OperationRunner]), and its response is published while that user is signed in.
  void _forgetToken() {
    _authEvents++;
    _sharedQueries.clear();
    if (_isClosedOrClose()) {
      return;
    }
    final Caller caller = _caller();
    final String? uid = caller.uid;
    final String? previousUid = _watchedUid;
    subscriptions.forget(
      inFlight: uid != previousUid,
      sameUser: uid != null && uid == previousUid,
    );
    _watchedUid = uid;
    // Another user, or none: the partition of the user before is deleted now, also when this
    // instance does not hold it open. The same user: a new generation, so nothing fetched under
    // the token before is fresh.
    _cache?.authChanged(caller, previousUid: previousUid);
  }

  /// [_watchAuth] for a `subscribe()` stream that gets its first listener: what the hub kept
  /// under a replaced provider must go before it is replayed. A closed instance is left to the
  /// hub, which ends the stream.
  void _watchAuthOfJoin() {
    if (!_isClosedOrClose()) {
      _watchAuth();
    }
  }

  Future<FetchedResponse> _sendQuery(
    Caller caller,
    IdentityPartition? partition,
    String operationId,
    String operationName,
    Map<String, Object?>? variables,
  ) async {
    int sequence = subscriptions.nextSequence();
    final int? generation = partition?.generation;
    final _Sent sent = await _send(
      OperationKind.query,
      operationName,
      variables,
      // The service reads the data after the attempt is sent, and the second attempt (after an
      // Auth refusal) goes out long after the call started: a number of the start would rank its
      // data below that of requests sent before it. The generation stays that of the start.
      onSend: () => sequence = subscriptions.resequence(sequence),
    );
    final WireResponse response = sent.response;
    final DateTime fetchTime = now();
    final Map<String, Object?>? data = response.data;
    if (response.errors.isEmpty && data != null) {
      // A provider replaced while the request was in flight is noticed here at the latest.
      // [caller] was read in the synchronous turn in which the runner read the caller of the
      // call, and the runner sent it only for that caller (without an Auth token when there was
      // no user).
      _watchAuth();
      final IdentityPartition? own =
          partition != null && _mayStore(caller, partition, sent)
          ? partition
          : null;
      subscriptions.publish(
        operationId,
        data,
        fetchTime,
        uid: caller.uid,
        sequence: sequence,
        entityIds: response.entityIdsMalformed
            ? const <EntityIdsAtPath>[]
            : response.entityIds,
        newer: own == null
            ? null
            : (Set<String> keys) => _cache!.newerThan(own, keys, sequence),
      );
      if (own != null && generation != null) {
        // The streams of other queries that show one of the entities stored get its newer
        // values, as upstream republishes them (docs/data_connect_entity_cache.md).
        subscriptions.refresh(
          _cache!.write(
            own,
            generation,
            operationId,
            data,
            fetchTime,
            sequence,
            entityIds: response.entityIds,
            entityIdsMalformed: response.entityIdsMalformed,
          ),
          uid: caller.uid,
          sequence: sequence,
        );
      }
    }
    return (response: response, fetchTime: fetchTime);
  }

  /// Whether the data of a query response may be stored in [partition], the partition of
  /// [caller] when the request started, and shared with the streams that show data of it.
  ///
  /// Not:
  /// - when the caller of now has another partition: the user or the provider changed while the
  ///   request was in flight (a change there and back that was announced left the partition
  ///   too). The callers of the request still get their response;
  /// - for a caller without a user, when the attempt carried an Auth token: a provider with a
  ///   token and no user id (a service account) never adds to what callers without a token
  ///   read;
  /// - for a user, when the attempt carried no Auth token or one that names another user. The
  ///   runner sends no such attempt; this is the second check, on the same
  ///   [RunOutcome.authUserId].
  bool _mayStore(Caller caller, IdentityPartition partition, _Sent sent) {
    if (!identical(_cache!.partitionFor(_caller()), partition)) {
      return false;
    }
    final String? uid = caller.uid;
    final String? tokenUser = sent.authUserId;
    return uid == null
        ? !sent.sentWithAuth
        : sent.sentWithAuth && (tokenUser == null || tokenUser == uid);
  }

  /// Closes the connection. The cache is closed and its stored results are kept.
  ///
  /// Calls in flight throw a [DataConnectException] with the code `client-closed`, and the streams
  /// of `subscribe()` obtained before get that error and close, also when they are listened to
  /// later; later calls, `subscribe()` included, throw a [StateError]. It is
  /// idempotent: calling it again returns the same future. It runs by itself when the app is
  /// deleted.
  ///
  /// The instance does not close an `httpClient` it was given.
  Future<void> close() {
    if (!_closed) {
      _closed = true;
      _closeDone.complete(_close());
    }
    return _closeDone.future;
  }

  /// Throws [_closedError] after [close] or once the app is deleted (also before its event).
  void _checkOpen() {
    if (_isClosedOrClose()) {
      throw _closedError();
    }
  }

  static StateError _closedError() =>
      StateError('This DataConnect instance was closed.');

  Future<void> _close() async {
    _sharedQueries.clear();
    // Not awaited: the Auth subscription is on the caller's own stream, whose cancel may never
    // complete; the hub's streams and the transport are this instance's own.
    unawaited(_deleteSubscription.cancel());
    unawaited(_authSubscription?.cancel());
    await subscriptions.close();
    _cache?.close();
    await _transport?.close();
  }

  /// [close] for the callers that cannot wait for it. A failure to close the transport is
  /// logged by its type; its text is not kept.
  void _closeQuietly() {
    close().then<void>(
      (_) {},
      onError: (Object error) {
        _logger(
          'Data Connect: closing the connection failed with '
          '${error.runtimeType}.',
        );
      },
    );
  }

  /// The id of the signed-in user. An app without an Auth provider answers as its own provider,
  /// and its `uid` throws; such an app has no user.
  String? _uid() => _caller().uid;

  /// The Auth provider of the app and its signed-in user: who a call is made for.
  Caller _caller() {
    final AuthTokenProvider provider = app.authProvider;
    final String? uid = identical(provider, app) ? null : provider.uid;
    if (uid != null) {
      _hadUser[provider] = true;
    }
    return (provider: provider, uid: uid);
  }

  bool get _isAppDeleted {
    try {
      app.name;
      return false;
    } on StateError {
      return true;
    }
  }

  /// The app id goes out with every call and the API key with every web call; a call is never
  /// sent without them.
  void _checkOptionsPresent() {
    if (_config.appId == null) {
      throw StateError(
        'FirebaseOptions.appId is empty; Data Connect sends it with every '
        'call.',
      );
    }
    if (environment.isWeb && _config.apiKey == null) {
      throw StateError(
        'FirebaseOptions.apiKey is empty; Data Connect needs it on the web.',
      );
    }
  }

  /// The project id becomes a path segment on REST and part of a header on gRPC.
  static String _checkedProjectId(String? projectId) {
    if (projectId == null ||
        projectId == '.' ||
        projectId == '..' ||
        projectId.contains('/') ||
        !isHeaderValue(projectId)) {
      throw ArgumentError(
        'FirebaseOptions.projectId must be set, in printable ASCII, without '
        '"/", and not "." or ".."',
      );
    }
    return projectId;
  }

  /// [value] when it can be sent in a header, null when it is empty.
  static String? _checkedOption(String name, String value) {
    if (value.isEmpty) {
      return null;
    }
    if (!isHeaderValue(value)) {
      throw ArgumentError(
        'FirebaseOptions.$name cannot be sent in a header: it must be '
        'printable ASCII without a leading or trailing space',
      );
    }
    return value;
  }

  // Whole milliseconds, the precision a cached result keeps, so a result and its cached copy report the
  // same fetch time.
  static DateTime _utcNow() => DateTime.fromMillisecondsSinceEpoch(
    DateTime.now().millisecondsSinceEpoch,
    isUtc: true,
  );

  static Duration Function() _stopwatchClock() {
    final Stopwatch stopwatch = Stopwatch()..start();
    return () => stopwatch.elapsed;
  }
}

Map<String, Object?> _sameMap(Map<String, Object?> map) => map;

/// Where the warnings of an instance go when the application gave it no `logger`: the log of
/// `dart:developer`, as in the other packages. A test replaces it to read them.
@visibleForTesting
void Function(String message) debugDefaultLogger = _developerLog;

void _developerLog(String message) =>
    developer.log(message, name: 'firebase_data_connect_dart');

/// A response of the service and the time it arrived.
@internal
typedef FetchedResponse = ({WireResponse response, DateTime fetchTime});

/// What `QueryRef.execute` gets for a fetch policy: a response of the service, or a cached
/// result in the shape of one, the time it arrived from the service, and which of the two it is.
@internal
typedef FetchedQuery = ({
  WireResponse response,
  DateTime fetchTime,
  DataSource source,
});

/// A response and what the attempt it answers carried.
typedef _Sent = ({
  WireResponse response,
  bool sentWithAuth,
  String? authUserId,
});
