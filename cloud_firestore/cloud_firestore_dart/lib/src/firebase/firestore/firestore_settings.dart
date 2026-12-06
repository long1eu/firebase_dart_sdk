// File created by
// Lung Razvan <long1eu>
// on 25/09/2018

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart'
    show EmulatorHost;
import 'package:cloud_firestore_dart/src/firebase/firestore/auth/emulator_credentials_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local_cache_settings.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/long_polling_options.dart';
import 'package:collection/collection.dart';

/// The settings of a `FirebaseFirestore` instance: the backend it talks to, its local cache and its transport options.
///
/// Pass them to `FirebaseFirestore.instanceFor` when you create the instance; they cannot change while the instance runs
/// (a later `instanceFor` call with different settings throws a [StateError]). The settings are immutable: derive
/// new ones with [copyWith] and [withEmulator]. Every argument is checked in the constructor, which throws an
/// [ArgumentError] for an invalid value.
///
/// The defaults talk to production Firestore ([defaultHost]) over TLS, with a 100 MB cache that is persistent when
/// `instanceFor` gets an `openDatabase` function and in memory otherwise.
///
/// ```dart
/// final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
///   app: app,
///   settings: Settings(
///     cacheSettings: PersistentCacheSettings(sizeBytes: 50 * 1024 * 1024),
///   ),
/// );
///
/// // Against the emulator.
/// final Settings emulator = Settings().withEmulator(
///   '127.0.0.1',
///   8080,
/// );
/// ```
///
/// The class is final: it cannot be extended or implemented, so the [host] and [sslEnabled] an instance reads are
/// always the checked ones.
final class Settings {
  /// Creates settings; every argument has the default of the field of the same name.
  ///
  /// Throws an [ArgumentError] when [host] is not a plain host name or IP address (it must not contain a scheme,
  /// user info or path), when [sslEnabled] is false with the production host or with a [host] and [port] that are
  /// not those of an emulator (see [sslEnabled]), when [cacheSizeBytes] is below
  /// [minimumCacheBytes] (and not [cacheSizeUnlimited]), when both long-polling options are turned on, and for the
  /// invalid values described on [webExperimentalLongPollingOptions] and [grpcFlowControlWindow]. Throws a [StateError]
  /// when [cacheSettings] is given together with a non-default [persistenceEnabled] or [cacheSizeBytes].
  ///
  /// To use the emulator, call [withEmulator] on the result rather than passing its host here.
  Settings({
    String host = defaultHost,
    int port = defaultPort,
    bool sslEnabled = true,
    bool persistenceEnabled = true,
    int cacheSizeBytes = defaultCacheSizeBytes,
    LocalCacheSettings? cacheSettings,
    bool webExperimentalForceLongPolling = false,
    bool? webExperimentalAutoDetectLongPolling,
    WebExperimentalLongPollingOptions webExperimentalLongPollingOptions =
        const WebExperimentalLongPollingOptions(),
    int grpcFlowControlWindow = defaultGrpcFlowControlWindow,
  }) : this._(
         webExperimentalForceLongPolling: webExperimentalForceLongPolling,
         experimentalAutoDetectLongPolling:
             webExperimentalAutoDetectLongPolling,
         experimentalLongPollingOptions: webExperimentalLongPollingOptions,
         grpcFlowControlWindow: grpcFlowControlWindow,
         host: host,
         port: port,
         sslEnabled: sslEnabled,
         persistenceEnabled: persistenceEnabled,
         cacheSizeBytes: cacheSizeBytes,
         cacheSettings: cacheSettings,
         emulator: false,
         mockUserToken: null,
       );

