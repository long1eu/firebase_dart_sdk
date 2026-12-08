import 'dart:async';
import 'dart:developer' as developer;

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:cloud_functions_dart/src/call_engine.dart';
import 'package:cloud_functions_dart/src/https_callable.dart';
import 'package:cloud_functions_dart/src/request.dart';
import 'package:cloud_functions_dart/src/urls.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';

const String _emulatorHostVariable = 'FIREBASE_FUNCTIONS_EMULATOR_HOST';

/// The callable Cloud Functions of one Firebase project, in one region or behind one custom
/// domain.
///
/// The settings are fixed when the instance is created. Each instance is independent: create one
/// per region or domain, and [close] it when it is no longer needed.
///
/// A call carries the ID token of the app's signed-in user and the app's App Check token when the
/// app has providers for them. Tokens are sent only over `https`, to the configured emulator and
/// to this machine; an `https` custom domain and an `httpsCallableFromUrl` target receive them
/// too, so use only hosts you control.
final class FirebaseFunctions {
  /// The functions of [app]'s project.
  ///
  /// [region] is the region the functions are deployed in: one DNS label such as `europe-west1`.
  ///
  /// [customDomain] is the URL the functions are served from instead of
  /// `https://<region>-<projectId>.cloudfunctions.net`. It must be absolute, without user info, a
  /// query or a fragment, and use `https`, or `http` to a loopback host. A path is kept, without
  /// its trailing slashes.
  ///
  /// [timeout] is the timeout of every callable that does not set its own: any positive duration,
  /// clamped to 2147483647 ms.
  ///
  /// [httpClient] sends the requests and is not closed by [close]. Without it the instance
  /// creates a client and closes it in [close].
  ///
  /// [onWarning] receives warnings about tokens (for example an App Check provider that failed).
  /// They hold fixed text and type names, never a token, a URL or text of the server. By default
  /// they go to `dart:developer`'s `log` under the name `cloud_functions_dart`; pass `print` to
  /// see them on the console.
  ///
  /// [messagingToken] gives the app's FCM registration token, sent with each call in the
  /// `Firebase-Instance-ID-Token` header so that the function sees it as
  /// `request.instanceIdToken`; this SDK has no Messaging client, so pass the `getToken` of the
  /// one you use. It is asked once per call, together with the Auth and App Check providers, and
  /// is best effort, as in the other SDKs: when it throws, gives null or an empty value, gives
  /// text that cannot be a header value, or has not answered within 10 s, the call goes without
  /// the header and does not fail. The token goes only where the Auth token may go, and is never
  /// logged.
  ///
  /// To talk to the Functions emulator use [FirebaseFunctions.emulator].
  ///
  /// Throws an [ArgumentError] for a [region], [customDomain] or [timeout] that breaks these
  /// rules.
  FirebaseFunctions(
    FirebaseApp app, {
    String region = 'us-central1',
    Uri? customDomain,
    Duration timeout = const Duration(seconds: 70),
    http.Client? httpClient,
    void Function(String message)? onWarning,
    Future<String?> Function()? messagingToken,
  }) : this._(
         app,
         region: checkRegion(region),
         customDomain: customDomain == null
             ? null
             : checkCustomDomain(customDomain),
         emulator: null,
         timeout: checkTimeout(timeout),
         httpClient: httpClient,
         onWarning: onWarning ?? _logWarning,
         messagingToken: messagingToken,
         elapsed: _stopwatchClock(),
       );

  /// The functions of [app]'s project, served by the Functions emulator at [host] and [port]
  /// (`firebase emulators:start` uses 5001 unless `firebase.json` says otherwise).
  ///
  /// Calls by name go to the emulator over `http`, or over `https` when [host] is a Cloud
  /// Workstations host (a name ending in `.cloudworkstations.dev`, as in Firebase Studio), as the JS
  /// SDK does. [host] is a name or an IP address (an IPv6
  /// address without brackets); a production host of Google is refused, and so is a port outside
  /// 1 to 65535. Tokens sent to an emulator that is not on this machine travel in clear text;
  /// that is reported once through [onWarning]. The other parameters are those of the main
  /// constructor, which has no custom domain here: the emulator wins over one.
  ///
  /// Throws an [ArgumentError] for a [host], [port], [region] or [timeout] that breaks these
  /// rules.
  FirebaseFunctions.emulator(
    FirebaseApp app, {
    String host = 'localhost',
    required int port,
    String region = 'us-central1',
    Duration timeout = const Duration(seconds: 70),
    http.Client? httpClient,
    void Function(String message)? onWarning,
    Future<String?> Function()? messagingToken,
  }) : this._(
         app,
         region: checkRegion(region),
         customDomain: null,
         emulator: EmulatorHost(host, port),
         timeout: checkTimeout(timeout),
         httpClient: httpClient,
         onWarning: onWarning ?? _logWarning,
         messagingToken: messagingToken,
         elapsed: _stopwatchClock(),
       );

