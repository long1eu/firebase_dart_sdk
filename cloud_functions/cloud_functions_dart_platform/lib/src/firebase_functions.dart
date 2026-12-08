import 'dart:async';

import 'package:cloud_functions_dart/cloud_functions_dart.dart' as fd;
import 'package:cloud_functions_platform_interface/cloud_functions_platform_interface.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;

import 'app.dart';
import 'https_callable.dart';
import 'slot_guard.dart';

/// Returns the FCM registration token for a Functions call made for the
/// FlutterFire [app], or null for none.
///
/// See `FirebaseFunctionsDart.use` for how it is called.
typedef MessagingTokenFactory = Future<String?> Function(FirebaseApp app);

/// What `FirebaseFunctionsDart.use` configures; read when an instance creates
/// a client.
class DartFunctionsConfig {
  /// A configuration; every field left out keeps the default.
  const DartFunctionsConfig({
    this.tokenProviderFor,
    this.appCheckProviderFor,
    this.messagingTokenFor,
    this.httpClient,
  });

  /// The token provider of the requests of an app; null uses the signed-in
  /// user of the registered auth implementation.
  final TokenProviderFactory? tokenProviderFor;

  /// The App Check token provider of the requests of an app; null sends them
  /// without an App Check token.
  final AppCheckProviderFactory? appCheckProviderFor;

  /// The FCM registration token of a call made for an app, sent in the
  /// `Firebase-Instance-ID-Token` header; null sends no header.
  final MessagingTokenFactory? messagingTokenFor;

  /// The HTTP client of every request; null uses one client shared by all
  /// instances.
  final http.Client? httpClient;
}

/// The implementation of [FirebaseFunctionsPlatform] on top of
/// `cloud_functions_dart`: one instance per FlutterFire app and region (or
/// custom domain), as `cloud_functions` caches them.
///
/// The instance registered as [FirebaseFunctionsPlatform.instance] has no
/// app; the official `cloud_functions` asks it for the instance of each app
/// and region ([delegateFor]).
///
/// `cloud_functions` keeps the emulator of `useFunctionsEmulator` itself and
/// passes it with each callable as its `origin`. A client of
/// `cloud_functions_dart` has its emulator fixed, so an instance keeps one
/// client per origin, made on the first call, and the callables read their
/// options at each call.
class DartFirebaseFunctions extends FirebaseFunctionsPlatform {
  /// The instance without an app, for [FirebaseFunctionsPlatform.instance].
  DartFirebaseFunctions() : super(null, 'us-central1');

  DartFirebaseFunctions._(FirebaseApp super.app, super.region);

  /// The configuration of the clients created from now on.
  static DartFunctionsConfig config = const DartFunctionsConfig();

  static final Map<(String, String), DartFirebaseFunctions> _instances =
      <(String, String), DartFirebaseFunctions>{};

  static http.Client? _sharedHttpClient;

  /// Whether an instance has created a client, after which [config] no
  /// longer changes anything for it.
  static bool get anyStarted => _instances.values.any(
    (DartFirebaseFunctions it) => it._clients.isNotEmpty,
  );

  /// The instance of [app] and [region], created on first use.
  static DartFirebaseFunctions forApp(FirebaseApp app, String region) =>
      _instances.putIfAbsent((
        app.name,
        region,
      ), () => DartFirebaseFunctions._(app, region));

  /// The clients of this instance, by the origin of the emulator (the empty
  /// string without one), all made for the FlutterFire app that
  /// [_incarnation] stands for.
  final Map<String, fd.FirebaseFunctions> _clients =
      <String, fd.FirebaseFunctions>{};

  /// How many clients this instance keeps. For tests.
  @visibleForTesting
  int get debugClientCount => _clients.length;

  /// The `firebase_app_dart` app of [_clients].
  dart_app.FirebaseApp? _dartApp;

  /// What `incarnationOf` answered for the FlutterFire app that [_clients]
  /// were made for.
  Object? _incarnation;

