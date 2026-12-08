import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart' as core;
import 'package:firebase_data_connect_dart/flutterfire.dart' as compat;
import 'package:flutter/foundation.dart' show visibleForTesting;

import 'app.dart';

/// What `FirebaseDataConnectDart.use` configures; read when [FirebaseDataConnect.instanceFor]
/// creates an instance.
class DataConnectDartConfig {
  /// A configuration; every field left out keeps the default.
  const DataConnectDartConfig({
    this.tokenProviderFor,
    this.appCheckProviderFor,
  });

  /// The token provider of the calls of an app; null uses the signed-in user of the registered
  /// auth implementation.
  final TokenProviderFactory? tokenProviderFor;

  /// The App Check token provider of the calls of an app; null sends them without an App Check
  /// token.
  final AppCheckProviderFactory? appCheckProviderFor;
}

/// The Data Connect client of one connector of one FlutterFire app: FlutterFire's
/// `FirebaseDataConnect` as generated code calls it, run by `firebase_data_connect_dart`.
///
/// [instanceFor] takes the FlutterFire `FirebaseApp` of `firebase_core`, as FlutterFire's does, and
/// maps it to the `firebase_app_dart` app of the same name (see `FirebaseDataConnectDart.use` for
/// the signed-in user and App Check). Everything else ([query], [mutation],
/// [useDataConnectEmulator], the references and their results) is that of the `flutterfire.dart`
/// library of `firebase_data_connect_dart`; its README lists where that differs from FlutterFire.
///
/// [app] is the `firebase_app_dart` app, not the FlutterFire one: FlutterFire's `app` field is a
/// `firebase_core` `FirebaseApp`.
class FirebaseDataConnect extends compat.FirebaseDataConnect {
  FirebaseDataConnect._(
    super.app,
    super.connectorConfig,
    super.sdkType, {
    super.cacheSettings,
  }) : super.forApp();

  /// The configuration of the instances created from now on.
  static DataConnectDartConfig config = const DataConnectDartConfig();

  /// The instances of [instanceFor]: per FlutterFire app name, then per
  /// `connectorConfig.toJson()`, as FlutterFire caches them.
  static final Map<String, Map<String, _Instance>> _instances =
      <String, Map<String, _Instance>>{};

  /// Whether [instanceFor] has created an instance, after which [config] no longer changes
  /// anything for it.
  static bool get anyCreated => _instances.isNotEmpty;

  /// The client of [connectorConfig] in the FlutterFire [app] (by default `Firebase.app()`),
  /// created at the first call for that app and configuration and returned by later calls.
  ///
  /// [sdkType] defaults to [compat.CallerSDKType.core]. A non-null [cacheSettings] turns on the
  /// cache of whole query results, for a new instance only; it is in memory, with one warning,
  /// unless `persistentCacheStore` is set.
  ///
  /// The instance runs on the `firebase_app_dart` app of the same name, created on the first call
  /// for the app with its options (or the one another adapter of this repository made for it).
  /// When the FlutterFire app was deleted and created again under the name with the same options,
  /// a new instance is made for it; the earlier one keeps its references but no longer serves
  /// this method. Throws `firebase_core`'s `no-app` exception when the app no longer exists, a
  /// [StateError] when it was created again with other options, and an [ArgumentError] naming
  /// the part when a part of [connectorConfig] is not a host label.
  static FirebaseDataConnect instanceFor({
    core.FirebaseApp? app,
    compat.CallerSDKType? sdkType,
    required compat.ConnectorConfig connectorConfig,
    compat.CacheSettings? cacheSettings,
  }) {
    final core.FirebaseApp resolved = app ?? core.Firebase.app();
    final String key = connectorConfig.toJson();
    final Map<String, _Instance>? perApp = _instances[resolved.name];
    final _Instance? existing = perApp?[key];
    if (existing != null &&
        servesStill(
          existing.flutterFireApp,
          existing.incarnation,
          existing.dataConnect.app,
        )) {
      return existing.dataConnect;
    }
    final dart_app.FirebaseApp dartApp = dartAppFor(
      resolved,
      tokenProviderFor: config.tokenProviderFor,
      appCheckProviderFor: config.appCheckProviderFor,
    );
    final FirebaseDataConnect created = FirebaseDataConnect._(
      dartApp,
      connectorConfig,
      sdkType ?? compat.CallerSDKType.core,
      cacheSettings: cacheSettings,
    );
    _instances.putIfAbsent(resolved.name, () => <String, _Instance>{})[key] =
        _Instance(created, resolved, incarnationOf(resolved));
    return created;
  }

  /// Forgets every instance of [instanceFor], so that the next call makes a new one and
  /// `FirebaseDataConnectDart.use` may be called again; for tests. The instances are not closed:
  /// delete their apps for that.
  @visibleForTesting
  static void resetInstancesForTesting() => _instances.clear();
}

/// An instance of [FirebaseDataConnect.instanceFor], with the FlutterFire app it was made for
/// and what `incarnationOf` answered for that app then.
final class _Instance {
  _Instance(this.dataConnect, this.flutterFireApp, this.incarnation);

  final FirebaseDataConnect dataConnect;
  final core.FirebaseApp flutterFireApp;
  final Object? incarnation;
}
