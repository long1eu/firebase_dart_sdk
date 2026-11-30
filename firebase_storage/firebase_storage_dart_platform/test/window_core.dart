// A `firebase_core` implementation with a delete window, for the tests of the
// apps, providers and clients that outlive a FlutterFire app: it knows nothing
// of firebase_app_dart (as on Android, iOS, macOS, Windows and the web), and a
// delete can be held between the dispose of the app's services and the
// removal of the app. The default app is not deleted unless a test says so, as
// in firebase_core (off the web).

import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';

class WindowCore extends FirebasePlatform {
  final Map<String, _WindowApp> _apps = <String, _WindowApp>{};

  /// While set, a delete waits for it before it removes the app, as a native
  /// delete takes its time: `FirebaseApp.delete` has disposed the services of
  /// the app by then, and `Firebase.app` still returns the app.
  Completer<void>? holdDelete;

  /// The next delete fails, after the services of the app were disposed.
  bool failNextDelete = false;

  /// Whether the default app can be deleted, as on the web.
  bool deletesDefault = false;

  /// A delete removes the app before it waits, as on the web, where the
  /// JavaScript app is gone at once: `Firebase.initializeApp` then creates a
  /// new app of the name while `FirebaseApp.delete` of the earlier one has
  /// not forgotten its services yet.
  bool removeFirst = false;

  @override
  List<FirebaseAppPlatform> get apps => _apps.values.toList();

  @override
  Future<FirebaseAppPlatform> initializeApp({
    String? name,
    FirebaseOptions? options,
  }) async {
    final String appName = name ?? defaultFirebaseAppName;
    return _apps[appName] ??= _WindowApp(this, appName, options!);
  }

  @override
  FirebaseAppPlatform app([String name = defaultFirebaseAppName]) =>
      _apps[name] ?? (throw noAppExists(name));

  /// Starts the delete of [app] and returns in its window: the services of
  /// the app are disposed, and `Firebase.app` still returns it. `release`
  /// lets the delete finish; await `deleting` afterwards.
  Future<({Future<void> deleting, void Function() release})> startDelete(
    FirebaseApp app,
  ) async {
    final Completer<void> hold = Completer<void>();
    holdDelete = hold;
    final Future<void> deleting = app.delete();
    void release() {
      if (!hold.isCompleted) {
        holdDelete = null;
        hold.complete();
      }
    }

    // A test that fails in the window must not leave the delete waiting.
    addTearDown(() async {
      release();
      await deleting.catchError((Object _) {});
    });
    await Future<void>.delayed(Duration.zero);
    if (!removeFirst) {
      expect(Firebase.app(app.name), app, reason: 'the core still has the app');
    }
    return (deleting: deleting, release: release);
  }
}

class _WindowApp extends FirebaseAppPlatform {
  _WindowApp(this._core, super.name, super.options);

  final WindowCore _core;

  @override
  Future<void> delete() async {
    if (name == defaultFirebaseAppName && !_core.deletesDefault) {
      throw noDefaultAppDelete();
    }
    // Slower than a microtask, before and after the hold, as a platform
    // channel.
    if (_core.removeFirst && identical(_core._apps[name], this)) {
      _core._apps.remove(name);
    }
    await Future<void>.delayed(Duration.zero);
    await _core.holdDelete?.future;
    await Future<void>.delayed(Duration.zero);
    if (_core.failNextDelete) {
      _core.failNextDelete = false;
      throw FirebaseException(plugin: 'core', code: 'unknown');
    }
    if (identical(_core._apps[name], this)) {
      _core._apps.remove(name);
    }
  }
}