  /// Like the main constructor, for tests: [emulatorHost] (`host:port`, an IPv6 host in brackets)
  /// selects the emulator and wins over [customDomain], and [elapsed] is a monotonic clock.
  @visibleForTesting
  FirebaseFunctions.test(
    FirebaseApp app, {
    String region = 'us-central1',
    Uri? customDomain,
    String? emulatorHost,
    Duration timeout = const Duration(seconds: 70),
    http.Client? httpClient,
    void Function(String message)? onWarning,
    Future<String?> Function()? messagingToken,
    Duration Function()? elapsed,
  }) : this._(
         app,
         region: checkRegion(region),
         customDomain: customDomain == null
             ? null
             : checkCustomDomain(customDomain),
         emulator: emulatorHost == null
             ? null
             : EmulatorHost.parse(emulatorHost),
         timeout: checkTimeout(timeout),
         httpClient: httpClient,
         onWarning: onWarning ?? _logWarning,
         messagingToken: messagingToken,
         elapsed: elapsed ?? _stopwatchClock(),
       );

  FirebaseFunctions._(
    this.app, {
    required this.region,
    required this.customDomain,
    required EmulatorHost? emulator,
    required this.timeout,
    required http.Client? httpClient,
    required void Function(String message) onWarning,
    required Future<String?> Function()? messagingToken,
    required Duration Function() elapsed,
  }) : _emulator = emulator,
       _projectId = app.options.projectId,
       _engine = CallEngine(
         app: app,
         httpClient: httpClient,
         elapsed: elapsed,
         messagingToken: messagingToken,
         tokenSource: TokenSource(
           app,
           origins: _tokenOrigins(
             projectId: app.options.projectId,
             region: region,
             customDomain: customDomain,
           ),
           emulator: emulator,
           onWarning: onWarning,
           // The clock is passed on so that the call's start times and the token source's
           // intervals are measured by one source, the instance's own.
           // ignore: invalid_use_of_visible_for_testing_member
           elapsed: elapsed,
         ),
       );

  /// A [FirebaseFunctions.emulator] for the `host:port` in the `FIREBASE_FUNCTIONS_EMULATOR_HOST`
  /// environment variable (an IPv6 host in brackets), or null when it is not set (always null on
  /// the web).
  ///
  /// The other constructors never read the variable, and the Firebase CLI does not set it:
  /// `FirebaseFunctions.emulatorFromEnvironment(app) ?? FirebaseFunctions(app)` uses it when you
  /// export it. The parameters are those of [FirebaseFunctions.emulator].
  ///
  /// Throws an [ArgumentError] when the variable is set to something that is not an emulator's
  /// `host:port`, and for a [region] or [timeout] that the constructor refuses.
  static FirebaseFunctions? emulatorFromEnvironment(
    FirebaseApp app, {
    String region = 'us-central1',
    Duration timeout = const Duration(seconds: 70),
    http.Client? httpClient,
    void Function(String message)? onWarning,
    Future<String?> Function()? messagingToken,
  }) {
    final String? value = environmentVariable(_emulatorHostVariable);
    if (value == null) {
      return null;
    }
    final EmulatorHost emulator = EmulatorHost.parse(value);
    return FirebaseFunctions.emulator(
      app,
      host: emulator.host,
      port: emulator.port,
      region: region,
      timeout: timeout,
      httpClient: httpClient,
      onWarning: onWarning,
      messagingToken: messagingToken,
    );
  }