  /// [emulator] is true only for settings made by [withEmulator]; a
  /// [mockUserToken] is rejected without it, so that the unsigned token is
  /// never sent to a production host.
  Settings._({
    required String host,
    required this.port,
    required bool sslEnabled,
    required bool persistenceEnabled,
    required int cacheSizeBytes,
    required this.cacheSettings,
    required bool emulator,
    required Object? mockUserToken,
    required this.webExperimentalForceLongPolling,
    required bool? experimentalAutoDetectLongPolling,
    required WebExperimentalLongPollingOptions experimentalLongPollingOptions,
    required int grpcFlowControlWindow,
  }) : _emulator = emulator,
       webExperimentalLongPollingOptions = _checkLongPollingOptions(
         experimentalLongPollingOptions,
       ),
       grpcFlowControlWindow = _checkGrpcFlowControlWindow(
         grpcFlowControlWindow,
       ),
       host = _resolveHost(host, port, sslEnabled),
       // ignore: prefer_initializing_formals, checked together with the host by _resolveHost.
       sslEnabled = sslEnabled,
       webExperimentalAutoDetectLongPolling = _resolveAutoDetectLongPolling(
         webExperimentalForceLongPolling,
         experimentalAutoDetectLongPolling,
       ),
       mockUserToken = _checkMockUserToken(
         mockUserToken,
         emulator,
         host,
         sslEnabled,
       ),
       persistenceEnabled = _resolvePersistenceEnabled(
         persistenceEnabled,
         cacheSizeBytes,
         cacheSettings,
       ),
       cacheSizeBytes = _resolveCacheSizeBytes(
         persistenceEnabled,
         cacheSizeBytes,
         cacheSettings,
       );

  /// The host of the production Firestore service.
  static const String defaultHost = 'firestore.googleapis.com';

  /// The port of the production Firestore service.
  static const int defaultPort = 443;

  /// Constant to use with [cacheSizeBytes] to disable garbage collection.
  static const int cacheSizeUnlimited = -1;

  /// The minimum cache size, 1 MB.
  static const int minimumCacheBytes = 1 * 1024 * 1024;
  static const int _minimumCacheBytes = minimumCacheBytes;

  /// The cache size threshold used when none is configured (100 MB).
  static const int defaultCacheSizeBytes = 100 * 1024 * 1024; // 100 MB

  /// The default of [grpcFlowControlWindow]: 256 KiB, as in the Android and
  /// JS SDKs.
  static const int defaultGrpcFlowControlWindow = 256 * 1024;

  /// The host of the Firestore backend, [defaultHost] by default.
  ///
  /// A host name or an IP address only, without scheme, user info or path. For the emulator use [withEmulator].
  ///
  /// With [sslEnabled] true it is the text that was given. With [sslEnabled] false it is the host the emulator rule
  /// read: in lowercase, and an IPv6 address in its canonical text without brackets (`[::1]` and `0:0:0:0:0:0:0:1`
  /// both read `::1`), so two spellings of one emulator give equal settings.
  final String host;

  /// The port of the Firestore backend. Defaults to 443.
  final int port;

  /// Enables or disables SSL for communication. The default is to use SSL.
  ///
  /// The requests carry the ID token and the App Check token, so SSL can be turned off only for an emulator (or a
  /// clear-text proxy on a private name). With `sslEnabled: false` the [host] and the [port] must pass the emulator
  /// host rule that Auth, Storage and Realtime Database use, or the constructor throws an [ArgumentError]:
  ///
  /// * the port is 1 to 65535;
  /// * the host is a name of letters, digits, `.` and `-` (no `_`, no `%`, no trailing dot), an IPv4 address of
  ///   four decimal parts, or an IPv6 address without a zone id;
  /// * the host is not a production host of Google or Firebase (`googleapis.com`, `run.app`, `web.app`, ... and
  ///   their subdomains);
  /// * the host is not a Cloud Workstations host (`*.cloudworkstations.dev`), which is public and reached over
  ///   TLS: keep `sslEnabled` true for it.
  ///
  /// With `sslEnabled: true` the host is not checked against that rule: the tokens go, over TLS, to the host the
  /// application configured, as in the other Firestore SDKs.
  final bool sslEnabled;

