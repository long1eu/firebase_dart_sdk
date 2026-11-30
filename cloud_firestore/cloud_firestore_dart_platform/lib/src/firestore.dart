import 'dart:async';

import 'package:cloud_firestore_dart/cloud_firestore_dart.dart' as fs;
import 'package:cloud_firestore_platform_interface/cloud_firestore_platform_interface.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

import 'app.dart';
import 'collection_reference.dart';
import 'document_reference.dart';
import 'errors.dart';
import 'load_bundle_task.dart';
import 'persistent_cache_index_manager.dart';
import 'query.dart';
import 'snapshots.dart';
import 'transaction.dart';
import 'write_batch.dart';

/// How the instances of [DartFirebaseFirestore] are created. Set by
/// `CloudFirestoreDart.use`.
class DartFirestoreConfig {
  /// The configuration: [openDatabase] for the disk cache (memory cache when
  /// null) and [tokenProviderFor] for the signed-in user.
  const DartFirestoreConfig({this.openDatabase, this.tokenProviderFor});

  /// Opens the SQLite database of the offline cache; see
  /// `FirebaseFirestore.instanceFor(openDatabase:)` of `cloud_firestore_dart`.
  final fs.OpenDatabase? openDatabase;

  /// The token provider of an app; see [TokenProviderFactory].
  final TokenProviderFactory? tokenProviderFor;
}

/// A [FirebaseFirestorePlatform] backed by `cloud_firestore_dart`.
///
/// Each instance stands for one FlutterFire app and database. The
/// `cloud_firestore_dart` instance behind it ([delegate]) is created on the
/// first operation: `cloud_firestore_dart` takes the opener of the disk cache
/// when an instance is created, and whether to pass it depends on the
/// [settings] the app sets before that.
class DartFirebaseFirestore extends FirebaseFirestorePlatform {
  /// The instance for [app] and [databaseId]. Without [app] it is the factory
  /// that `FirebaseFirestorePlatform.instance` holds: `cloud_firestore` asks it
  /// for the instance of each app through [delegateFor].
  DartFirebaseFirestore({FirebaseApp? app, String databaseId = '(default)'})
    : super(appInstance: app, databaseChoice: databaseId);

  /// The configuration read when an instance starts.
  static DartFirestoreConfig config = const DartFirestoreConfig();

  // By app name and database id, as a pair: the two joined into one string
  // would be the same for the app `a` with the database `b|c` and the app
  // `a|b` with the database `c`.
  static final Map<(String, String), DartFirebaseFirestore> _instances =
      <(String, String), DartFirebaseFirestore>{};
  static final Map<fs.FirebaseFirestore, DartFirebaseFirestore> _byDelegate =
      <fs.FirebaseFirestore, DartFirebaseFirestore>{};

  /// Whether any instance has created its `cloud_firestore_dart` instance.
  static bool get anyStarted => _byDelegate.isNotEmpty;

  /// The platform instance whose [delegate] is [firestore], if any.
  static DartFirebaseFirestore? forDelegate(fs.FirebaseFirestore firestore) =>
      _byDelegate[firestore];

  Settings _settings = const Settings();
  fs.FirebaseFirestore? _delegate;
  fs.FirebaseFirestore? _terminated;

  /// The `cloud_firestore_dart` instance, created on the first call.
  ///
  /// When its `firebase_app_dart` app was deleted (by another package that
  /// shares it), which shut it down, a new instance is started on a new
  /// `firebase_app_dart` app while the FlutterFire app exists; when the
  /// FlutterFire app was deleted too, this throws `firebase_core`'s `no-app`
  /// exception and starts nothing.
  fs.FirebaseFirestore get delegate => _live ?? (_delegate = _start());

