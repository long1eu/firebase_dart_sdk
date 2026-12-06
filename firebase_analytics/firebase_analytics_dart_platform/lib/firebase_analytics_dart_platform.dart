/// An implementation of FlutterFire's Analytics platform interface on top of
/// the pure-Dart Measurement Protocol client `firebase_analytics_dart`.
///
/// An app keeps the official `firebase_analytics` API
/// (`FirebaseAnalytics.instance.logEvent(...)`, `logLogin()`, `setUserId(...)`),
/// and `firebase_analytics_dart` sends the events to a GA4 web data stream:
///
/// * On Windows and Linux, where `firebase_analytics` has no implementation,
///   adding this package registers it: Flutter calls
///   [FirebaseAnalyticsDart.registerWith] before `main`. The app still calls
///   [FirebaseAnalyticsDart.configure] to say where the events go.
/// * On any other platform, [FirebaseAnalyticsDart.configure] also replaces
///   the official implementation.
///
/// ```dart
/// Future<void> main() async {
///   WidgetsFlutterBinding.ensureInitialized();
///   FirebaseAnalyticsDart.configure(
///     // ignore: experimental_member_use
///     transport: AnalyticsTransport.gtag(measurementId: 'G-XXXXXXXXXX'),
///   );
///   await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
///   await FirebaseAnalytics.instance.logEvent(name: 'level_up');
/// }
/// ```
library;

import 'dart:io' show Platform;

import 'package:firebase_analytics_dart/firebase_analytics_dart.dart' as fa;
import 'package:firebase_analytics_dart_platform/src/app.dart';
import 'package:firebase_analytics_dart_platform/src/core.dart';
import 'package:firebase_analytics_dart_platform/src/firebase_analytics_platform.dart';
import 'package:firebase_analytics_platform_interface/firebase_analytics_platform_interface.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

export 'package:firebase_analytics_dart/firebase_analytics_dart.dart'
    show
        AnalyticsDevice,
        AnalyticsOptions,
        AnalyticsRegion,
        AnalyticsStore,
        AnalyticsTransport,
        AnalyticsUserLocation,
        AnalyticsWarning,
        AnalyticsWarningHandler,
        DeviceCategory,
        EndpointRefused,
        EndpointUnavailable,
        EventNotEncoded,
        EventsExpired,
        EventsHeldForUser,
        IdTokenOfAnotherUser,
        IdTokenUnavailable,
        QueueOverflow,
        RequestFailed,
        RequestRejected,
        RequestTimedOut,
        SendingStopped,
        StoreReadFailed,
        StoreWriteFailed,
        StoredEventTooLarge,
        StoredEventsDropped,
        StoredItem,
        StoredStateField,
        StoredStateRepaired,
        UserUnreadable;
export 'src/app.dart' show AppCheckProviderFactory, TokenProviderFactory;

/// Selects `firebase_analytics_dart` as the implementation of the official
/// `firebase_analytics` package, and configures it.
abstract final class FirebaseAnalyticsDart {
  static DartFirebaseAnalytics? _registered;

  /// Whether [configure] (or [registerWith]) made this package the Analytics
  /// implementation, and nothing replaced it since.
  static bool get isRegistered {
    final DartFirebaseAnalytics? registered = _registered;
    return registered != null &&
        identical(FirebaseAnalyticsPlatform.instance, registered);
  }

  /// Called by Flutter's plugin registrant on the platforms this package
  /// declares in its pubspec (Windows and Linux), before `main` runs.
  /// Registers the package without a transport, which [configure] then sets.
  /// On Linux it also installs the small pure-Dart `firebase_core`, except
  /// under `flutter test` (`FLUTTER_TEST` is set), where it leaves
  /// `firebase_core` alone so that `setupFirebaseCoreMocks` keeps working.
  static void registerWith() {
    _register(useDartCore: _runningUnderFlutterTest() ? false : null);
  }

