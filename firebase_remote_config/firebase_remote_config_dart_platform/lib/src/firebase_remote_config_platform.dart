import 'dart:async';
import 'dart:convert';

import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_installations_dart/firebase_installations_dart.dart'
    as fis;
import 'package:firebase_remote_config_dart/firebase_remote_config_dart.dart'
    as rc;
import 'package:firebase_remote_config_dart_platform/src/app.dart';
import 'package:firebase_remote_config_dart_platform/src/default_store.dart';
import 'package:firebase_remote_config_dart_platform/src/errors.dart';
import 'package:firebase_remote_config_dart_platform/src/value.dart';
import 'package:firebase_remote_config_platform_interface/firebase_remote_config_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// What `FirebaseRemoteConfigDart.use` configures; read when a per-app
/// instance creates its clients.
class DartRemoteConfigConfig {
  /// A configuration; null values take the defaults.
  const DartRemoteConfigConfig({
    this.store,
    this.httpClient,
    this.languageCode,
    this.analyticsFor,
  });

  /// The store of Installations and Remote Config; the default store
  /// ([defaultStore]) when null.
  final fis.KeyValueStore? store;

  /// The HTTP client of both clients; each creates and closes its own when
  /// null.
  final http.Client? httpClient;

  /// The `language_code` of the fetches; the platform's locale when null.
  final String? languageCode;

  /// Gives the A/B testing connector of each FlutterFire app (the `analytics`
  /// argument of its `FirebaseRemoteConfig`); none when null.
  final rc.RemoteConfigAnalytics Function(FirebaseApp app)? analyticsFor;
}

/// The implementation of [FirebaseRemoteConfigPlatform] on top of
/// `firebase_remote_config_dart`: one instance per FlutterFire app.
///
/// The instance registered as [FirebaseRemoteConfigPlatform.instance] has no
/// app; the official `firebase_remote_config` asks it for the instance of each
/// app ([delegateFor]). A per-app instance creates, on first use, one
/// `FirebaseInstallations` and one `FirebaseRemoteConfig` for the
/// `firebase_app_dart` app of the same name. Settings and defaults are kept
/// here, because the client takes them as constructor arguments: the settings
/// are passed to each fetch, and the defaults answer the reads the client
/// answers without a remote value.
///
/// The clients belong to the FlutterFire app of that name and the options it
/// had when they were created. Deleting that app closes them, on every
/// platform; trying to delete the default app off the web, which throws,
/// leaves them open. While a delete runs, no clients are created (when this
/// instance itself is first created during that delete, the clients it
/// creates then are closed at the first use after the delete). At each
/// use, when the app of that name no longer exists, or exists with other
/// options (it was deleted and created again), the clients are closed, and
/// new ones are created for the app's current options.
///
/// The clients are on a `firebase_app_dart` app of their own ([ownAppName]),
/// made and deleted with them. This class never creates, uses, changes or
/// deletes the `firebase_app_dart` app with the FlutterFire app's name, which
/// the other platform packages share.
///
/// Every error of these calls is a [FirebaseException] of the plugin
/// `firebase_remote_config` (see `convertError`), except `firebase_core`'s
/// `no-app` when the app was deleted and not created again.
///
/// The reads ([getValue] and the typed getters, [getAll], [lastFetchTime],
/// [lastFetchStatus]) never throw: while the clients cannot be created they
/// answer from the defaults of [setDefaults] (else static values), the epoch
/// and [RemoteConfigFetchStatus.noFetchYet], and log the cause once.
class DartFirebaseRemoteConfig extends FirebaseRemoteConfigPlatform {
  /// The instance without an app, for
  /// [FirebaseRemoteConfigPlatform.instance].
  DartFirebaseRemoteConfig() : super();

  DartFirebaseRemoteConfig._(FirebaseApp app) : super(appInstance: app);

  /// The configuration of the clients created from now on.
  static DartRemoteConfigConfig config = const DartRemoteConfigConfig();

  static final Map<String, DartFirebaseRemoteConfig> _instances =
      <String, DartFirebaseRemoteConfig>{};

  static bool _anyStarted = false;

  /// Whether a per-app instance has created its clients, after which [config]
  /// is no longer read.
  static bool get anyStarted => _anyStarted;

  /// The instance of [app], created on first use with its deletion service
  /// registered on [app], so that a delete that starts before the clients
  /// are created stops their creation.
  static DartFirebaseRemoteConfig forApp(FirebaseApp app) =>
      _instances.putIfAbsent(
        app.name,
        () => DartFirebaseRemoteConfig._(app).._registerService(app),
      );