  /// The running `cloud_firestore_dart` instance, or null when none was
  /// started or it was terminated. Every member that reaches the instance
  /// goes through here (or [delegate]), so that none uses one that the
  /// deletion of its `firebase_app_dart` app shut down: such an instance is
  /// set aside as terminated, as [terminate] does, and the next operation
  /// starts a new one with the [settings] set by then.
  fs.FirebaseFirestore? get _live {
    final fs.FirebaseFirestore? running = _delegate;
    if (running != null && !_isListed(running.app)) {
      _delegate = null;
      _terminated = running;
      _byDelegate.remove(running);
      return null;
    }
    return running;
  }

  /// Whether [app] is still a live `firebase_app_dart` app.
  static bool _isListed(dart_app.FirebaseApp app) => dart_app.Firebase.apps.any(
    (dart_app.FirebaseApp candidate) => identical(candidate, app),
  );

  fs.FirebaseFirestore _start() {
    final fs.FirebaseFirestore firestore = fs.FirebaseFirestore.instanceFor(
      app: dartAppFor(app, tokenProviderFor: config.tokenProviderFor),
      databaseId: databaseId,
      openDatabase: _settings.persistenceEnabled == false
          ? null
          : config.openDatabase,
    );
    final fs.Settings settings = dartSettingsOf(_settings);
    if (firestore.settings != settings) {
      // Throws failed-precondition when another package started this
      // instance already with other settings.
      guardSync(() => firestore.settings = settings);
    }
    _byDelegate[firestore] = this;
    return firestore;
  }

  /// The `cloud_firestore_dart` settings for the FlutterFire [settings].
  ///
  /// `host` may carry a port, as `useFirestoreEmulator` of `cloud_firestore`
  /// sets it (`'$host:$port'`); see [hostAndPortOf]. The disk cache is used
  /// when an `openDatabase` function was configured and `persistenceEnabled`
  /// is not false. The web-only settings are ignored.
  @visibleForTesting
  static fs.Settings dartSettingsOf(Settings settings) {
    String host = fs.Settings.defaultHost;
    int port = fs.Settings.defaultPort;
    final String? hostAndPort = settings.host;
    if (hostAndPort != null && hostAndPort.isNotEmpty) {
      (host, port) = hostAndPortOf(hostAndPort);
    }
    final int? cacheSizeBytes = settings.cacheSizeBytes;
    return fs.Settings(
      host: host,
      port: port,
      sslEnabled: settings.sslEnabled ?? true,
      persistenceEnabled: settings.persistenceEnabled ?? true,
      // Both use -1 for an unlimited cache.
      cacheSizeBytes: cacheSizeBytes ?? fs.Settings.defaultCacheSizeBytes,
    );
  }

  /// The host and the port of the FlutterFire `Settings.host` [text], the
  /// port 443 when it has none. An IPv6 host comes back without brackets, the
  /// address in lowercase, as `cloud_firestore_dart` takes it.
  ///
  /// Accepted: a name or an IPv4 address (`localhost`, `127.0.0.1`,
  /// `firestore.example.com`), each with an optional `:port`; an IPv6 address
  /// in brackets with an optional port (`[::1]`, `[fe80::1]:8080`); and an
  /// IPv6 address without brackets, alone (`::1`) or followed by `:port`, as
  /// `useFirestoreEmulator('::1', 8080)` of `cloud_firestore` sets it
  /// (`::1:8080`). An IPv6 address may carry a zone id (`fe80::1%en0`,
  /// `[fe80::1%en0]:8080`), which the gRPC transport passes to the socket; on
  /// the web ([web]) it is refused, since browsers cannot use one in a URL.
  /// A zone written as in a URL (`fe80::1%25en0`: `25` then a non-digit) is
  /// refused; a zone of digits (`fe80::1%25`, `fe80::1%251`) is kept.
  ///
  /// Throws an [ArgumentError] for a port that is not 1 to 65535, a host with
  /// a port inside it (`localhost:8080:8080`, `[::1]:8080` given as the host
  /// of `useFirestoreEmulator`), whitespace, a control character (NUL
  /// included), `/`, `@`, `?`, `#`, `\` or a leading `+` (the rule of
  /// `Settings` in `cloud_firestore_dart`), and
  /// anything else that is not one of the forms above. Its message does not
  /// repeat the text, which may hold a password.
  @visibleForTesting
  static (String, int) hostAndPortOf(String text, {bool web = kIsWeb}) {
    if (_notHostCharacters.hasMatch(text) || text.startsWith('+')) {
      throw ArgumentError(_badHost);
    }
    final (String host, int port) = _split(text);
    final int percent = host.indexOf('%');
    if (percent != -1 && _encodedZone.hasMatch(host.substring(percent + 1))) {
      // `%25` is how a URL writes `%` (RFC 6874): `fe80::1%25en0` pasted
      // from a URL means the zone `en0`. A zone of digits only (`%25`, the
      // interface 25) is a zone of its own.
      throw ArgumentError(
        'Firestore host: an IPv6 zone id starting with %25 is URL-encoded; '
        'write the zone without %25',
      );
    }
    if (web && host.contains('%')) {
      throw ArgumentError(
        'Firestore host: an IPv6 zone id (%) cannot be used on the web, '
        'where the host becomes part of a URL; use the address without it',
      );
    }
    return (host, port);
  }

