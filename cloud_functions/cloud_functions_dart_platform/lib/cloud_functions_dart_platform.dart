/// An implementation of FlutterFire's Cloud Functions platform interface on
/// top of the pure-Dart client `cloud_functions_dart`.
///
/// An app keeps the official `cloud_functions` API
/// (`FirebaseFunctions.instance.httpsCallable('echo').call(...)`), and
/// `cloud_functions_dart` makes the calls underneath, over the callable
/// protocol:
///
/// * On Linux and Windows, where `cloud_functions` has no implementation,
///   adding this package is enough: Flutter calls
///   [FirebaseFunctionsDart.registerWith] before `main`. On Linux
///   `firebase_core` has none either, and the package installs a small one.
/// * On macOS, the same when the app lists this package as a direct
///   dependency: it replaces FlutterFire's native `cloud_functions` plugin,
///   as the other platform packages of this repository do (not run on macOS
///   yet). `firebase_core` stays native.
/// * On Android and iOS, call [FirebaseFunctionsDart.use] at the start of
///   `main`, before the first use of Firebase, to replace the official
///   implementation. The web is not supported: use the official plugin
///   there.
///
/// ```dart
/// Future<void> main() async {
///   WidgetsFlutterBinding.ensureInitialized();
///   FirebaseFunctionsDart.use();
///   await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
///   final HttpsCallableResult<Object?> result =
///       await FirebaseFunctions.instance.httpsCallable('echo').call('hi');
/// }
/// ```
library;

import 'dart:io' show Platform;

import 'package:cloud_functions_platform_interface/cloud_functions_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'src/app.dart';
import 'src/core.dart';
import 'src/firebase_functions.dart';

export 'src/app.dart' show AppCheckProviderFactory, TokenProviderFactory;
export 'src/firebase_functions.dart'
    show DartFirebaseFunctions, MessagingTokenFactory;
export 'src/https_callable.dart' show DartHttpsCallable;

/// Selects `cloud_functions_dart` as the implementation of the official
/// `cloud_functions` package.
abstract final class FirebaseFunctionsDart {
  static DartFirebaseFunctions? _registered;

  /// Whether [use] (or [registerWith]) made this package the Functions
  /// implementation, and nothing replaced it since.
  static bool get isRegistered {
    final DartFirebaseFunctions? registered = _registered;
    return registered != null &&
        identical(FirebaseFunctionsPlatform.instance, registered);
  }

  /// Called by Flutter's plugin registrant on the platforms this package
  /// declares in its pubspec (Linux, macOS and Windows), before `main` runs.
  /// Same as [use] without arguments, except under `flutter test`
  /// (`FLUTTER_TEST` is set), where it leaves `firebase_core` alone so that
  /// `setupFirebaseCoreMocks` keeps working; a test that wants the Dart core
  /// calls [use].
  static void registerWith() {
    use(useDartCore: _runningUnderFlutterTest() ? false : null);
  }