  /// Enables or disables local persistent storage. The default is to use local
  /// persistent storage.
  ///
  /// The cache is only persistent when `FirebaseFirestore.instanceFor` also gets an `openDatabase` function; without one the
  /// cache is in memory even when this is true.
  ///
  /// When [cacheSettings] is set this is derived from it: true for
  /// [PersistentCacheSettings], [IndexedDbCacheSettings] and [KeyValueCacheSettings], false for [MemoryCacheSettings].
  final bool persistenceEnabled;

  /// Sets an approximate cache size threshold for the on-disk data. If the
  /// cache grows beyond this size, Firestore will start removing data that
  /// hasn't been recently used. The size is not a guarantee that the cache will
  /// stay below that size, only that if the cache exceeds the given size,
  /// cleanup will be attempted.
  ///
  /// By default, collection is enabled with a cache size of 100 MB. The minimum
  /// value is 1 MB.
  ///
  /// When [cacheSettings] is set this is derived from it: the size of the
  /// [PersistentCacheSettings], [IndexedDbCacheSettings] or [KeyValueCacheSettings], [cacheSizeUnlimited] for
  /// [MemoryCacheSettings].
  final int cacheSizeBytes;

  /// Configures the local cache with [PersistentCacheSettings] or
  /// [MemoryCacheSettings]. It replaces [persistenceEnabled] and
  /// [cacheSizeBytes]: passing it together with a non default value of either
  /// throws a [StateError]. When null, the cache is configured by those two
  /// settings.
  ///
  /// As with [persistenceEnabled], [PersistentCacheSettings] only give a persistent cache when
  /// `FirebaseFirestore.instanceFor` gets an `openDatabase` function. [IndexedDbCacheSettings] (web only,
  /// experimental) need none, and win over that function.
  ///
  /// ```dart
  /// // A memory cache that keeps up to 10 MB of recently used documents.
  /// final Settings settings = Settings(
  ///   cacheSettings: MemoryCacheSettings(
  ///     gcSettings: MemoryLruGcSettings(sizeBytes: 10 * 1024 * 1024),
  ///   ),
  /// );
  /// ```
  final LocalCacheSettings? cacheSettings;

  /// The token sent to the Firestore emulator to authenticate the requests,
  /// set with [withEmulator] (the only way to set it: it is never sent to a
  /// host that was not configured as an emulator). Same as the `mockUserToken` option of
  /// `connectFirestoreEmulator` in the JS SDK; meant for testing security
  /// rules, it replaces the token of Firebase Auth.
  ///
  /// Either a token string, sent as is (the user is `mock-user`), or a
  /// `Map<String, Object?>` with the claims of a Firebase ID token, which is
  /// encoded as an unsigned JWT for the project of the app. The claims need a
  /// `sub` or `user_id`, which becomes the user id; missing claims get
  /// defaults. For example `{'sub': 'alice', 'email': 'alice@example.com'}`.
  final Object? mockUserToken;

  /// Web only (ignored where the client uses gRPC): always use long polling
  /// for the listen and write streams, instead of a streamed HTTP response.
  /// For networks with a proxy or an antivirus that buffers responses, which
  /// otherwise shows as listeners and writes that never complete. Less
  /// efficient. Same as `webExperimentalForceLongPolling` of the JS SDK. Cannot be
  /// combined with [webExperimentalAutoDetectLongPolling].
  final bool webExperimentalForceLongPolling;

  /// Web only (ignored where the client uses gRPC): switch a stream to long
  /// polling when its first response does not arrive in time, which is how a
  /// buffering proxy shows. On by default, unless
  /// [webExperimentalForceLongPolling] is set. The option of the same name of the
  /// JS SDK has the same purpose but detects differently.
  final bool webExperimentalAutoDetectLongPolling;

  /// Web only: options of long polling, see [WebExperimentalLongPollingOptions].
  /// Same as `webExperimentalLongPollingOptions` of the JS SDK. Throws an
  /// [ArgumentError] when [WebExperimentalLongPollingOptions.timeoutDuration] is
  /// not between 5 and 30 seconds.
  final WebExperimentalLongPollingOptions webExperimentalLongPollingOptions;