  static (String, int) _split(String text) {
    if (text.startsWith('[')) {
      final int close = text.indexOf(']');
      final String? address = close == -1
          ? null
          : _ipv6OrNull(text.substring(1, close));
      final String rest = close == -1 ? '' : text.substring(close + 1);
      final int? port = rest.isEmpty
          ? fs.Settings.defaultPort
          : rest.startsWith(':')
          ? _portOrNull(rest.substring(1))
          : null;
      if (address == null || port == null) {
        throw ArgumentError(_badHost);
      }
      return (address, port);
    }
    final int colon = text.lastIndexOf(':');
    if (colon == -1) {
      return (text, fs.Settings.defaultPort);
    }
    final String head = text.substring(0, colon);
    final int? port = _portOrNull(text.substring(colon + 1));
    if (!head.contains(':')) {
      // A name or an IPv4 address with a port.
      if (head.isEmpty || port == null) {
        throw ArgumentError(_badHost);
      }
      return (head, port);
    }
    // An IPv6 address without brackets. cloud_firestore always appends the
    // port ('$host:$port'), so the last group is read as the port whenever
    // what is before it is an IPv6 address by itself: 'fe80::1:8080' is
    // fe80::1 port 8080. A portless Settings(host: '2001:db8::1:2') is
    // therefore 2001:db8::1 port 2; brackets are the escape:
    // '[2001:db8::1:2]' is that address on port 443.
    final String? withPort = port == null ? null : _ipv6OrNull(head);
    if (withPort != null) {
      return (withPort, port!);
    }
    final String? alone = _ipv6OrNull(text);
    if (alone == null) {
      throw ArgumentError(_badHost);
    }
    return (alone, fs.Settings.defaultPort);
  }

  static const String _badHost =
      'Firestore host: expected a host name, an IPv4 address or an IPv6 '
      'address (in brackets or not), with an optional :port of 1 to 65535, '
      'and without whitespace, control characters, /, @, ?, #, \\, a leading + '
      'or a second port';

  // The class of `Settings._checkHost` in cloud_firestore_dart: with NUL and
  // the other control characters (C0, DEL, C1).
  static final RegExp _notHostCharacters = RegExp(
    r'[/@?#\\\s\x00-\x1f\x7f-\x9f]',
  );
  static final RegExp _ipv6Text = RegExp(r'^[0-9A-Fa-f:.]+$');
  static final RegExp _zoneText = RegExp(r'^[A-Za-z0-9._~-]+$');
  static final RegExp _encodedZone = RegExp(r'^25[^0-9]');
  static final RegExp _portText = RegExp(r'^[0-9]{1,5}$');