  RemoteConfigSettings _settings = RemoteConfigSettings(
    fetchTimeout: const Duration(seconds: 60),
    minimumFetchInterval: const Duration(hours: 12),
  );

  Map<String, String> _defaults = const <String, String>{};

  rc.FirebaseRemoteConfig? _client;

  /// The deletion service this instance registered last.
  _RemoteConfigClients? _service;

  fis.FirebaseInstallations? _installations;

  /// The `firebase_app_dart` app the clients are on, which only this instance
  /// deletes.
  dart_app.FirebaseApp? _ownApp;

  /// The wait of [_restored] for [_client].
  Future<void>? _restoring;

  /// The options of the FlutterFire app [_client] was created for.
  FirebaseOptions? _clientOptions;

  /// Whether a read logged that the clients cannot be created, since the
  /// last time they could.
  bool _readFailureLogged = false;

  /// The `firebase_remote_config_dart` client of this instance's app, created
  /// on first use with [config], for the FlutterFire app that has the name of
  /// [app] now.
  ///
  /// When that app no longer exists, or has other options than the ones the
  /// client was created for, the clients are closed first; with other
  /// options, new ones are created.
  ///
  /// Throws `firebase_core`'s `no-app` [FirebaseException] when the app was
  /// deleted and not created again. Otherwise a [FirebaseException] of the
  /// plugin `firebase_remote_config`: `internal` on the registered instance,
  /// which has no app, and while the app is being deleted, or after its delete
  /// failed; the client's code when the app's options are not enough for
  /// Remote Config.
  rc.FirebaseRemoteConfig get client => guardSync(_currentClient);

  rc.FirebaseRemoteConfig _currentClient() {
    final FirebaseApp? stored = appInstance;
    if (stored == null) {
      throw internalError(
        'This is the registered instance of '
        'firebase_remote_config_dart_platform, which has no app: use '
        'FirebaseRemoteConfig.instanceFor(app: ...).',
      );
    }
    final FirebaseApp current;
    try {
      // FlutterFire's Firebase.app throws no-app when the app was deleted;
      // it goes through as it is, as in the other platform packages of this
      // repository, and nothing is created again.
      current = Firebase.app(stored.name);
    } on FirebaseException {
      unawaited(_dropClients());
      rethrow;
    }
    final _RemoteConfigClients? service = current
        .getService<_RemoteConfigClients>();
    final rc.FirebaseRemoteConfig? existing = _client;
    if (existing != null) {
      if (identical(service, _service) &&
          _clientOptions == current.options &&
          _isListed(existing.app)) {
        return existing;
      }
      unawaited(_dropClients());
    }
    if (service?.disposed ?? false) {
      throw _beingDeleted(current.name);
    }
    return _createClients(current);
  }

  /// The error of [client] while the app named [appName] is being deleted:
  /// `firebase_core` disposed its services (this one's clients), and the
  /// clients created then would outlive the delete, because the delete
  /// forgets the services without disposing them again.
  static FirebaseException _beingDeleted(String appName) => internalError(
    'The Firebase app "$appName" was deleted (its delete is running, or '
    'failed): Remote Config creates no clients for it until the delete is '
    'done.',
  );

  rc.FirebaseRemoteConfig _createClients(FirebaseApp current) {
    // First, so that a delete of the app is seen also when the rest throws.
    if (!identical(current.getService<_RemoteConfigClients>(), _service)) {
      _registerService(current);
    }
    final dart_app.FirebaseApp ownApp = createOwnApp(current);
    fis.FirebaseInstallations? installations;
    final rc.FirebaseRemoteConfig created;
    try {
      installations = fis.FirebaseInstallations(
        ownApp,
        store: config.store ?? defaultStore(),
        httpClient: config.httpClient,
      );
      created = rc.FirebaseRemoteConfig(
        ownApp,
        installations: installations,
        httpClient: config.httpClient,
        languageCode: config.languageCode,
        analytics: config.analyticsFor?.call(current),
      );
    } catch (_) {
      unawaited(installations?.close());
      unawaited(ownApp.delete());
      rethrow;
    }
    _anyStarted = true;
    _ownApp = ownApp;
    _installations = installations;
    _clientOptions = current.options;
    return _client = created;
  }