  /// The minimum long-polling timeout is hard-coded on the server, which
  /// silently ignores a smaller value (as noted in the JS SDK).
  static const int _minLongPollingTimeoutSeconds = 5;

  /// The server has no maximum and defaults to 30 seconds, which is what
  /// Watch appears to use (as noted in the JS SDK).
  static const int _maxLongPollingTimeoutSeconds = 30;

  /// Port of `validateLongPollingOptions` of the JS SDK.
  static WebExperimentalLongPollingOptions _checkLongPollingOptions(
    WebExperimentalLongPollingOptions options,
  ) {
    final num? timeoutSeconds = options.timeoutSeconds;
    if (timeoutSeconds != null) {
      if (timeoutSeconds < _minLongPollingTimeoutSeconds) {
        throw ArgumentError(
          'invalid long polling timeout: $timeoutSeconds '
          '(minimum allowed value is $_minLongPollingTimeoutSeconds)',
        );
      }
      if (timeoutSeconds > _maxLongPollingTimeoutSeconds) {
        throw ArgumentError(
          'invalid long polling timeout: $timeoutSeconds '
          '(maximum allowed value is $_maxLongPollingTimeoutSeconds)',
        );
      }
    }
    return options;
  }

  /// The HTTP/2 flow-control window of the gRPC transport, in bytes: how much
  /// the backend may send on the connection, and on each request, before the
  /// client acknowledges it. Defaults to [defaultGrpcFlowControlWindow]
  /// (256 KiB); the HTTP/2 default is 64 KiB, which limits large reads on a
  /// connection with a long round trip time. Same as `grpcFlowControlWindow`
  /// of the Android and JS SDKs (in JS, Node only). Ignored by the web
  /// transport.
  ///
  /// **Advanced setting.** A larger window makes reads of large documents
  /// faster, but on a poor connection a large response can hold back the
  /// others (head-of-line blocking). Use 65535 for the HTTP/2 default. Must be
  /// a positive number of bytes, at most 2147483647; below 65535 only the
  /// window of each request is smaller (HTTP/2 does not let the window of the
  /// connection shrink below its default).
  ///
  /// With another value than 65535 a new connection waits for the backend to
  /// acknowledge the window before its first request, about one round trip.
  final int grpcFlowControlWindow;

  static int _checkGrpcFlowControlWindow(int window) {
    if (window <= 0 || window > 2147483647) {
      throw ArgumentError.value(
        window,
        'grpcFlowControlWindow',
        'Must be a positive integer and cannot exceed 2147483647',
      );
    }
    return window;
  }

  static bool _resolveAutoDetectLongPolling(bool force, bool? autoDetect) {
    if (force && autoDetect == true) {
      throw ArgumentError(
        'webExperimentalForceLongPolling and webExperimentalAutoDetectLongPolling '
        'cannot be used together.',
      );
    }
    return autoDetect ?? !force;
  }

  /// Whether these settings were made by [withEmulator] (and the host was not
  /// changed afterwards).
  final bool _emulator;

  /// With NUL and the other control characters (C0, DEL, C1): what a resolver or a TLS name check makes of a host
  /// with one in it is not something to rely on, and such a host is not the production host for [_isProductionHost].
  static final RegExp _notHostCharacters = RegExp(
    r'[/@?#\\\s\x00-\x1f\x7f-\x9f]',
  );

  /// [host] is used as the authority of the URLs and connections of the
  /// transport. Anything that could change which server that is (a user info
  /// part, a path, a scheme) is rejected: requests carry credentials. The same
  /// rule is applied by `cloud_firestore_dart_platform`.
  static String _checkHost(String host) {
    if (host.isEmpty ||
        _notHostCharacters.hasMatch(host) ||
        host.startsWith('+')) {
      // The message does not repeat the host, which may hold a password.
      throw ArgumentError(
        'Must be a host name or an IP address, without scheme, user info, path, whitespace, control characters or a '
            'leading +',
        'host',
      );
    }
    return host;
  }