  /// The app whose project and tokens the calls use.
  final FirebaseApp app;

  /// The region of the functions.
  final String region;

  /// The custom domain, without trailing slashes in its path; null when none was given.
  final Uri? customDomain;

  /// The timeout of a callable that does not set its own.
  final Duration timeout;

  final EmulatorHost? _emulator;
  final String? _projectId;
  final CallEngine _engine;

  /// Whether [close] was called, or the app was deleted.
  ///
  /// After that [httpsCallable], [httpsCallableFromUrl], and [HttpsCallable.call] and
  /// [HttpsCallable.stream] of callables made before, throw a [StateError]; a stream made before
  /// that is listened to later reports it as an error event.
  bool get isClosed => _engine.isClosed;

  /// A callable of this project by its [name]: 1 to 63 characters, not `.` or `..`, and none of
  /// `/`, `?`, `#`, `%`, `:`, whitespace or control characters.
  ///
  /// It goes to the emulator when one is configured, else to the custom domain when one is
  /// configured, else to `https://<region>-<projectId>.cloudfunctions.net/<name>`.
  ///
  /// Throws an [ArgumentError] for a bad [name], a timeout in [options] that is zero or negative,
  /// or a project id that cannot be part of the production host; a [StateError] when the URL
  /// needs the project id and the app's options have none, and after [close].
  HttpsCallable httpsCallable(
    String name, {
    HttpsCallableOptions options = const HttpsCallableOptions(),
  }) {
    _engine.throwIfClosed();
    final Uri url = callableUrl(
      projectId: _projectId,
      region: region,
      name: checkName(name),
      customDomain: customDomain,
      emulator: _emulator,
    );
    return newCallable(
      _engine,
      url: url,
      options: options,
      timeout: _timeoutOf(options),
      originChosenByApplication: false,
    );
  }

  /// A callable at [url], used as given: the emulator setting does not rewrite it.
  ///
  /// [url] must be absolute, without user info, a query or a fragment, and use `https`, or `http`
  /// when its host is loopback or is the configured emulator. It receives the user's tokens, so
  /// pass only a URL of a host you control.
  ///
  /// Throws an [ArgumentError] for a [url] that breaks these rules or a timeout in [options] that
  /// is zero or negative, and a [StateError] after [close].
  HttpsCallable httpsCallableFromUrl(
    Uri url, {
    HttpsCallableOptions options = const HttpsCallableOptions(),
  }) {
    _engine.throwIfClosed();
    return newCallable(
      _engine,
      url: checkCallableUrl(url, emulator: _emulator),
      options: options,
      timeout: _timeoutOf(options),
      originChosenByApplication: true,
    );
  }

  /// Aborts every call and stream in flight, waits until each has settled, then closes the HTTP
  /// client when the instance created it.
  ///
  /// The aborted calls fail with the code `cancelled`. Afterwards [httpsCallable],
  /// [httpsCallableFromUrl] and the callables made before throw a [StateError] (see [isClosed]).
  /// Closing is idempotent: a second call returns the same future. It also runs when [app] is
  /// deleted.
  Future<void> close() => _engine.close();

  Duration _timeoutOf(HttpsCallableOptions options) {
    final Duration? own = options.timeout;
    return own == null ? timeout : checkTimeout(own, parameter: 'options');
  }

  /// The origins that may receive tokens without the application naming them per call: the
  /// production origin, when the project id forms its host, and the custom domain's.
  static List<Uri> _tokenOrigins({
    required String? projectId,
    required String region,
    required Uri? customDomain,
  }) {
    final String? host = productionHost(projectId: projectId, region: region);
    return <Uri>[
      if (host != null) Uri(scheme: 'https', host: host),
      if (customDomain != null) tokenOrigin(customDomain),
    ];
  }

  static void _logWarning(String message) {
    developer.log(message, name: 'cloud_functions_dart');
  }

  static Duration Function() _stopwatchClock() {
    final Stopwatch stopwatch = Stopwatch()..start();
    return () => stopwatch.elapsed;
  }
}

/// The engine of [functions], for the tests that build a callable the public API cannot make.
///
/// Not exported from the package library.
@visibleForTesting
CallEngine callEngineOf(FirebaseFunctions functions) => functions._engine;