  /// Registers a new deletion service on [app] and remembers it.
  ///
  /// A delete disposes only the services registered when it starts, then
  /// forgets the app's services. A service registered while the delete runs
  /// (this instance was created then) is forgotten without being disposed;
  /// the clients created with it stay open until the next use, which sees
  /// that the app's service is no longer [_service] and closes them.
  void _registerService(FirebaseApp app) {
    final _RemoteConfigClients service = _RemoteConfigClients(this, app.name);
    app.registerService<_RemoteConfigClients>(
      service,
      dispose: (_RemoteConfigClients clients) => clients.close(),
    );
    _service = service;
  }

  static bool _isListed(dart_app.FirebaseApp app) => dart_app.Firebase.apps.any(
    (dart_app.FirebaseApp candidate) => identical(candidate, app),
  );

  /// Forgets the clients, then closes them. Their app is deleted before the
  /// first await: the name is free for the next one.
  Future<void> _dropClients() async {
    final rc.FirebaseRemoteConfig? client = _client;
    final fis.FirebaseInstallations? installations = _installations;
    _client = null;
    _installations = null;
    _clientOptions = null;
    final dart_app.FirebaseApp? ownApp = _ownApp;
    _ownApp = null;
    _restoring = null;
    final Future<void>? closing = client?.close();
    unawaited(ownApp?.delete());
    await closing;
    await installations?.close();
  }

  /// How long [setDefaults] and [setConfigSettings] wait in all, for one
  /// client, for the stored state.
  static const Duration _restoreLimit = Duration(seconds: 2);

  /// Completes when the client has loaded what an earlier run stored, so that
  /// the reads answer from it, as the native plugins do from
  /// `Firebase.initializeApp` on. Never fails: without a client, when the load
  /// fails or after [_restoreLimit] it just completes; `ensureInitialized`
  /// reports the failure.
  Future<void> _restored() async {
    try {
      final rc.FirebaseRemoteConfig remoteConfig = client;
      await (_restoring ??= remoteConfig.ensureInitialized().timeout(
        _restoreLimit,
        onTimeout: () {},
      ));
    } on Object {
      // The reads answer from the defaults.
    }
  }

  /// The client, or null when it cannot be created: the cause is logged
  /// once, until a later use creates it.
  rc.FirebaseRemoteConfig? get _clientForRead {
    try {
      final rc.FirebaseRemoteConfig remoteConfig = client;
      _readFailureLogged = false;
      return remoteConfig;
    } on Object catch (error) {
      if (!_readFailureLogged) {
        _readFailureLogged = true;
        debugPrint(
          '[firebase_remote_config] The Remote Config client cannot be '
          'created, so reads answer from the defaults: $error',
        );
      }
      return null;
    }
  }

  @override
  FirebaseRemoteConfigPlatform delegateFor({required FirebaseApp app}) =>
      forApp(app);

  /// The map is ignored: there are no values from a native side.
  @override
  FirebaseRemoteConfigPlatform setInitialValues({
    required Map<dynamic, dynamic> remoteConfigValues,
  }) => this;

  /// The time of the last successful fetch, or the epoch (UTC) before one or
  /// while the client cannot be created.
  @override
  DateTime get lastFetchTime =>
      _clientForRead?.info.lastSuccessfulFetchTime ??
      DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

  /// The status of the last fetch; [RemoteConfigFetchStatus.noFetchYet] while
  /// the client cannot be created.
  @override
  RemoteConfigFetchStatus get lastFetchStatus {
    final rc.FirebaseRemoteConfig? remoteConfig = _clientForRead;
    if (remoteConfig == null) {
      return RemoteConfigFetchStatus.noFetchYet;
    }
    return switch (remoteConfig.info.lastFetchStatus) {
      rc.RemoteConfigFetchStatus.noFetchYet =>
        RemoteConfigFetchStatus.noFetchYet,
      rc.RemoteConfigFetchStatus.success => RemoteConfigFetchStatus.success,
      rc.RemoteConfigFetchStatus.throttle => RemoteConfigFetchStatus.throttle,
      // `failure`, and a status added in a later firebase_remote_config_dart: the enum may grow in
      // a minor release, and a status the platform interface cannot name counts as a failed fetch.
      _ => RemoteConfigFetchStatus.failure,
    };
  }

  /// A copy of the settings of [setConfigSettings]; a fetch timeout of 60
  /// seconds and a minimum fetch interval of 12 hours before it is called.
  @override
  RemoteConfigSettings get settings => RemoteConfigSettings(
    fetchTimeout: _settings.fetchTimeout,
    minimumFetchInterval: _settings.minimumFetchInterval,
  );

  @override
  Future<bool> activate() => guard(() => client.activate());