  /// [text] when it is an IPv6 address (without brackets), the address in
  /// lowercase and its zone id, if any, as given; else null. The address is
  /// checked with `Uri.parseIPv6Address`, which works on the VM and the web.
  static String? _ipv6OrNull(String text) {
    final int percent = text.indexOf('%');
    final String address = percent == -1 ? text : text.substring(0, percent);
    final String? zone = percent == -1 ? null : text.substring(percent + 1);
    if (!address.contains(':') || !_ipv6Text.hasMatch(address)) {
      return null;
    }
    if (zone != null && !_zoneText.hasMatch(zone)) {
      return null;
    }
    try {
      Uri.parseIPv6Address(address);
    } on FormatException {
      return null;
    }
    final String lowercase = address.toLowerCase();
    return zone == null ? lowercase : '$lowercase%$zone';
  }

  /// The port [text] when it is 1 to 65535, else null.
  static int? _portOrNull(String text) {
    if (!_portText.hasMatch(text)) {
      return null;
    }
    final int port = int.parse(text);
    return port >= 1 && port <= 65535 ? port : null;
  }

  /// Runs [create] when the returned broadcast stream gets its first listener,
  /// and cancels the subscription when the last listener leaves, like the
  /// method channel implementation.
  Stream<T> lazyStream<T>(Stream<T> Function() create) {
    late final StreamController<T> controller;
    StreamSubscription<T>? subscription;
    controller = StreamController<T>.broadcast(
      onListen: () {
        try {
          subscription = create().listen(
            controller.add,
            onError: controller.addError,
            onDone: controller.close,
          );
        } catch (error, stackTrace) {
          controller.addError(convertError(error, stackTrace), stackTrace);
        }
      },
      onCancel: () {
        subscription?.cancel();
        subscription = null;
      },
    );
    return controller.stream;
  }

  @override
  FirebaseFirestorePlatform delegateFor({
    required FirebaseApp app,
    required String databaseId,
  }) {
    final (String, String) key = (app.name, databaseId);
    return _instances.putIfAbsent(
      key,
      () => DartFirebaseFirestore(app: app, databaseId: databaseId),
    );
  }

  /// Called by `useFirestoreEmulator` of `cloud_firestore` on the web; on the
  /// other platforms it sets [settings] itself, after mapping `localhost` and
  /// `127.0.0.1` to `10.0.2.2` on Android. [host] is a name, an IPv4 address
  /// or an IPv6 address with or without brackets (`::1`, `[::1]`). Throws an
  /// [ArgumentError] as [hostAndPortOf] does, for example for a port inside
  /// [host], or a zone id on the web.
  @override
  void useEmulator(String host, int port) {
    final String bare = host.startsWith('[') && host.endsWith(']')
        ? host.substring(1, host.length - 1)
        : host;
    final String hostAndPort = bare.contains(':')
        ? '[$bare]:$port'
        : '$bare:$port';
    hostAndPortOf(hostAndPort);
    settings = settings.copyWith(host: hostAndPort, sslEnabled: false);
  }

  @override
  WriteBatchPlatform batch() => guardSync(() => DartWriteBatch(this));

  @override
  Future<void> clearPersistence() {
    return guard(() => (_live ?? _terminated ?? delegate).clearPersistence());
  }

  @override
  CollectionReferencePlatform collection(String collectionPath) =>
      DartCollectionReference(this, collectionPath);

  @override
  QueryPlatform collectionGroup(String collectionPath) =>
      DartQuery(this, collectionPath, isCollectionGroupQuery: true);

  @override
  Future<void> disableNetwork() => guard(() => delegate.disableNetwork());

  @override
  DocumentReferencePlatform doc(String documentPath) =>
      DartDocumentReference(this, documentPath);

  @override
  Future<void> enableNetwork() => guard(() => delegate.enableNetwork());

  @override
  Stream<void> snapshotsInSync() =>
      guardStream(lazyStream(() => delegate.snapshotsInSync()));

  @override
  LoadBundleTaskPlatform<LoadBundleTaskSnapshotPlatform> loadBundle(
    Uint8List bundle,
  ) {
    return DartLoadBundleTask(guardSync(() => delegate.loadBundle(bundle)));
  }