  /// Whether [host] names the production Firestore service, however it is
  /// spelled (host names are case insensitive and may end with a dot).
  static bool _isProductionHost(String host) {
    String normalized = host.trim().toLowerCase();
    while (normalized.endsWith('.')) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    return normalized == defaultHost;
  }

  /// The host that is stored for [host], [port] and [sslEnabled], after every check of the three.
  ///
  /// In this order: the character rule of [_checkHost]; TLS off with the exact production host (the error names
  /// `sslEnabled`); and, only when TLS is off, the emulator host rule (see [_emulatorHost]). With TLS on the host is
  /// stored as given and the port is not checked. Checked in every build mode: without TLS the tokens of every
  /// request are sent in clear text.
  static String _resolveHost(String host, int port, bool sslEnabled) {
    _checkHost(host);
    if (sslEnabled) {
      return host;
    }
    if (_isProductionHost(host)) {
      throw ArgumentError.value(
        sslEnabled,
        'sslEnabled',
        "You can't set the 'sslEnabled' setting unless you also set a "
            "non-default 'host'.",
      );
    }
    final EmulatorHost emulator = _emulatorHost(host, port);
    if (emulator.isCloudWorkstation) {
      // A public host: without TLS the ID token and the App Check token would cross the internet in clear text.
      throw ArgumentError(
        'A Cloud Workstations host needs sslEnabled: true (useFirestoreEmulator(host, port, sslEnabled: true), or '
            'Settings(host:, port:))',
        'host',
      );
    }
    return emulator.host;
  }

  /// [host] and [port] read by the emulator host rule of `_firebase_transport_dart` (`EmulatorHost.parse`, the one
  /// parser: nothing is split here). An IPv6 address may come with or without brackets; the brackets cannot turn a
  /// name into an address, since the parser takes only an IPv6 address inside them.
  ///
  /// Throws an [ArgumentError] that names `port` for a port outside 1 to 65535 and `host` for a refused host, its
  /// message starting with [prefix] ([_emulatorOnly] without TLS, [_tlsEmulatorOnly] for [_withTlsEmulator]). No
  /// message repeats the host, which may hold a password.
  static EmulatorHost _emulatorHost(
    String host,
    int port, {
    String prefix = _emulatorOnly,
  }) {
    if (port < 1 || port > 65535) {
      throw ArgumentError(
        '$prefix emulator host: the port must be 1 to 65535',
        'port',
      );
    }
    final String text = host.contains(':') && !host.startsWith('[')
        ? '[$host]:$port'
        : '$host:$port';
    try {
      return EmulatorHost.parse(text);
    } on ArgumentError catch (e) {
      // One of the five fixed messages of the rule; none repeats its input.
      throw ArgumentError('$prefix ${e.message}', 'host');
    }
  }

  static const String _emulatorOnly =
      'sslEnabled can be false only for an emulator:';

  static const String _tlsEmulatorOnly =
      'useFirestoreEmulator(sslEnabled: true) is only for an emulator '
      '(another host behind TLS: Settings(host:, port:)):';

  static Object? _checkMockUserToken(
    Object? mockUserToken,
    bool emulator,
    String host,
    bool sslEnabled,
  ) {
    if (mockUserToken == null) {
      return null;
    }
    if (!emulator || _isProductionHost(host) || sslEnabled) {
      // Without the host: it may hold a password.
      throw ArgumentError(
        'mockUserToken can only be used with the Firestore emulator: set it '
            'with withEmulator(host, port, mockUserToken: ...) and do not '
            'change the host, port or SSL setting afterwards',
        'host',
      );
    }
    if (mockUserToken is String) {
      return mockUserToken;
    }
    if (mockUserToken is Map<String, Object?>) {
      // Rejects a missing "sub" / "user_id" and the old "uid" claim now
      // rather than when the instance is created.
      createMockUserToken(mockUserToken);
      return Map<String, Object?>.unmodifiable(mockUserToken);
    }
    throw ArgumentError.value(
      mockUserToken,
      'mockUserToken',
      'Must be a String or a Map<String, Object?> of token claims',
    );
  }

