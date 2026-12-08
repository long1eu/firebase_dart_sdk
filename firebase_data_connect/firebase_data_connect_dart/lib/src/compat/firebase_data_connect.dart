import 'dart:async';
import 'dart:developer' as developer;

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/src/api/connector_config.dart'
    as core;
import 'package:firebase_data_connect_dart/src/api/data_connect.dart' as core;
import 'package:firebase_data_connect_dart/src/cache/cache_store.dart' as core;
import 'package:firebase_data_connect_dart/src/compat/cache_types.dart';
import 'package:firebase_data_connect_dart/src/compat/connector_config.dart';
import 'package:firebase_data_connect_dart/src/compat/errors.dart';
import 'package:firebase_data_connect_dart/src/compat/refs.dart';
import 'package:firebase_data_connect_dart/src/environment_stub.dart'
    if (dart.library.io) 'package:firebase_data_connect_dart/src/environment_io.dart'
    as environment;
import 'package:firebase_data_connect_dart/src/errors.dart' as core;
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:firebase_data_connect_dart/src/version.dart';
import 'package:meta/meta.dart';

const String _subscribeWarning =
    'server push is not supported in $packageVersion; this stream shows results this app fetches';
const String _persistentCacheWarning =
    'CacheStorage.persistent needs FirebaseDataConnect.persistentCacheStore; '
    'the cache is in memory';

/// Builds the transport of a core client; for tests.
typedef TransportFactory = OperationTransport Function(TransportConfig config);

/// The Data Connect client of one connector of one app, with the API of FlutterFire's
/// `FirebaseDataConnect` that generated code calls.
///
/// It wraps a core `DataConnect`, created at the first operation and replaced after
/// [useDataConnectEmulator].
class FirebaseDataConnect {
  /// The client of [connectorConfig] in [app], for the caller [sdkType]. For the override
  /// package; applications call [instanceFor].
  ///
  /// Throws an [ArgumentError] naming the part when a part of [connectorConfig] is not a host
  /// label (1 to 63 of `a-z`, `0-9` and `-`, not starting or ending with `-`), or when
  /// [cacheSettings] has a negative `maxAge`. A non-null [cacheSettings] turns the cache on (see
  /// [persistentCacheStore]). [transportFactory], [logger] and [isAndroid]
  /// are for tests: the core client's transport, the sink of the warnings (by default
  /// `dart:developer`'s `log`), and whether the host is Android.
  @protected
  FirebaseDataConnect.forApp(
    this.app,
    this.connectorConfig,
    CallerSDKType sdkType, {
    CacheSettings? cacheSettings,
    @visibleForTesting TransportFactory? transportFactory,
    @visibleForTesting void Function(String message)? logger,
    @visibleForTesting bool? isAndroid,
  }) : _key = connectorConfig.toJson(),
       _connector = _checkedConnector(connectorConfig),
       _callerSdkType = sdkType == CallerSDKType.generated
           ? core.CallerSdkType.generated
           : core.CallerSdkType.base,
       _transportFactory = transportFactory,
       _logger = logger ?? _developerLog,
       _isAndroid = isAndroid ?? environment.isAndroid {
    _logOnce = LogOnce(_logger);
    if (cacheSettings != null) {
      if (cacheSettings.maxAge.isNegative) {
        throw ArgumentError('cacheSettings.maxAge must not be negative');
      }
      final core.CacheStore? store =
          cacheSettings.storage == CacheStorage.persistent
          ? persistentCacheStore
          : null;
      if (cacheSettings.storage == CacheStorage.persistent && store == null) {
        _logOnce('cache', _persistentCacheWarning);
      }
      _cache = core.CacheSettings(maxAge: cacheSettings.maxAge, store: store);
    } else {
      _cache = null;
    }
    _deletion = app.onDeleteApp.listen((String _) => _onAppDeleted());
  }

  /// The instances of [instanceFor]: per app object (by identity), then per
  /// `connectorConfig.toJson()`. FlutterFire caches per app name; a deleted app's entries are
  /// removed.
  static final Map<FirebaseApp, Map<String, FirebaseDataConnect>> _instances =
      Map<FirebaseApp, Map<String, FirebaseDataConnect>>.identity();

  /// Where a client made with `CacheSettings(storage: CacheStorage.persistent)` keeps its
  /// results: for example `sqliteCacheStore(directory)` of
  /// `package:firebase_data_connect_dart_sqlite`. Set it once, before the first [instanceFor];
  /// a client reads it when it is made. While it is null, such a client caches in memory and
  /// logs one warning.
  static core.CacheStore? persistentCacheStore;