  /// Sets where the events of every app go, and makes `firebase_analytics_dart`
  /// the implementation of `firebase_analytics` on any platform. Call it at
  /// the start of `main`, before `Firebase.initializeApp`; calling it again
  /// replaces the whole configuration.
  ///
  /// * [transport] is required in practice: without it the first call of
  ///   `FirebaseAnalytics` throws a [StateError]. Use
  ///   `AnalyticsTransport.gtag` (experimental) in an app in users' hands,
  ///   [fa.AnalyticsTransport.relay] for App Check or sign-in in front, and
  ///   [fa.AnalyticsTransport.direct] on servers, since an API secret in a
  ///   program can be extracted.
  /// * [measurementId] is the `G-…` id of a GA4 web data stream; by default
  ///   the app's `FirebaseOptions.measurementId`.
  /// * [store] keeps the client id, the user id, user properties, default
  ///   parameters, consent, the collection switch and unsent events. By
  ///   default one store per isolate: on the VM a `FileAnalyticsStore` in
  ///   `firebase_dart_analytics` under the application support directory, on
  ///   the web memory.
  /// * [httpClient] sends the requests (for tests and proxies); by default
  ///   each client creates its own.
  /// * [tokenProviderFor] returns, per FlutterFire app, the provider of the
  ///   ID token a relay request carries, so that the relay can check it, for
  ///   example `(app) => FirebaseAuthDart.userAuthFor(app)`. It is this
  ///   package's own: called once for each incarnation of the app (an app
  ///   deleted and created again is asked again), before its first call
  ///   reads the user, and not again when the client is made again (after
  ///   `setSessionTimeoutDuration`). The one provider it returns answers
  ///   both whose an event is and whose token goes with it, by its uid
  ///   string: those must be unique within the store (with Identity
  ///   Platform tenants they are not). It is never
  ///   put on the `firebase_app_dart` app, and it must not return null (a
  ///   [StateError]). Without it a relay request carries no ID token, also
  ///   when the other platform packages of this repository send the
  ///   signed-in user by default: sending a user's token to a relay is a
  ///   choice.
  /// * [appCheckProviderFor] returns, per FlutterFire app, the provider of
  ///   the App Check token a relay request carries. A `firebase_app_dart`
  ///   app that already exists with the name of the FlutterFire app (another
  ///   platform package of this repository created it) gets this App Check
  ///   provider when it has none.
  /// * [options], [device], [userLocation] and [onWarning] are passed to the
  ///   client as they are. `FirebaseAnalytics.setSessionTimeoutDuration`
  ///   replaces `options.sessionTimeout` before the first event. The
  ///   collection endpoint of a direct transport is a setting of
  ///   `AnalyticsTransport.direct(region:)`.
  /// * [useDartCore] replaces the default (method channel) implementation of
  ///   `firebase_core` with a small pure-Dart one. By default (null) that
  ///   happens only on Linux; pass true to do it on any platform (for example
  ///   in tests), false to never do it. Any other implementation is kept, also
  ///   with true: the core another adapter of this repository installed
  ///   first, with its apps, or one of the application's own.
  ///
  /// Throws a [StateError] once a client was created: the configuration is
  /// read then.
  static void configure({
    fa.AnalyticsTransport? transport,
    String? measurementId,
    fa.AnalyticsStore? store,
    http.Client? httpClient,
    TokenProviderFactory? tokenProviderFor,
    AppCheckProviderFactory? appCheckProviderFor,
    fa.AnalyticsOptions options = const fa.AnalyticsOptions(),
    fa.AnalyticsDevice? device,
    fa.AnalyticsUserLocation? userLocation,
    fa.AnalyticsWarningHandler? onWarning,
    bool? useDartCore,
  }) {
    if (DartFirebaseAnalytics.anyStarted) {
      throw StateError(
        'FirebaseAnalyticsDart.configure must be called before the first use '
        'of FirebaseAnalytics.',
      );
    }
    DartFirebaseAnalytics.config = DartAnalyticsConfig(
      transport: transport,
      measurementId: measurementId,
      store: store,
      httpClient: httpClient,
      tokenProviderFor: tokenProviderFor,
      appCheckProviderFor: appCheckProviderFor,
      options: options,
      device: device,
      userLocation: userLocation,
      onWarning: onWarning,
    );
    _register(useDartCore: useDartCore);
  }

  /// The `firebase_analytics_dart` client behind
  /// `FirebaseAnalytics.instanceFor(app: app)`, for what the official API does
  /// not have: `flush()`, to send the queue now, and `close()`, which sends it
  /// and releases the client (later calls through `FirebaseAnalytics` then
  /// throw a [StateError]). Only for an app whose `FirebaseAnalytics` this
  /// package implements. Creates the client when there is none yet.
  static Future<fa.FirebaseAnalytics> clientFor(FirebaseApp app) =>
      DartFirebaseAnalytics.forApp(app).client();

  static void _register({bool? useDartCore}) {
    installCoreIfNeeded(force: useDartCore);
    if (!isRegistered) {
      final DartFirebaseAnalytics platform = DartFirebaseAnalytics();
      FirebaseAnalyticsPlatform.instance = platform;
      _registered = platform;
    }
  }
}

/// Whether the program runs under `flutter test`, which sets `FLUTTER_TEST`.
bool _runningUnderFlutterTest() =>
    !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');