  @override
  Future<void> ensureInitialized() => guard(() => client.ensureInitialized());

  /// Fetches with the timeout and minimum fetch interval of [settings].
  @override
  Future<void> fetch() => guard(() async {
    await client.fetch(
      minimumFetchInterval: _settings.minimumFetchInterval,
      fetchTimeout: _settings.fetchTimeout,
    );
  });

  /// The Firebase installation id (FID) the fetches of this instance send as
  /// `app_instance_id`, created on first use. A/B Testing assigns the variant
  /// to it; Analytics sends it as `_fid` (see
  /// `FirebaseRemoteConfigDart.installationIdFor`).
  Future<String> installationId() => guard(() {
    client;
    return _installations!.getId();
  });

  /// Fetches with the timeout and minimum fetch interval of [settings], then
  /// activates.
  @override
  Future<bool> fetchAndActivate() => guard(
    () => client.fetchAndActivate(
      minimumFetchInterval: _settings.minimumFetchInterval,
      fetchTimeout: _settings.fetchTimeout,
    ),
  );

  /// The active keys and the keys of [setDefaults], each as [getValue].
  @override
  Map<String, RemoteConfigValue> getAll() {
    final rc.FirebaseRemoteConfig? remoteConfig = _clientForRead;
    final Set<String> keys = <String>{
      ...?remoteConfig?.getAll().keys,
      ..._defaults.keys,
    };
    return <String, RemoteConfigValue>{
      for (final String key in keys) key: _valueOf(remoteConfig, key),
    };
  }

  @override
  bool getBool(String key) => getValue(key).asBool();

  @override
  int getInt(String key) => getValue(key).asInt();

  @override
  double getDouble(String key) => getValue(key).asDouble();

  @override
  String getString(String key) => getValue(key).asString();

  /// The active value of [key]; else its default from [setDefaults]; else an
  /// empty static value.
  @override
  RemoteConfigValue getValue(String key) => _valueOf(_clientForRead, key);

  RemoteConfigValue _valueOf(
    rc.FirebaseRemoteConfig? remoteConfig,
    String key,
  ) {
    final rc.RemoteConfigValue? value = remoteConfig?.getValue(key);
    if (value != null && value.source == rc.ValueSource.valueRemote) {
      return DartRemoteConfigValue(value.text, ValueSource.valueRemote);
    }
    final String? defaultValue = _defaults[key];
    if (defaultValue != null) {
      return DartRemoteConfigValue(defaultValue, ValueSource.valueDefault);
    }
    return DartRemoteConfigValue('', ValueSource.valueStatic);
  }

  /// Keeps a copy of [remoteConfigSettings] for the next fetches.
  ///
  /// A fetch timeout of zero is kept, as the client accepts it.
  ///
  /// Then waits for the stored state to load, at most two seconds (a wait
  /// shared with [setDefaults]); a store that fails or hangs does not make it
  /// fail.
  ///
  /// Throws a [FirebaseException] with the code `invalid-argument`, and keeps
  /// the settings it had, when the fetch timeout or the minimum fetch
  /// interval is negative.
  @override
  Future<void> setConfigSettings(
    RemoteConfigSettings remoteConfigSettings,
  ) async {
    final Duration timeout = remoteConfigSettings.fetchTimeout;
    final Duration interval = remoteConfigSettings.minimumFetchInterval;
    if (timeout.isNegative) {
      throw _invalidSetting('fetchTimeout must not be negative, got $timeout.');
    }
    if (interval.isNegative) {
      throw _invalidSetting(
        'minimumFetchInterval must not be negative, got $interval.',
      );
    }
    _settings = RemoteConfigSettings(
      fetchTimeout: timeout,
      minimumFetchInterval: interval,
    );
    await _restored();
  }

  static FirebaseException _invalidSetting(String message) => FirebaseException(
    plugin: remoteConfigPlugin,
    code: 'invalid-argument',
    message: message,
  );

  /// Replaces the defaults. A value of null is left out; a `List<int>` is
  /// kept as the text of its bytes decoded as UTF-8 (malformed bytes become
  /// U+FFFD), as Android decodes a byte array; any other value as its
  /// `toString()`, as Android does.
  ///
  /// Then waits for the stored state to load, at most two seconds (a wait
  /// shared with [setConfigSettings]); a store that fails or hangs does not
  /// make it fail. An activated value wins over a default.
  @override
  Future<void> setDefaults(Map<String, dynamic> defaultParameters) async {
    _defaults = Map<String, String>.unmodifiable(<String, String>{
      for (final MapEntry<String, dynamic> entry in defaultParameters.entries)
        if (entry.value != null) entry.key: _defaultText(entry.value as Object),
    });
    await _restored();
  }

