import 'dart:async';

import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_storage_dart/firebase_storage_dart.dart' as fs;
import 'package:firebase_storage_platform_interface/firebase_storage_platform_interface.dart';
import 'package:http/http.dart' as http;

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'app.dart';
import 'reference.dart';
import 'slot_guard.dart';

/// What `FirebaseStorageDart.use` configures; read when an instance creates
/// its client.
class DartStorageConfig {
  /// A configuration; every field left out keeps the default.
  const DartStorageConfig({
    this.tokenProviderFor,
    this.appCheckProviderFor,
    this.httpClient,
    this.maxConcurrentUploads = 8,
    this.maxUploadChunkSize,
  });

  /// The token provider of the requests of an app; null sends them without a
  /// user.
  final TokenProviderFactory? tokenProviderFor;

  /// The App Check token provider of the requests of an app; null sends them
  /// without an App Check token.
  final AppCheckProviderFactory? appCheckProviderFor;

  /// The HTTP client of every request; null uses one client shared by all
  /// instances.
  final http.Client? httpClient;

  /// `FirebaseStorage.maxConcurrentUploads` of each client.
  final int maxConcurrentUploads;

  /// `FirebaseStorage.maxUploadChunkSize` of each client.
  final int? maxUploadChunkSize;
}

/// The implementation of [FirebaseStoragePlatform] on top of
/// `firebase_storage_dart`: one instance per FlutterFire app and bucket.
///
/// The instance registered as [FirebaseStoragePlatform.instance] has no app;
/// the official `firebase_storage` asks it for the instance of each app and
/// bucket ([delegateFor]).
///
/// The client of `firebase_storage_dart` is immutable, so the setters
/// (`useStorageEmulator`, `setMax*RetryTime`) make the next operation use a
/// new client with the new configuration. Operations and tasks already started
/// keep the client they started with. All clients share one `http.Client`.
class DartFirebaseStorage extends FirebaseStoragePlatform {
  /// The instance without an app, for [FirebaseStoragePlatform.instance].
  DartFirebaseStorage() : super(bucket: '');

  DartFirebaseStorage._(FirebaseApp app, String bucket)
    : _emulator = fs.FirebaseStorage.emulatorHostFromEnvironment,
      super(appInstance: app, bucket: bucket);

  /// The configuration of the clients created from now on.
  static DartStorageConfig config = const DartStorageConfig();

  static final Map<String, DartFirebaseStorage> _instances =
      <String, DartFirebaseStorage>{};

  static http.Client? _sharedHttpClient;

  /// Whether an instance has created its client, after which [config] no
  /// longer changes anything for it.
  static bool get anyStarted =>
      _instances.values.any((DartFirebaseStorage it) => it._client != null);

  /// The instance of [app] and [bucket] (a name, without `gs://`), created on
  /// first use.
  static DartFirebaseStorage forApp(FirebaseApp app, String bucket) =>
      _instances.putIfAbsent(
        '${app.name}|$bucket',
        () => DartFirebaseStorage._(app, bucket),
      );

  static const Duration _defaultOperationRetry = Duration(minutes: 2);
  static const Duration _defaultTransferRetry = Duration(minutes: 10);

  Duration _operationRetry = _defaultOperationRetry;
  Duration _uploadRetry = _defaultTransferRetry;
  Duration _downloadRetry = _defaultTransferRetry;

  /// The `host:port` of the emulator, or null for Google's servers.
  String? _emulator;

  fs.FirebaseStorage? _client;

  /// Every client made for the FlutterFire app that [_incarnation] stands
  /// for: [_client] and those that a setter replaced while an operation or a
  /// task still ran on them. By identity: a client equals another of the same
  /// app, bucket and host, whatever its retry times.
  final Set<fs.FirebaseStorage> _clients = Set<fs.FirebaseStorage>.identity();

  /// How many operations and tasks run on each client, by [track].
  final Map<fs.FirebaseStorage, int> _running =
      Map<fs.FirebaseStorage, int>.identity();

  /// How many clients this instance keeps: [_client] and the replaced ones
  /// that still run something. For tests.
  @visibleForTesting
  int get debugClientCount => _clients.length;

  /// The `firebase_app_dart` app of [_clients].
  dart_app.FirebaseApp? _dartApp;

  /// What `incarnationOf` answered for the FlutterFire app that [_clients]
  /// were made for.
  Object? _incarnation;