  /// The client of [connectorConfig] in [app] (by default `Firebase.app()`), created at the first
  /// call for that app object and configuration and returned by later calls.
  ///
  /// [sdkType] defaults to [CallerSDKType.core]. A non-null [cacheSettings] turns the cache on,
  /// for a new instance only. Throws an [ArgumentError] before any operation when a part of
  /// [connectorConfig] is not a host label. [transportFactory], [logger] and [isAndroid] are for
  /// tests (see [FirebaseDataConnect.forApp]) and apply only to a new instance.
  static FirebaseDataConnect instanceFor({
    FirebaseApp? app,
    CallerSDKType? sdkType,
    required ConnectorConfig connectorConfig,
    CacheSettings? cacheSettings,
    @visibleForTesting TransportFactory? transportFactory,
    @visibleForTesting void Function(String message)? logger,
    @visibleForTesting bool? isAndroid,
  }) {
    final FirebaseApp resolved = app ?? Firebase.app();
    final String key = connectorConfig.toJson();
    final FirebaseDataConnect? existing = _instances[resolved]?[key];
    if (existing != null) {
      return existing;
    }
    final FirebaseDataConnect instance = FirebaseDataConnect.forApp(
      resolved,
      connectorConfig,
      sdkType ?? CallerSDKType.core,
      cacheSettings: cacheSettings,
      transportFactory: transportFactory,
      logger: logger,
      isAndroid: isAndroid,
    );
    _instances.putIfAbsent(
      resolved,
      () => <String, FirebaseDataConnect>{},
    )[key] = instance;
    return instance;
  }

  /// Forgets every instance of [instanceFor] and closes their core clients; for tests.
  @visibleForTesting
  static void resetInstancesForTesting() {
    final List<FirebaseDataConnect> all = <FirebaseDataConnect>[
      for (final Map<String, FirebaseDataConnect> perApp in _instances.values)
        ...perApp.values,
    ];
    _instances.clear();
    for (final FirebaseDataConnect instance in all) {
      instance._closeClient();
    }
  }

  /// The app.
  final FirebaseApp app;

  /// The connector.
  final ConnectorConfig connectorConfig;

  /// `connectorConfig.toJson()` when this instance was made: its key in [_instances].
  final String _key;
  final core.ConnectorConfig _connector;
  final core.CallerSdkType _callerSdkType;
  final TransportFactory? _transportFactory;
  final void Function(String message) _logger;
  final bool _isAndroid;
  late final LogOnce _logOnce;

  /// The cache of the core clients of this instance; null without cache settings.
  late final core.CacheSettings? _cache;
  late final StreamSubscription<String> _deletion;
  final Map<String, _TrackedQuery> _trackedQueries = <String, _TrackedQuery>{};
  EmulatorHost? _emulator;
  bool _emulatorSecure = false;
  bool _appDeleted = false;
  core.DataConnect? _core;

  core.DataConnect get _client {
    if (_appDeleted) {
      throw compatErrorOf<Object?>(core.clientClosedException());
    }
    final TransportFactory? transportFactory = _transportFactory;
    if (transportFactory == null) {
      final EmulatorHost? emulator = _emulator;
      return _core ??= emulator == null
          ? core.DataConnect(
              app,
              connector: _connector,
              callerSdkType: _callerSdkType,
              logger: _logger,
              cache: _cache,
            )
          : core.DataConnect.emulator(
              app,
              connector: _connector,
              host: emulator.host,
              port: emulator.port,
              secure: _emulatorSecure,
              callerSdkType: _callerSdkType,
              logger: _logger,
              cache: _cache,
            );
    }
    // Forwards this class's own test seam to the core client's.
    // ignore: invalid_use_of_visible_for_testing_member
    return _core ??= core.DataConnect.test(
      app,
      connector: _connector,
      emulatorHost: _emulator?.authority,
      emulatorSecure: _emulatorSecure,
      callerSdkType: _callerSdkType,
      logger: _logger,
      cache: _cache,
      transportFactory: transportFactory,
    );
  }

  /// A reference to the query [operationName], whose data [dataDeserializer] reads and whose
  /// variables [vars] (null for none) [varsSerializer] writes.
  ///
  /// Returns the reference that is already subscribed to for an equal operation id, if any. Never
  /// throws for its variables: a problem with them is an error of the first operation.
  QueryRef<Data, Variables> query<Data, Variables>(
    String operationName,
    Deserializer<Data> dataDeserializer,
    Serializer<Variables> varsSerializer,
    Variables? vars,
  ) {
    final QueryRef<Data, Variables> ref = QueryRef<Data, Variables>(
      this,
      operationName,
      dataDeserializer,
      varsSerializer,
      vars,
    );
    if (_trackedQueries.isEmpty) {
      return ref;
    }
    final String id;
    try {
      id = ref.operationId;
    } on Object {
      // Whatever the variables or their serializer throw is an error of the first operation.
      return ref;
    }
    final QueryRef<Object?, Object?>? tracked = _trackedQueries[id]?.ref;
    return tracked is QueryRef<Data, Variables> ? tracked : ref;
  }