  /// The client for the emulator at [origin] (`http://host:port`, as
  /// `useFunctionsEmulator` of `cloud_functions` builds it), or for the
  /// functions of [region] without one, created on first use for the
  /// FlutterFire app that has the name of [app] now.
  ///
  /// [region] is a region, or the URL of a custom domain (`https://...`), as
  /// the one string of `FirebaseFunctions.instanceFor` is on Android and the
  /// web. Without [origin], `FIREBASE_FUNCTIONS_EMULATOR_HOST` names the
  /// emulator when it is set.
  ///
  /// A client serves only the FlutterFire app it was made for. When that app
  /// was deleted and created again under the name with the same options, or
  /// the `firebase_app_dart` app of the client was deleted, every client made
  /// for the earlier app is closed, which ends its calls and streams, and a
  /// new one is created for the app as it is now, with the token providers
  /// made for it. Throws `firebase_core`'s `no-app` exception when the
  /// FlutterFire app no longer exists and a [StateError] when it was created
  /// again with other options; nothing is created then. Throws an
  /// [ArgumentError] for an invalid origin or custom-domain URL before
  /// anything is created, and for a region, custom domain or emulator host
  /// that `cloud_functions_dart` refuses after the `firebase_app_dart` app of
  /// the FlutterFire app was set up: that app is kept (it is the one every
  /// platform package of this repository uses for the FlutterFire app), and
  /// no client is made.
  fd.FirebaseFunctions clientFor(String? origin) {
    final FirebaseApp? stored = app;
    if (stored == null) {
      throw StateError(
        'This is the registered instance of cloud_functions_dart_platform, '
        'which has no app: use FirebaseFunctions.instanceFor(app: ...).',
      );
    }
    final dart_app.FirebaseApp? earlier = _dartApp;
    if (earlier != null && !servesStill(stored, _incarnation, earlier)) {
      unawaited(_closeClients());
    }
    final String key = origin ?? '';
    final fd.FirebaseFunctions? existing = _clients[key];
    if (existing != null) {
      return existing;
    }
    // FlutterFire's Firebase.app throws no-app when the app was deleted.
    final FirebaseApp current = Firebase.app(stored.name);
    if (current != stored) {
      // Before anything is made for it: its tokens must not go to the
      // emulator or custom domain set for the earlier app.
      throw StateError(
        'The Firebase app "${stored.name}" was deleted and created again with '
        'other options. The instances of the earlier app are not replaced: '
        'use another app name for the new options, or restart the app.',
      );
    }
    // Checked before an app is made: an invalid origin or region throws.
    final _Target target = _Target.of(region, origin);
    final dart_app.FirebaseApp dartApp = dartAppFor(
      current,
      tokenProviderFor: config.tokenProviderFor,
      appCheckProviderFor: config.appCheckProviderFor,
    );
    final Object? incarnation = incarnationOf(current);
    // The client reads the token providers of dartApp at each request: a
    // call held past the delete of the FlutterFire app must not send with
    // those that another package installs for the next app.
    final http.Client httpClient = SlotGuardClient(
      config.httpClient ?? (_sharedHttpClient ??= http.Client()),
      app: dartApp,
      incarnation: incarnation,
      ownsInner: false,
    );
    final MessagingTokenFactory? tokenFor = config.messagingTokenFor;
    final fd.FirebaseFunctions created = target.clientOn(
      dartApp,
      httpClient,
      messagingToken: tokenFor == null ? null : () => tokenFor(current),
    );
    if (_clients.isEmpty) {
      _dartApp = dartApp;
      _incarnation = incarnation;
      closeWithApp(current, this, _closeClients);
    }
    return _clients[key] = created;
  }

  /// Closes every client made so far and forgets them: their calls and
  /// streams end with `cancelled`. A client does not own the HTTP client,
  /// which stays open. Also called when the delete of the FlutterFire app
  /// starts.
  Future<void> _closeClients() async {
    final List<fd.FirebaseFunctions> clients = _clients.values.toList();
    _clients.clear();
    _dartApp = null;
    _incarnation = null;
    await Future.wait(<Future<void>>[
      for (final fd.FirebaseFunctions client in clients) client.close(),
    ]);
  }

