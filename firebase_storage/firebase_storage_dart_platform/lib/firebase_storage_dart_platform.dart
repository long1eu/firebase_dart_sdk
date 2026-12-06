/// An implementation of FlutterFire's Cloud Storage platform interface on top
/// of the pure-Dart client `firebase_storage_dart`.
///
/// An app keeps the official `firebase_storage` API
/// (`FirebaseStorage.instance.ref('a.png').putData(...)`), and
/// `firebase_storage_dart` does the work underneath, over the Cloud Storage for
/// Firebase REST API:
///
/// * On Linux, where neither `firebase_storage` nor `firebase_core` has an
///   implementation, adding this package is enough: Flutter calls
///   [FirebaseStorageDart.registerWith] before `main`.
/// * On Windows and macOS, the same when the app lists this package as a
///   direct dependency: it replaces FlutterFire's native `firebase_storage`
///   plugin, which should leave the build (proven on Windows only; not
///   yet run on macOS). `firebase_core` stays native.
/// * On Android, iOS and the web, call [FirebaseStorageDart.use] at the start of
///   `main`, before the first use of Firebase, to replace the official
///   implementation.
///
/// ```dart
/// Future<void> main() async {
///   WidgetsFlutterBinding.ensureInitialized();
///   FirebaseStorageDart.use();
///   await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
///   await FirebaseStorage.instance.ref('notes/today.txt').putString('Hello');
/// }
/// ```
library;

import 'dart:io' show Platform;

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_storage_dart/firebase_storage_dart.dart' as fs;
import 'package:firebase_storage_platform_interface/firebase_storage_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'src/app.dart';
import 'src/core.dart';
import 'src/firebase_storage.dart';

export 'src/app.dart' show AppCheckProviderFactory, TokenProviderFactory;
export 'src/firebase_storage.dart' show DartFirebaseStorage;

/// Selects `firebase_storage_dart` as the implementation of the official
/// `firebase_storage` package.
abstract final class FirebaseStorageDart {
  static DartFirebaseStorage? _registered;

  /// Whether [use] (or [registerWith]) made this package the Storage
  /// implementation, and nothing replaced it since.
  static bool get isRegistered {
    final DartFirebaseStorage? registered = _registered;
    return registered != null &&
        identical(FirebaseStoragePlatform.instance, registered);
  }

  /// Called by Flutter's plugin registrant on the platforms this package
  /// declares in its pubspec (Linux, macOS and Windows), before `main`
  /// runs. Same as [use]
  /// without arguments, except under `flutter test` (`FLUTTER_TEST` is set),
  /// where it leaves `firebase_core` alone so that `setupFirebaseCoreMocks`
  /// keeps working; a test that wants the Dart core calls [use].
  static void registerWith() {
    use(useDartCore: _runningUnderFlutterTest() ? false : null);
  }