  @override
  Future<QuerySnapshotPlatform> namedQueryGet(
    String name, {
    GetOptions options = const GetOptions(),
  }) {
    return guard(
      () async => querySnapshotOf(
        this,
        await delegate.namedQueryGet(name, options: getOptionsOf(options)),
        behavior: options.serverTimestampBehavior,
      ),
    );
  }

  /// Runs [transactionHandler] in a `cloud_firestore_dart` transaction.
  ///
  /// When [timeout] passes first, the returned future fails with a
  /// `deadline-exceeded` [FirebaseException] and no new attempt starts; an
  /// attempt that is committing is not cancelled and may still take effect.
  @override
  Future<T?> runTransaction<T>(
    TransactionHandler<T> transactionHandler, {
    Duration timeout = const Duration(seconds: 30),
    int maxAttempts = 5,
  }) {
    return guard(() async {
      T? result;
      final fs.FirebaseFirestore running = delegate;
      await running.runTransaction<void>(
        (fs.Transaction transaction) async {
          result = await transactionHandler(
            DartTransaction(this, running, transaction),
          );
        },
        timeout: timeout,
        maxAttempts: maxAttempts,
      );
      return result;
    });
  }

  @override
  Settings get settings => _settings;

  /// Sets the settings of the `cloud_firestore_dart` instance. Throws a
  /// `failed-precondition` [FirebaseException] when it has started already
  /// (after the first operation) and [settings] differ, and an
  /// [ArgumentError] for a host that [hostAndPortOf] refuses.
  @override
  set settings(Settings settings) {
    if (settings == _settings) {
      return;
    }
    final String? host = settings.host;
    if (host != null && host.isNotEmpty) {
      // Refuses a bad host here, not at the first operation.
      hostAndPortOf(host);
    }
    final fs.FirebaseFirestore? running = _live;
    if (running != null) {
      guardSync(() => running.settings = dartSettingsOf(settings));
    }
    _settings = settings;
  }

  /// Terminates the `cloud_firestore_dart` instance. The next operation
  /// starts a new one, with the [settings] set by then; [clearPersistence]
  /// clears the cache of the terminated one until then.
  @override
  Future<void> terminate() {
    final fs.FirebaseFirestore? running = _live;
    if (running == null) {
      return Future<void>.value();
    }
    _delegate = null;
    _terminated = running;
    _byDelegate.remove(running);
    return guard(running.terminate);
  }

  @override
  Future<void> waitForPendingWrites() =>
      guard(() => delegate.waitForPendingWrites());

  @override
  // ignore: deprecated_member_use
  Future<void> setIndexConfiguration(String indexConfiguration) {
    return guard(
      // ignore: deprecated_member_use
      () => delegate.setIndexConfigurationFromJson(indexConfiguration),
    );
  }

  @override
  PersistentCacheIndexManagerPlatform? persistentCacheIndexManager() {
    final fs.PersistentCacheIndexManager? manager = guardSync(
      () => delegate.persistentCacheIndexManager,
    );
    return manager == null ? null : DartPersistentCacheIndexManager(manager);
  }

  @override
  Future<void> setLoggingEnabled(bool enabled) async {
    fs.FirebaseFirestore.setLoggingEnabled(enabled);
  }

  @override
  PipelinePlatform pipeline(List<Map<String, dynamic>> initialStages) {
    throw UnimplementedError(
      'Pipelines are not implemented by cloud_firestore_dart_platform. Use '
      'package:cloud_firestore_dart/pipelines.dart directly.',
    );
  }

  @override
  Future<PipelineSnapshotPlatform> executePipeline(
    List<Map<String, dynamic>> stages, {
    Map<String, dynamic>? options,
  }) {
    throw UnimplementedError(
      'Pipelines are not implemented by cloud_firestore_dart_platform. Use '
      'package:cloud_firestore_dart/pipelines.dart directly.',
    );
  }
}
