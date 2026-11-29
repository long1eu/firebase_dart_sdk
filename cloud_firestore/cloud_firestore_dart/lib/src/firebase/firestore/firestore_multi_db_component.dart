// File created by
// Lung Razvan <long1eu>
// on 25/09/2018

import 'dart:async';

import 'package:cloud_firestore_dart/src/firebase/firestore/firestore.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/firestore_settings.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/database.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_app_dart/internal.dart' show Log;

/// Multi-resource container for Firestore.
class FirestoreMultiDbComponent {
  /// Holds what [get] needs; nothing is created or registered until it is called.
  FirestoreMultiDbComponent(
    this.app,
    this.authProvider,
    this.settings, {
    this.appCheckProvider,
  });

  /// A static map from instance key (see [keyFor]) to [FirebaseFirestore] instances.
  static final Map<String, FirebaseFirestore> instances =
      <String, FirebaseFirestore>{};

  /// Deleting a [FirebaseApp] shuts down the instances created for it.
  static final Map<String, StreamSubscription<String>> _deleteSubscriptions =
      <String, StreamSubscription<String>>{};

  /// The key of the instance for the given app and database: the length of the app name, then both names. With the
  /// length no two pairs share a key; the names alone, joined, would be the same for the app `a` with the database
  /// `b/c` and the app `a/b` with the database `c`.
  static String keyFor(String appName, String database) =>
      '${appName.length}:$appName/$database';

  /// Makes [firestore] the instance returned for [app] and [database], and
  /// releases it again when [app] is deleted.
  static void register(
    FirebaseApp app,
    String database,
    FirebaseFirestore firestore,
  ) {
    final String key = keyFor(app.name, database);
    instances[key] = firestore;
    _deleteSubscriptions.remove(key)?.cancel();
    _deleteSubscriptions[key] = app.onDeleteApp.listen((_) {
      if (identical(instances[key], firestore)) {
        // Nobody awaits this: report a failure instead of raising an unhandled error.
        firestore.terminate().catchError((Object e) {
          Log.w(
            'FirebaseFirestore',
            'Shutting down the instance of the deleted app failed: $e',
          );
        });
      }
    });
  }

  /// Whether an instance for [appName] and [database] exists.
  static bool hasInstance(String appName, String database) {
    final String key = keyFor(appName, database);
    return instances.containsKey(key);
  }

  /// Forgets [firestore] (called when it is shut down), so the next
  /// `getInstance` builds a fresh one.
  /// Removes [firestore] from the registry and returns the keys it was registered under.
  static List<String> deregister(FirebaseFirestore firestore) {
    final List<String> keys = instances.keys
        .where((String key) => identical(instances[key], firestore))
        .toList();
    for (final String key in keys) {
      instances.remove(key);
      _deleteSubscriptions.remove(key)?.cancel();
    }
    return keys;
  }

  /// The shutdowns in progress of terminated instances, by key: a new instance with the same key starts after it.
  static final Map<String, Future<void>> _closing = <String, Future<void>>{};

  /// Records that the instance registered under [keys] closes its cache when [shutdown] completes.
  static void recordClosing(List<String> keys, Future<void> shutdown) {
    final Future<void> done = shutdown.then<void>(
      (_) {},
      onError: (Object _) {},
    );
    for (final String key in keys) {
      final Future<void>? previous = _closing[key];
      final Future<void> both = previous == null
          ? done
          : Future.wait(<Future<void>>[previous, done]).then<void>((_) {});
      _closing[key] = both;
      both.then<void>((_) {
        if (identical(_closing[key], both)) {
          _closing.remove(key);
        }
      });
    }
  }

  /// The shutdown in progress of a terminated instance of [appName] and [database], if any.
  static Future<void>? closing(String appName, String database) =>
      _closing[keyFor(appName, database)];

  /// The app of the instances: [get] keys them by its name, and a deleted app's instance is replaced.
  final FirebaseApp app;

  /// The source of ID tokens for an instance that [get] creates; an existing instance keeps its own.
  final AuthTokenProvider authProvider;

  /// The settings of an instance that [get] creates. Null takes an existing instance as it is; settings that differ
  /// from the existing instance's make [get] throw a [StateError].
  final Settings? settings;

  /// Source of App Check tokens; null sends no App Check header.
  final AppCheckTokenProvider? appCheckProvider;

  /// Provides the instance of Firestore for the given database name, creating
  /// it on first use. Later calls return the same instance until it is shut
  /// down, unless they ask for other [settings]: that throws a [StateError],
  /// like `initializeFirestore` with different options in the JS SDK and
  /// `setFirestoreSettings` after the start on Android. [openDatabase] only
  /// applies to the first call.
  FirebaseFirestore get(String databaseName, OpenDatabase? openDatabase) {
    final String key = keyFor(app.name, databaseName);
    final FirebaseFirestore? existing = instances[key];
    if (existing != null && identical(existing.app, app)) {
      final Settings? requested = settings;
      if (requested != null && requested != existing.settings) {
        throw StateError(
          'FirebaseFirestore.instanceFor() has already been called with different '
          'settings for this app and database. Call it without settings to '
          'get the existing instance, or terminate() that instance first.',
        );
      }
      return existing;
    }

    // The instance of another FirebaseApp object with the same name: app names are unique among live apps, so that
    // app was deleted and its delete event (which is delivered asynchronously) has not terminated the instance yet.
    // Terminate it; the new instance opens the same persistence only once it is closed.
    final Future<void>? closing = existing?.terminate();
    return FirestoreInternal.newInstance(
      app,
      databaseName,
      authProvider: authProvider,
      appCheckProvider: appCheckProvider,
      openDatabase: openDatabase,
      settings: settings,
      after: closing,
    );
  }
}