  /// Makes `firebase_storage_dart` the implementation of `firebase_storage`
  /// on any platform. Call it at the start of `main`, before `Firebase` or
  /// `FirebaseStorage` is used; calling it again changes the configuration.
  ///
  /// * [tokenProviderFor] returns the token provider for the requests of a
  ///   FlutterFire app: `FirebaseAuthDart.userAuthFor(app)` of
  ///   `firebase_auth_dart_platform`, or a `FlutterFireAuthTokenProvider` of
  ///   `cloud_firestore_dart_flutterfire` (the user of the official
  ///   `firebase_auth`). It is called once per app.
  ///   **Without it** the requests go as the signed-in user of the auth
  ///   implementation registered at the start of `main`:
  ///   `firebase_auth_dart_platform` (its `FirebaseAuthDart.use()` registers
  ///   it), or the official `firebase_auth` after
  ///   `FlutterFireBridge.useAuthForAdapters()` of
  ///   `cloud_firestore_dart_flutterfire`. With none registered, or for an
  ///   app opted out there, requests carry no user (enough for the emulator and
  ///   for open rules) and one line says so. Pass it only for another source
  ///   of tokens; it must not return null (a [StateError]), and every
  ///   platform package of this repository used on one app must get the same
  ///   one, or none: a [StateError] is thrown when it meets an app that
  ///   another package already runs as the default user.
  ///   A `firebase_app_dart` app that already exists with the
  ///   name of the FlutterFire app (the Firestore platform package creates
  ///   one) is used as it is, with its own providers.
  /// * [appCheckProviderFor] returns the App Check token provider for the
  ///   requests of a FlutterFire app, sent in the `X-Firebase-AppCheck`
  ///   header. For the official `firebase_app_check`, use the
  ///   `FlutterFireAppCheckProvider` of `cloud_firestore_dart_flutterfire`:
  ///
  ///   ```dart
  ///   FirebaseStorageDart.use(
  ///     appCheckProviderFor: (FirebaseApp app) {
  ///       final FirebaseAppCheck appCheck =
  ///           FirebaseAppCheck.instanceFor(app: app);
  ///       return FlutterFireAppCheckProvider(
  ///         getToken: appCheck.getToken,
  ///         onTokenChange: appCheck.onTokenChange,
  ///       );
  ///     },
  ///   );
  ///   ```
  ///
  ///   It is called once per app. Without it, or when it returns null,
  ///   requests carry no App Check token. A token that cannot be had fails
  ///   nothing, and the backend decides: a provider that reports the failure
  ///   (as `FlutterFireAppCheckProvider` does from 0.1.3) has its placeholder
  ///   token sent in the header; when the provider throws or gives an empty
  ///   token the request goes without the header. An existing
  ///   `firebase_app_dart` app without an App Check provider gets this one.
  /// * [httpClient] sends the requests (for tests and proxies); by default
  ///   one client is shared by all instances.
  /// * [maxConcurrentUploads] and [maxUploadChunkSize] are those of the
  ///   `firebase_storage_dart` client: at most that many uploads of one app
  ///   and bucket run at once (8), and on the VM an upload of bytes or a file
  ///   goes as one streamed request unless [maxUploadChunkSize] sets chunks.
  /// * [useDartCore] replaces the default (method channel) implementation of
  ///   `firebase_core` with a small pure-Dart one. By default (null) that
  ///   happens only on Linux; pass true to do it on any platform (for example
  ///   in tests), false to never do it. Any other implementation is kept, also
  ///   with true: the core another adapter of this repository installed
  ///   first, with its apps, or one of the application's own.
  ///
  /// Throws a [StateError] once an instance has sent a request: the
  /// configuration is read then.
  static void use({
    TokenProviderFactory? tokenProviderFor,
    AppCheckProviderFactory? appCheckProviderFor,
    http.Client? httpClient,
    int maxConcurrentUploads = 8,
    int? maxUploadChunkSize,
    bool? useDartCore,
  }) {
    if (DartFirebaseStorage.anyStarted) {
      throw StateError(
        'FirebaseStorageDart.use must be called before the first use of '
        'FirebaseStorage.',
      );
    }
    DartFirebaseStorage.config = DartStorageConfig(
      tokenProviderFor: tokenProviderFor,
      appCheckProviderFor: appCheckProviderFor,
      httpClient: httpClient,
      maxConcurrentUploads: maxConcurrentUploads,
      maxUploadChunkSize: maxUploadChunkSize,
    );
    installCoreIfNeeded(force: useDartCore);
    if (!isRegistered) {
      final DartFirebaseStorage platform = DartFirebaseStorage();
      FirebaseStoragePlatform.instance = platform;
      _registered = platform;
    }
  }

  /// The `firebase_storage_dart` client behind
  /// `FirebaseStorage.instanceFor(app: app, bucket: bucket)` with its current
  /// settings, for what the official API does not have: `openRead` (a
  /// streamed, ranged download), `listPages`, `putBytes` without a task, or
  /// `httpStatus` and `serverResponse` on the errors. [bucket] is the default
  /// bucket of the app by default. Only for an app whose `FirebaseStorage`
  /// this package implements. Throws `firebase_core`'s `no-app`
  /// [FirebaseException] when [app] was deleted, and creates nothing.
  static fs.FirebaseStorage clientFor(FirebaseApp app, {String? bucket}) {
    String? name = bucket ?? app.options.storageBucket;
    if (name == null) {
      throw ArgumentError.value(
        bucket,
        'bucket',
        'The app "${app.name}" has no storageBucket',
      );
    }
    if (name.startsWith('gs://')) {
      name = name.substring('gs://'.length);
    }
    return DartFirebaseStorage.forApp(app, name).client;
  }
}

/// Whether the program runs under `flutter test`, which sets `FLUTTER_TEST`.
bool _runningUnderFlutterTest() =>
    !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');