  static bool _resolvePersistenceEnabled(
    bool persistenceEnabled,
    int cacheSizeBytes,
    LocalCacheSettings? cacheSettings,
  ) {
    if (cacheSettings == null) {
      return persistenceEnabled;
    }
    _checkNotMixed(persistenceEnabled, cacheSizeBytes);
    return cacheSettings is PersistentCacheSettings ||
        cacheSettings is IndexedDbCacheSettings ||
        cacheSettings is KeyValueCacheSettings;
  }

  static int _resolveCacheSizeBytes(
    bool persistenceEnabled,
    int cacheSizeBytes,
    LocalCacheSettings? cacheSettings,
  ) {
    if (cacheSettings == null) {
      // Not an assert: the check has to hold in release builds too.
      if (persistenceEnabled &&
          cacheSizeBytes != cacheSizeUnlimited &&
          cacheSizeBytes < _minimumCacheBytes) {
        throw ArgumentError.value(
          cacheSizeBytes,
          'cacheSizeBytes',
          'Cache size must be set to at least $_minimumCacheBytes bytes',
        );
      }
      return cacheSizeBytes;
    }
    _checkNotMixed(persistenceEnabled, cacheSizeBytes);
    return switch (cacheSettings) {
      final PersistentCacheSettings persistent => persistent.sizeBytes,
      final IndexedDbCacheSettings indexedDb => indexedDb.sizeBytes,
      final KeyValueCacheSettings keyValue => keyValue.sizeBytes,
      _ => cacheSizeUnlimited,
    };
  }

  static void _checkNotMixed(bool persistenceEnabled, int cacheSizeBytes) {
    if (!persistenceEnabled || cacheSizeBytes != defaultCacheSizeBytes) {
      throw StateError(
        'Given settings mix both cache config APIs: cacheSettings together '
        'with persistenceEnabled or cacheSizeBytes. Use only one of them.',
      );
    }
  }

  /// Returns a copy that talks to the Firestore emulator listening on [host]
  /// and [port], without SSL. Equivalent to `useEmulator` of the other
  /// SDKs; it has to be applied to the settings that are passed when the
  /// instance is created. A host that was set before is replaced.
  ///
  /// [mockUserToken] authenticates the requests to the emulator, see
  /// [Settings.mockUserToken]. Like `connectFirestoreEmulator`, the
  /// emulator options replace the previous ones: without [mockUserToken] the
  /// copy has none.
  ///
  /// Throws an [ArgumentError] when [host] is the production host ([defaultHost]), and when [host] and [port] do
  /// not pass the emulator host rule described on [sslEnabled]: a production host of Google or Firebase, a name
  /// with `_`, an IPv6 zone id, a port outside 1 to 65535. The error does not repeat the host. A Cloud Workstations
  /// host (`*.cloudworkstations.dev`) is refused here too, because these settings have no TLS: reach such an
  /// emulator with `useFirestoreEmulator(host, port, sslEnabled: true)` or with `Settings(host:, port:)`.
  ///
  /// ```dart
  /// final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
  ///   app: app,
  ///   settings: Settings().withEmulator(
  ///     '127.0.0.1',
  ///     8080,
  ///     mockUserToken: {'sub': 'alice'},
  ///   ),
  /// );
  /// ```
  Settings withEmulator(String host, int port, {Object? mockUserToken}) {
    _checkNotProduction(host);
    return _copy(
      host: host,
      port: port,
      sslEnabled: false,
      emulator: true,
      mockUserToken: mockUserToken,
    );
  }