  @override
  FirebaseFunctionsPlatform delegateFor({
    FirebaseApp? app,
    required String region,
  }) => forApp(app ?? Firebase.app(), region);

  @override
  HttpsCallablePlatform httpsCallable(
    String? origin,
    String name,
    HttpsCallableOptions options,
  ) => DartHttpsCallable(this, origin, name, options, null);

  @override
  HttpsCallablePlatform httpsCallableWithUri(
    String? origin,
    Uri uri,
    HttpsCallableOptions options,
  ) => DartHttpsCallable(this, origin, null, options, uri);
}

/// Where the calls of one client go: the emulator of an origin or of
/// `FIREBASE_FUNCTIONS_EMULATOR_HOST`, a custom domain, or a region.
final class _Target {
  const _Target({
    this.region = 'us-central1',
    this.emulatorHost,
    this.emulatorPort,
    this.customDomain,
  });

  /// The target of [regionOrDomain] and [origin]. Throws an [ArgumentError]
  /// for an origin that is not `http://host:port`.
  factory _Target.of(String regionOrDomain, String? origin) {
    final bool isDomain = _isCustomDomain(regionOrDomain);
    if (origin != null) {
      final (String host, int port) = _hostAndPortOf(origin);
      // As on Android: the emulator's URL has the region in its path, and a
      // custom domain gives way to the emulator with the default region.
      return _Target(
        region: isDomain ? 'us-central1' : regionOrDomain,
        emulatorHost: host,
        emulatorPort: port,
      );
    }
    if (isDomain) {
      final Uri? domain = Uri.tryParse(regionOrDomain);
      if (domain == null) {
        throw ArgumentError.value(
          regionOrDomain,
          'region',
          'Not a region or the URL of a custom domain',
        );
      }
      return _Target(customDomain: domain);
    }
    return _Target(region: regionOrDomain);
  }

  final String region;
  final String? emulatorHost;
  final int? emulatorPort;
  final Uri? customDomain;

  /// A client of `cloud_functions_dart` on [app] for this target. Throws an
  /// [ArgumentError] when the client refuses the region, the domain or the
  /// emulator host.
  fd.FirebaseFunctions clientOn(
    dart_app.FirebaseApp app,
    http.Client httpClient, {
    Future<String?> Function()? messagingToken,
  }) {
    final String? host = emulatorHost;
    if (host != null) {
      return fd.FirebaseFunctions.emulator(
        app,
        host: host,
        port: emulatorPort!,
        region: region,
        httpClient: httpClient,
        messagingToken: messagingToken,
      );
    }
    final Uri? domain = customDomain;
    if (domain != null) {
      return fd.FirebaseFunctions(
        app,
        customDomain: domain,
        httpClient: httpClient,
        messagingToken: messagingToken,
      );
    }
    return fd.FirebaseFunctions.emulatorFromEnvironment(
          app,
          region: region,
          httpClient: httpClient,
          messagingToken: messagingToken,
        ) ??
        fd.FirebaseFunctions(
          app,
          region: region,
          httpClient: httpClient,
          messagingToken: messagingToken,
        );
  }

  /// Whether the one string of `FirebaseFunctions.instanceFor` names a custom
  /// domain: a URL with a scheme, as Android and the web parse it. A region
  /// never contains `://`.
  static bool _isCustomDomain(String regionOrDomain) =>
      regionOrDomain.contains('://');

  /// The host and port of an origin `http://host:port`; the host of an IPv6
  /// address may be in brackets or not.
  static (String, int) _hostAndPortOf(String origin) {
    const String scheme = 'http://';
    final int colon = origin.lastIndexOf(':');
    final int? port = colon > scheme.length
        ? int.tryParse(origin.substring(colon + 1))
        : null;
    if (!origin.startsWith(scheme) || port == null) {
      throw ArgumentError.value(
        origin,
        'origin',
        'The emulator origin must be http://host:port',
      );
    }
    String host = origin.substring(scheme.length, colon);
    if (host.startsWith('[') && host.endsWith(']')) {
      host = host.substring(1, host.length - 1);
    }
    return (host, port);
  }
}
