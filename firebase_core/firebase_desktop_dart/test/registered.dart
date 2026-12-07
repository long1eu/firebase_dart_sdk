// Which adapters are the platform instances of their FlutterFire packages.
// Each test file runs in an isolate of its own, so each starts with none.

import 'package:cloud_firestore_dart_platform/cloud_firestore_dart_platform.dart';
import 'package:cloud_firestore_platform_interface/cloud_firestore_platform_interface.dart';
import 'package:cloud_functions_dart_platform/cloud_functions_dart_platform.dart';
import 'package:cloud_functions_platform_interface/cloud_functions_platform_interface.dart';
import 'package:firebase_analytics_dart_platform/firebase_analytics_dart_platform.dart';
import 'package:firebase_auth_dart_platform/firebase_auth_dart_platform.dart';
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_database_dart_platform/firebase_database_dart_platform.dart';
import 'package:firebase_database_platform_interface/firebase_database_platform_interface.dart';
import 'package:firebase_desktop_dart/firebase_desktop_dart.dart';
import 'package:firebase_remote_config_dart_platform/firebase_remote_config_dart_platform.dart';
import 'package:firebase_storage_dart_platform/firebase_storage_dart_platform.dart';
import 'package:firebase_storage_platform_interface/firebase_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';

/// Whether the adapter of [product] is the platform instance of its package.
///
/// `isRegistered` of each adapter does not read the platform instance unless
/// the adapter installed one, so it needs no Firebase app.
bool isRegistered(FirebaseDartProduct product) => switch (product) {
  FirebaseDartProduct.firestore => CloudFirestoreDart.isRegistered,
  FirebaseDartProduct.auth => FirebaseAuthDart.isRegistered,
  FirebaseDartProduct.storage => FirebaseStorageDart.isRegistered,
  FirebaseDartProduct.database => FirebaseDatabaseDart.isRegistered,
  FirebaseDartProduct.functions => FirebaseFunctionsDart.isRegistered,
  FirebaseDartProduct.remoteConfig => FirebaseRemoteConfigDart.isRegistered,
  FirebaseDartProduct.analytics => FirebaseAnalyticsDart.isRegistered,
};

/// Checks the platform instance of [product], installed by its adapter.
///
/// Remote Config and Analytics do not export their platform classes; their
/// `isRegistered` compares the platform instance with their own.
void expectInstalled(FirebaseDartProduct product) {
  expect(isRegistered(product), isTrue, reason: product.name);
  switch (product) {
    case FirebaseDartProduct.firestore:
      expect(FirebaseFirestorePlatform.instance, isA<DartFirebaseFirestore>());
    case FirebaseDartProduct.auth:
      expect(FirebaseAuthPlatform.instance, isA<DartFirebaseAuth>());
    case FirebaseDartProduct.storage:
      expect(FirebaseStoragePlatform.instance, isA<DartFirebaseStorage>());
    case FirebaseDartProduct.database:
      expect(DatabasePlatform.instance, isA<DartFirebaseDatabase>());
    case FirebaseDartProduct.functions:
      expect(FirebaseFunctionsPlatform.instance, isA<DartFirebaseFunctions>());
    case FirebaseDartProduct.remoteConfig:
    case FirebaseDartProduct.analytics:
      break;
  }
}