  /// Makes `cloud_functions_dart` the implementation of `cloud_functions` on
  /// Linux, Windows, macOS, Android and iOS (not the web). Call it at the
  /// start of `main`, before `Firebase` or
  /// `FirebaseFunctions` is used; calling it again changes the configuration.
  ///
  /// * [tokenProviderFor] returns the token provider for the calls of a
  ///   FlutterFire app: `FirebaseAuthDart.userAuthFor(app)` of
  ///   `firebase_auth_dart_platform`, or a `FlutterFireAuthTokenProvider` of
  ///   `cloud_firestore_dart_flutterfire` (the user of the official
  ///   `firebase_auth`). It is called once per app.
  ///   **Without it** the calls go as the signed-in user of the auth
  ///   implementation registered at the start of `main`:
  ///   `firebase_auth_dart_platform` (its `FirebaseAuthDart.use()` registers
  ///   it), or the official `firebase_auth` after
  ///   `FlutterFireBridge.useAuthForAdapters()` of
  ///   `cloud_firestore_dart_flutterfire`. With none registered, or for an
  ///   app opted out there, calls carry no user (`context.auth` is null in
  ///   the function) and one line says so. Pass it only for another source
  ///   of tokens; it must not return null (a [StateError]), and every
  ///   platform package of this repository used on one app must get the same
  ///   one, or none: a [StateError] is thrown when it meets an app that
  ///   another package already runs as the default user.
  ///   A `firebase_app_dart` app that already exists with the name of the
  ///   FlutterFire app (the Firestore platform package creates one) is used as
  ///   it is, with its own providers.
  /// * [appCheckProviderFor] returns the App Check token provider for the
  ///   calls of a FlutterFire app, sent in the `X-Firebase-AppCheck` header.
  ///   For the official `firebase_app_check`, use the
  ///   `FlutterFireAppCheckProvider` of `cloud_firestore_dart_flutterfire`:
  ///
  ///   ```dart
  ///   FirebaseFunctionsDart.use(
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
  ///   It is called once per app. Without it, or when it returns null, calls
  ///   carry no App Check token. A token that cannot be had fails no call,
  ///   and the backend decides: a provider that reports the failure (as
  ///   `FlutterFireAppCheckProvider` does from 0.1.3) has its placeholder
  ///   token sent. An existing `firebase_app_dart` app without an App Check
  ///   provider gets this one. `limitedUseAppCheckToken` of
  ///   `HttpsCallableOptions` asks the provider for a limited-use token
  ///   (`FlutterFireLimitedUseAppCheckProvider`, which also takes
  ///   `getLimitedUseToken`); a provider that has none
  ///   (`FlutterFireAppCheckProvider`) sends no App Check header for such a
  ///   call, never the session token.
  /// * [messagingTokenFor] gives the FCM registration token of a call made
  ///   for a FlutterFire app, sent in the `Firebase-Instance-ID-Token` header
  ///   (the function's `request.instanceIdToken`), as the native plugins do
  ///   from Firebase Messaging. With the official `firebase_messaging`:
  ///   `messagingTokenFor: (app) => FirebaseMessaging.instance.getToken()`. It is asked at each call and is
  ///   best effort: a null or empty token, an error, or no answer within 10 s
  ///   leaves the header off and fails no call. Without it calls carry no
  ///   such header.
  /// * [httpClient] sends the requests (for tests and proxies); by default
  ///   one client is shared by all instances.
  /// * [useDartCore] replaces the default (method channel) implementation of
  ///   `firebase_core` with a small pure-Dart one. By default (null) that
  ///   happens only on Linux; pass true to do it on any platform (for example
  ///   in tests), false to never do it. Any other implementation is kept, also
  ///   with true: the core another adapter of this repository installed
  ///   first, with its apps, or one of the application's own.
  ///
  /// Throws a [StateError] once an instance has made a call: the
  /// configuration is read then.
  static void use({
    TokenProviderFactory? tokenProviderFor,
    AppCheckProviderFactory? appCheckProviderFor,
    MessagingTokenFactory? messagingTokenFor,
    http.Client? httpClient,
    bool? useDartCore,
  }) {
    if (DartFirebaseFunctions.anyStarted) {
      throw StateError(
        'FirebaseFunctionsDart.use must be called before the first call of '
        'FirebaseFunctions.',
      );
    }
    DartFirebaseFunctions.config = DartFunctionsConfig(
      tokenProviderFor: tokenProviderFor,
      appCheckProviderFor: appCheckProviderFor,
      messagingTokenFor: messagingTokenFor,
      httpClient: httpClient,
    );
    installCoreIfNeeded(force: useDartCore);
    if (!isRegistered) {
      final DartFirebaseFunctions platform = DartFirebaseFunctions();
      FirebaseFunctionsPlatform.instance = platform;
      _registered = platform;
    }
  }
}

/// Whether the program runs under `flutter test`, which sets `FLUTTER_TEST`.
bool _runningUnderFlutterTest() =>
    !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');