  static String _defaultText(Object value) => value is List<int>
      ? utf8.decode(value, allowMalformed: true)
      : value.toString();

  /// The client's updates; listening opens the realtime connection.
  @override
  Stream<RemoteConfigUpdate> get onConfigUpdated {
    final rc.FirebaseRemoteConfig remoteConfig;
    try {
      remoteConfig = client;
    } catch (error, stackTrace) {
      return Stream<RemoteConfigUpdate>.error(error, stackTrace);
    }
    // FlutterFire has one stream for updates and errors: the warnings the Dart client reports on a
    // stream of their own come back as error events of this one, and the stream goes on after them.
    // A fatal error ends the Dart client's stream; this one gets the error and stays open, as it did
    // before the split, except after `realtime-unavailable` (realtime is off for the app). It ends
    // when the client closes (also when the app is deleted): the warnings stream ends then.
    final Stream<RemoteConfigUpdate> updates = remoteConfig.onConfigUpdated.map(
      (rc.RemoteConfigUpdate update) => RemoteConfigUpdate(update.updatedKeys),
    );
    final Stream<rc.FirebaseRemoteConfigException> warnings =
        remoteConfig.onRealtimeWarning;
    return guardStream(
      Stream<RemoteConfigUpdate>.multi((
        MultiStreamController<RemoteConfigUpdate> controller,
      ) {
        late final StreamSubscription<rc.FirebaseRemoteConfigException> warning;
        late final StreamSubscription<RemoteConfigUpdate> data;
        bool ended = false;
        void end() {
          if (ended) {
            return;
          }
          ended = true;
          unawaited(warning.cancel());
          unawaited(data.cancel());
          controller.closeSync();
        }

        Object? fatal;
        warning = warnings.listen(controller.addErrorSync, onDone: end);
        data = updates.listen(
          controller.addSync,
          onError: (Object error, StackTrace stackTrace) {
            fatal = error;
            controller.addErrorSync(error, stackTrace);
          },
          onDone: () {
            final Object? error = fatal;
            if (error is rc.FirebaseRemoteConfigException &&
                error.errorCode !=
                    rc.RemoteConfigErrorCode.realtimeUnavailable) {
              // Stays open until the client closes (the warnings stream ends) or the listener cancels.
              return;
            }
            end();
          },
        );
        controller.onCancel = () async {
          ended = true;
          await warning.cancel();
          await data.cancel();
        };
      }, isBroadcast: true),
    );
  }

  /// Merges [customSignals] into the stored signals; a value of null removes
  /// a signal. A signal that breaks a limit throws a [FirebaseException] with
  /// the code `invalid-argument`, and nothing is stored.
  @override
  Future<void> setCustomSignals(Map<String, Object?> customSignals) =>
      guard(() async {
        try {
          await client.setCustomSignals(customSignals);
        } on ArgumentError catch (error) {
          throw invalidArgument(error);
        }
      });
}

/// The `firebase_core` service that closes the clients of one app, and deletes
/// the `firebase_app_dart` app they are on, when that app is deleted; nothing
/// else does.
///
/// It is registered when the per-app instance is created, and again when the
/// clients are created for an app that no longer has it (the app was deleted
/// and created again). `firebase_core` disposes the services before the
/// delete, and forgets them only when the delete succeeds. So while
/// [disposed] is true and the service is still registered, the delete runs
/// (or failed), and [DartFirebaseRemoteConfig.client] creates no clients;
/// once it is forgotten, the next use closes the clients created with it.
final class _RemoteConfigClients implements FirebaseService {
  _RemoteConfigClients(this.instance, this.appName);

  final DartFirebaseRemoteConfig instance;

  /// The name of the app this service is registered on.
  final String appName;

  /// Whether `firebase_core` disposed this service for a delete.
  bool disposed = false;

  /// Closes the clients, except for the default app off the web: there the
  /// core throws for its delete after the services are disposed (the web one
  /// deletes it), and the clients would close for an app that stays. A
  /// service that is no longer the instance's last one closes nothing: the
  /// clients belong to the newer one.
  Future<void> close() async {
    if (!kIsWeb && appName == defaultFirebaseAppName) {
      return;
    }
    disposed = true;
    if (identical(instance._service, this)) {
      await instance._dropClients();
    }
  }
}
