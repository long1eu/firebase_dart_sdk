/// Runs a FlutterFire app on Linux, Windows and macOS on the pure-Dart
/// clients of this repository, with one call.
///
/// The app keeps the official API (`firebase_core`, `cloud_firestore`,
/// `firebase_auth`, ...) and calls [useFirebaseDart] before
/// `Firebase.initializeApp`:
///
/// ```dart
/// Future<void> main() async {
///   WidgetsFlutterBinding.ensureInitialized();
///   useFirebaseDart();
///   await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
///   runApp(const MyApp());
/// }
/// ```
library;

import 'package:cloud_firestore_dart_platform/cloud_firestore_dart_platform.dart';
import 'package:cloud_functions_dart_platform/cloud_functions_dart_platform.dart';
import 'package:firebase_analytics_dart_platform/firebase_analytics_dart_platform.dart';
import 'package:firebase_auth_dart_platform/firebase_auth_dart_platform.dart';
import 'package:firebase_database_dart_platform/firebase_database_dart_platform.dart';
import 'package:firebase_remote_config_dart_platform/firebase_remote_config_dart_platform.dart';
import 'package:firebase_storage_dart_platform/firebase_storage_dart_platform.dart';
import 'package:flutter/foundation.dart';

/// A Firebase product whose FlutterFire package [useFirebaseDart] can switch
/// to its pure-Dart implementation.
enum FirebaseDartProduct {
  /// `cloud_firestore`, through `cloud_firestore_dart_platform`.
  firestore,

  /// `firebase_auth`, through `firebase_auth_dart_platform`.
  auth,

  /// `firebase_storage`, through `firebase_storage_dart_platform`.
  storage,

  /// `firebase_database`, through `firebase_database_dart_platform`.
  database,

  /// `cloud_functions`, through `cloud_functions_dart_platform`.
  functions,

  /// `firebase_remote_config`, through `firebase_remote_config_dart_platform`.
  remoteConfig,

  /// `firebase_analytics`, through `firebase_analytics_dart_platform`.
  ///
  /// Not in [defaultProducts]: it has no default transport, so the app also
  /// calls `FirebaseAnalyticsDart.configure(transport: ...)`.
  analytics;

  /// What [useFirebaseDart] selects when it is given no `only`: every product
  /// but [analytics].
  static const Set<FirebaseDartProduct> defaultProducts = <FirebaseDartProduct>{
    firestore,
    auth,
    storage,
    database,
    functions,
    remoteConfig,
  };
}

/// Makes the pure-Dart adapters of this repository the implementations of
/// the official FlutterFire packages, with their default options.
///
/// Call it at the start of `main`, before `Firebase.initializeApp` and before
/// any product is used. It acts on Linux, Windows and macOS only; on Android,
/// iOS and the web it does nothing, and the native FlutterFire plugins stay.
///
/// [only] limits it to those products; by default it is
/// [FirebaseDartProduct.defaultProducts]. Each product is selected by its
/// adapter's `use()` (for Analytics, `FirebaseAnalyticsDart.registerWith()`,
/// which leaves the transport to `FirebaseAnalyticsDart.configure`). To pass
/// options to one product, call its adapter's `use(...)` after this, for
/// example `CloudFirestoreDart.use(openDatabase: ...)`.
///
/// `firebase_core` follows the adapters' rule: on Linux, where FlutterFire
/// has no implementation, a small pure-Dart one is installed; on Windows and
/// macOS the native one stays.
///
/// Throws the [StateError] of an adapter when its product was already used.
void useFirebaseDart({Set<FirebaseDartProduct>? only}) {
  if (kIsWeb) {
    return;
  }
  switch (defaultTargetPlatform) {
    case TargetPlatform.linux:
    case TargetPlatform.windows:
    case TargetPlatform.macOS:
      break;
    case TargetPlatform.android:
    case TargetPlatform.iOS:
    case TargetPlatform.fuchsia:
      return;
  }
  final Set<FirebaseDartProduct> products =
      only ?? FirebaseDartProduct.defaultProducts;
  // Auth first: its use() makes the signed-in user the default user of the
  // other adapters.
  if (products.contains(FirebaseDartProduct.auth)) {
    FirebaseAuthDart.use();
  }
  if (products.contains(FirebaseDartProduct.firestore)) {
    CloudFirestoreDart.use();
  }
  if (products.contains(FirebaseDartProduct.storage)) {
    FirebaseStorageDart.use();
  }
  if (products.contains(FirebaseDartProduct.database)) {
    FirebaseDatabaseDart.use();
  }
  if (products.contains(FirebaseDartProduct.functions)) {
    FirebaseFunctionsDart.use();
  }
  if (products.contains(FirebaseDartProduct.remoteConfig)) {
    FirebaseRemoteConfigDart.use();
  }
  if (products.contains(FirebaseDartProduct.analytics)) {
    FirebaseAnalyticsDart.registerWith();
  }
}