  /// The client of this instance's bucket with the current settings, created
  /// on first use, for the FlutterFire app that has the name of [app] now.
  ///
  /// A client serves only the FlutterFire app it was made for. When that app
  /// was deleted and created again under the name with the same options
  /// (also when the client was made while the delete ran), or the
  /// `firebase_app_dart` app of the client was deleted, every client made for
  /// the earlier app is closed, which ends its uploads and downloads at their
  /// next request, and a new one is created for the app as it is now, with
  /// the token providers made for it. Throws `firebase_core`'s `no-app`
  /// exception when the FlutterFire app no longer exists, and a [StateError]
  /// when it was created again with other options; nothing is created then.
  fs.FirebaseStorage get client {
    if (appInstance == null) {
      throw StateError(
        'This is the registered instance of firebase_storage_dart_platform, '
        'which has no app: use FirebaseStorage.instanceFor(app: ...).',
      );
    }
    final dart_app.FirebaseApp? earlier = _dartApp;
    if (earlier != null && !servesStill(app, _incarnation, earlier)) {
      _closeClients();
    }
    final fs.FirebaseStorage? existing = _client;
    if (existing != null) {
      return existing;
    }
    // FlutterFire's Firebase.app throws no-app when the app was deleted.
    final FirebaseApp current = Firebase.app(app.name);
    if (current != app) {
      // Before anything is made for it: its tokens must not go to the
      // emulator host set for the earlier app.
      throw StateError(
        'The Firebase app "${app.name}" was deleted and created again with '
        'other options. The instances of the earlier app are not replaced: '
        'use another app name for the new options, or restart the app.',
      );
    }
    final dart_app.FirebaseApp dartApp = dartAppFor(
      current,
      tokenProviderFor: config.tokenProviderFor,
      appCheckProviderFor: config.appCheckProviderFor,
    );
    final Object? incarnation = incarnationOf(current);
    final fs.FirebaseStorage created = fs.FirebaseStorage(
      dartApp,
      bucket: bucket,
      emulatorHost: _emulator,
      retry: fs.StorageRetryPolicy(
        operation: _operationRetry,
        upload: _uploadRetry,
        download: _downloadRetry,
      ),
      // The client reads the token providers of dartApp at each request: an
      // upload held past the delete of the FlutterFire app must not send
      // with those that another package installs for the next app.
      httpClient: SlotGuardClient(
        config.httpClient ?? (_sharedHttpClient ??= http.Client()),
        app: dartApp,
        incarnation: incarnation,
        ownsInner: false,
      ),
      maxConcurrentUploads: config.maxConcurrentUploads,
      maxUploadChunkSize: config.maxUploadChunkSize,
    );
    _dartApp = dartApp;
    _incarnation = incarnation;
    _clients.add(created);
    closeWithApp(current, this, _closeClients);
    return _client = created;
  }

  /// Closes every client made so far, also those that a setter replaced, and
  /// forgets them. A client does not own the HTTP client, which stays open.
  /// Also called when the delete of the FlutterFire app starts.
  void _closeClients() {
    final List<fs.FirebaseStorage> clients = _clients.toList();
    _clients.clear();
    _running.clear();
    _client = null;
    _dartApp = null;
    _incarnation = null;
    for (final fs.FirebaseStorage client in clients) {
      client.close();
    }
  }

  /// The `firebase_app_dart` app behind the client, for its token providers.
  dart_app.FirebaseApp get dartApp => client.app;

  /// Counts [work], an operation or a task that runs on [client], until it
  /// completes. A client that a setter replaced is closed and forgotten once
  /// nothing runs on it.
  void track(fs.FirebaseStorage client, Future<Object?> work) {
    _running[client] = (_running[client] ?? 0) + 1;
    unawaited(
      work
          .then<void>((Object? _) {}, onError: (Object _) {})
          .whenComplete(() => _finished(client)),
    );
  }

  void _finished(fs.FirebaseStorage client) {
    final int? running = _running[client];
    if (running == null) {
      // Forgotten by _closeClients meanwhile.
      return;
    }
    if (running > 1) {
      _running[client] = running - 1;
      return;
    }
    _running.remove(client);
    if (!identical(client, _client) && _clients.remove(client)) {
      client.close();
    }
  }

  /// Makes the next operation create a new client. The old one is closed
  /// when nothing runs on it, now or once its last operation or task is
  /// over (it does not own the HTTP client); else with the FlutterFire app it
  /// was made for, see [client].
  void _reconfigure() {
    final fs.FirebaseStorage? old = _client;
    _client = null;
    if (old != null && !_running.containsKey(old) && _clients.remove(old)) {
      old.close();
    }
  }

  @override
  FirebaseStoragePlatform delegateFor({
    required FirebaseApp app,
    required String bucket,
  }) => forApp(app, bucket);

  @override
  int get maxOperationRetryTime => _operationRetry.inMilliseconds;

  @override
  int get maxUploadRetryTime => _uploadRetry.inMilliseconds;

  @override
  int get maxDownloadRetryTime => _downloadRetry.inMilliseconds;

  @override
  void setMaxOperationRetryTime(int time) {
    _operationRetry = Duration(milliseconds: time);
    _reconfigure();
  }

  @override
  void setMaxUploadRetryTime(int time) {
    _uploadRetry = Duration(milliseconds: time);
    _reconfigure();
  }

  @override
  void setMaxDownloadRetryTime(int time) {
    _downloadRetry = Duration(milliseconds: time);
    _reconfigure();
  }

  /// Sends the requests of this instance to the emulator at [host] and
  /// [port], over plain HTTP. Unlike Android and iOS, it may be called at any
  /// time; operations started before keep their target.
  @override
  Future<void> useStorageEmulator(String host, int port) async {
    emulatorHost = host;
    emulatorPort = port;
    _emulator = host.contains(':') && !host.startsWith('[')
        ? '[$host]:$port'
        : '$host:$port';
    _reconfigure();
  }

  @override
  ReferencePlatform ref(String path) => DartReference(this, path);
}