  /// Kept beside the rule of [_resolveHost] for its message only: without it the exact production host would get the
  /// `sslEnabled` error, which names an argument the caller of [withEmulator] did not pass.
  static void _checkNotProduction(String host) {
    if (_isProductionHost(host)) {
      throw ArgumentError('The production host is not an emulator', 'host');
    }
  }

  /// The settings of `useFirestoreEmulator(host, port, sslEnabled: true)`: an emulator behind TLS, for example on
  /// Cloud Workstations. [host] and [port] pass the emulator host rule as in [withEmulator] (a production host is
  /// refused), and the copy has TLS on and no mock user token.
  Settings _withTlsEmulator(String host, int port) {
    _checkHost(host);
    _checkNotProduction(host);
    final EmulatorHost emulator = _emulatorHost(
      host,
      port,
      prefix: _tlsEmulatorOnly,
    );
    return _copy(
      host: emulator.host,
      port: emulator.port,
      sslEnabled: true,
      emulator: false,
      mockUserToken: null,
    );
  }

  /// Returns a copy of these settings with the given values replaced; a null argument keeps the current value.
  ///
  /// The values are checked as in the constructor. Turning one long-polling option on turns the other off unless
  /// both are given. Settings made by [withEmulator] keep their [mockUserToken] while the host, the port and the SSL
  /// setting stay those of the emulator; changing one of them on settings that have a token throws an
  /// [ArgumentError].
  ///
  /// ```dart
  /// final Settings base = Settings();
  /// final Settings memory = base.copyWith(
  ///   cacheSettings: const MemoryCacheSettings(),
  /// );
  /// ```
  Settings copyWith({
    String? host,
    int? port,
    bool? sslEnabled,
    bool? persistenceEnabled,
    int? cacheSizeBytes,
    LocalCacheSettings? cacheSettings,
    bool? webExperimentalForceLongPolling,
    bool? webExperimentalAutoDetectLongPolling,
    WebExperimentalLongPollingOptions? webExperimentalLongPollingOptions,
    int? grpcFlowControlWindow,
  }) {
    // The settings stay emulator settings (and keep their mock user token)
    // only while they point at the same emulator. Changing the host of
    // settings that have a token is an error: see [_checkMockUserToken].
    // The hosts are compared as the rule stores them (`LOCALHOST` is `localhost`), and only by equality of that
    // text: anything looser would keep a mock user token for another host.
    final int newPort = port ?? this.port;
    final bool newSslEnabled = sslEnabled ?? this.sslEnabled;
    final String newHost = _resolveHost(
      host ?? this.host,
      newPort,
      newSslEnabled,
    );
    final bool emulator =
        _emulator &&
        newHost == this.host &&
        newPort == this.port &&
        !newSslEnabled;
    return _copy(
      host: newHost,
      port: newPort,
      sslEnabled: newSslEnabled,
      persistenceEnabled: persistenceEnabled,
      cacheSizeBytes: cacheSizeBytes,
      cacheSettings: cacheSettings,
      experimentalForceLongPolling: webExperimentalForceLongPolling,
      experimentalAutoDetectLongPolling: webExperimentalAutoDetectLongPolling,
      experimentalLongPollingOptions: webExperimentalLongPollingOptions,
      grpcFlowControlWindow: grpcFlowControlWindow,
      emulator: emulator,
      mockUserToken: mockUserToken,
    );
  }