  /// A reference to the mutation [operationName], whose data [dataDeserializer] reads and whose
  /// variables [vars] (null for none) [varsSerializer] writes.
  MutationRef<Data, Variables> mutation<Data, Variables>(
    String operationName,
    Deserializer<Data> dataDeserializer,
    Serializer<Variables> varsSerializer,
    Variables? vars,
  ) {
    return MutationRef<Data, Variables>(
      this,
      operationName,
      dataDeserializer,
      varsSerializer,
      vars,
    );
  }

  /// Targets the emulator at [host] and [port] (over TLS when [isSecure]) from the next operation
  /// on, including for references made before.
  ///
  /// [host] is a name or an IP address; an IPv6 address may be in brackets. With
  /// [automaticHostMapping] on Android, `localhost` and `127.0.0.1` become `10.0.2.2`. Throws an
  /// [ArgumentError] (which never repeats the input) for a host or port the emulator rules
  /// refuse. The current core client is closed: calls still in flight on it, and streams of
  /// [QueryRef.subscribe] made before, end with an error whose cause has the code `client-closed`.
  void useDataConnectEmulator(
    String host,
    int port, {
    bool automaticHostMapping = true,
    bool isSecure = false,
  }) {
    final bool mapped =
        automaticHostMapping &&
        _isAndroid &&
        (host == 'localhost' || host == '127.0.0.1');
    final String target = mapped ? '10.0.2.2' : host;
    _emulator = EmulatorHost(
      target.startsWith('[') && target.endsWith(']')
          ? target.substring(1, target.length - 1)
          : target,
      port,
    );
    _emulatorSecure = isSecure;
    _closeClient();
  }

  void _onAppDeleted() {
    _appDeleted = true;
    final Map<String, FirebaseDataConnect>? perApp = _instances[app];
    if (perApp != null && identical(perApp[_key], this)) {
      perApp.remove(_key);
      if (perApp.isEmpty) {
        _instances.remove(app);
      }
    }
    _closeClient();
    unawaited(_deletion.cancel());
  }

  void _closeClient() {
    final core.DataConnect? previous = _core;
    _core = null;
    if (previous != null) {
      unawaited(
        previous.close().catchError((Object error) {
          _logger('closing the previous client failed: ${error.runtimeType}');
        }),
      );
    }
  }

  static void _developerLog(String message) =>
      developer.log(message, name: 'firebase_data_connect_dart');

  static core.ConnectorConfig _checkedConnector(ConnectorConfig config) {
    return core.ConnectorConfig(
      location: config.location,
      serviceId: config.serviceId,
      connector: config.connector,
    )..check();
  }
}

/// A subscribed query reference and its number of listeners.
final class _TrackedQuery {
  _TrackedQuery(this.ref);

  final QueryRef<Object?, Object?> ref;
  int listeners = 0;
}

/// The core client of [dataConnect], created at its first operation. Internal to the compat
/// library.
///
/// Throws a [DataConnectError] whose cause has the code `client-closed` after the app was deleted.
core.DataConnect coreClientOf(FirebaseDataConnect dataConnect) =>
    dataConnect._client;

/// Records a listener of [ref]'s subscription and logs the one subscribe warning of
/// [dataConnect]. Internal to the compat library.
void addQueryListener(
  FirebaseDataConnect dataConnect,
  QueryRef<Object?, Object?> ref,
) {
  dataConnect._logOnce('subscribe', _subscribeWarning);
  dataConnect._trackedQueries
          .putIfAbsent(ref.operationId, () => _TrackedQuery(ref))
          .listeners +=
      1;
}

/// Removes a listener recorded by [addQueryListener]. Internal to the compat library.
void removeQueryListener(
  FirebaseDataConnect dataConnect,
  QueryRef<Object?, Object?> ref,
) {
  final _TrackedQuery? tracked = dataConnect._trackedQueries[ref.operationId];
  if (tracked == null) {
    return;
  }
  tracked.listeners -= 1;
  if (tracked.listeners <= 0) {
    dataConnect._trackedQueries.remove(ref.operationId);
  }
}