  Settings _copy({
    String? host,
    int? port,
    bool? sslEnabled,
    bool? persistenceEnabled,
    int? cacheSizeBytes,
    LocalCacheSettings? cacheSettings,
    bool? experimentalForceLongPolling,
    bool? experimentalAutoDetectLongPolling,
    WebExperimentalLongPollingOptions? experimentalLongPollingOptions,
    int? grpcFlowControlWindow,
    required bool emulator,
    required Object? mockUserToken,
  }) {
    final bool forceLongPolling =
        experimentalForceLongPolling ?? webExperimentalForceLongPolling;
    // The persistence flags are derived when there are cache settings, so only
    // the explicitly given ones are forwarded (and checked) in that case.
    final LocalCacheSettings? newCacheSettings =
        cacheSettings ?? this.cacheSettings;
    return Settings._(
      host: host ?? this.host,
      port: port ?? this.port,
      sslEnabled: sslEnabled ?? this.sslEnabled,
      // Flags that these settings derived from their own cache settings are not forwarded. Flags that were set
      // directly are, so that adding cache settings to them is reported as mixing both APIs, as in the constructor.
      persistenceEnabled:
          persistenceEnabled ??
          (this.cacheSettings != null || this.persistenceEnabled),
      cacheSizeBytes:
          cacheSizeBytes ??
          (this.cacheSettings == null
              ? this.cacheSizeBytes
              : defaultCacheSizeBytes),
      cacheSettings: newCacheSettings,
      webExperimentalForceLongPolling: forceLongPolling,
      // Turning one option on turns the other off, unless both are given.
      experimentalAutoDetectLongPolling:
          experimentalAutoDetectLongPolling ??
          (experimentalForceLongPolling == null
              ? webExperimentalAutoDetectLongPolling
              : null),
      experimentalLongPollingOptions:
          experimentalLongPollingOptions ?? webExperimentalLongPollingOptions,
      grpcFlowControlWindow:
          grpcFlowControlWindow ?? this.grpcFlowControlWindow,
      emulator: emulator,
      mockUserToken: mockUserToken,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Settings &&
          runtimeType == other.runtimeType &&
          host == other.host &&
          port == other.port &&
          sslEnabled == other.sslEnabled &&
          persistenceEnabled == other.persistenceEnabled &&
          cacheSizeBytes == other.cacheSizeBytes &&
          cacheSettings == other.cacheSettings &&
          webExperimentalForceLongPolling ==
              other.webExperimentalForceLongPolling &&
          webExperimentalAutoDetectLongPolling ==
              other.webExperimentalAutoDetectLongPolling &&
          webExperimentalLongPollingOptions ==
              other.webExperimentalLongPollingOptions &&
          grpcFlowControlWindow == other.grpcFlowControlWindow &&
          const DeepCollectionEquality().equals(
            mockUserToken,
            other.mockUserToken,
          );

  @override
  int get hashCode =>
      host.hashCode ^ //
      port.hashCode ^
      sslEnabled.hashCode ^
      persistenceEnabled.hashCode ^
      cacheSizeBytes.hashCode ^
      cacheSettings.hashCode ^
      webExperimentalForceLongPolling.hashCode ^
      webExperimentalAutoDetectLongPolling.hashCode ^
      webExperimentalLongPollingOptions.hashCode ^
      grpcFlowControlWindow.hashCode ^
      const DeepCollectionEquality().hash(mockUserToken);

  @override
  String toString() =>
      'Settings{host=$host, port=$port, sslEnabled=$sslEnabled, '
      'persistenceEnabled=$persistenceEnabled, cacheSizeBytes=$cacheSizeBytes, '
      'grpcFlowControlWindow=$grpcFlowControlWindow, cacheSettings=$cacheSettings, '
      'webExperimentalForceLongPolling=$webExperimentalForceLongPolling, '
      'webExperimentalAutoDetectLongPolling=$webExperimentalAutoDetectLongPolling, '
      'webExperimentalLongPollingOptions=$webExperimentalLongPollingOptions, '
      // The token is a credential: only whether there is one.
      'mockUserToken=${mockUserToken == null ? null : '<set>'}}';
}

/// The settings of `useFirestoreEmulator` of the main and the Lite library: [base] pointed at the emulator on
/// [host] and [port]. Without TLS it is `base.withEmulator(host, port)`; with [sslEnabled] the host passes the same
/// emulator host rule and the settings have TLS on. Not exported by the public libraries.
Settings emulatorSettingsOf(
  Settings base,
  String host,
  int port, {
  required bool sslEnabled,
}) {
  return sslEnabled
      ? base._withTlsEmulator(host, port)
      : base.withEmulator(host, port);
}
