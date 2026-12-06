import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:firebase_analytics_dart_platform/firebase_analytics_dart_platform.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_remote_config/firebase_remote_config.dart';
import 'package:firebase_remote_config_dart_platform/firebase_remote_config_dart_platform.dart';
import 'package:flutter/foundation.dart';

import 'recording_client.dart';
import 'settings.dart';

/// The Remote Config parameter the experiment varies: `baseline` or
/// `variant_a` in the experiment, [noVariant] (the in-app default) outside it.
const String variantParameter = 'abt_linux_variant';

/// The optional parameter that gives the probability of the goal event.
const String goalRateParameter = 'abt_linux_goal_rate';

/// The custom signal the experiment targets, so that only this app enters.
const String demoSignal = 'abt_linux_demo';

/// The in-app default of [variantParameter].
const String noVariant = 'none';

/// The user property that carries the run id.
const String runUserProperty = 'linux_run';

/// The events the app logs itself, in order (the goal only when drawn).
const String startEvent = 'linux_abt_start';
const String variantEvent = 'linux_abt_variant';
const String goalEvent = 'linux_abt_goal';

/// The event Remote Config logs after it hands the experiments over.
const String experimentStateEvent = 'set_firebase_experiment_state';

/// The A/B Testing connector: what Remote Config hands over after an activate
/// goes to this app's Analytics client, as the Firebase JavaScript SDK does
/// it. It also keeps the experiments it was given, for the report.
final class AbtConnector implements RemoteConfigAnalytics {
  AbtConnector(this.app);

  final FirebaseApp app;

  /// The experiment properties handed over, `firebase_exp_<n>` to the variant
  /// id (null for an experiment that ended).
  final Map<String, String?> experiments = <String, String?>{};

  @override
  Future<void> setUserProperties(Map<String, String?> properties) async {
    experiments.addAll(properties);
    await (await FirebaseAnalyticsDart.clientFor(
      app,
    )).setExperimentProperties(properties);
  }

  @override
  Future<void> logEvent(String name) async =>
      (await FirebaseAnalyticsDart.clientFor(app)).logEvent(name: name);
}

/// Where a run is.
enum RunStatus { running, done, failed }

/// One run of the example: the configuration of both adapters, the fetch, the
/// events, and what came of them.
class AbRun {
  AbRun._(this.settings, this.client, this._random);

  final Settings settings;

  /// The client every request goes through (Analytics, Installations and
  /// Remote Config); it keeps what was sent.
  final RecordingClient client;

  final Random _random;

  final ValueNotifier<RunStatus> status = ValueNotifier<RunStatus>(
    RunStatus.running,
  );

  /// What the Analytics client reported and could not throw, as text.
  final ValueNotifier<List<String>> warnings = ValueNotifier<List<String>>(
    const <String>[],
  );

  /// Why the run failed, when a call threw.
  String? error;

  /// The connector Remote Config created for the default app, once it did.
  AbtConnector? connector;

  /// What Remote Config answered.
  String variant = noVariant;
  String variantSource = 'none';
  double? goalRate;
  String goalRateSource = 'none';
  bool? activated;
  bool goalLogged = false;

  /// Configures both adapters and initializes Firebase with the web app's
  /// options.
  ///
  /// [analyticsStore], [remoteConfigStore], [useDartCore] and [random] are for
  /// the tests; the app keeps the defaults (file stores under the application
  /// support directory, the small Dart `firebase_core` the adapters install on
  /// Linux, and a secure random draw for the goal).
  static Future<AbRun> start({
    required Settings settings,
    required RecordingClient client,
    AnalyticsStore? analyticsStore,
    KeyValueStore? remoteConfigStore,
    bool? useDartCore,
    Random? random,
  }) async {
    final AbRun run = AbRun._(settings, client, random ?? Random.secure());
    FirebaseAnalyticsDart.configure(
      // ignore: experimental_member_use
      transport: AnalyticsTransport.gtag(
        measurementId: settings.measurementId,
        // The FID that Remote Config fetches with, sent as `_fid` as the
        // Firebase JavaScript SDK does, so that A/B Testing can join the
        // Analytics user to the installation it assigned a variant to.
        firebaseInstallationId: () =>
            FirebaseRemoteConfigDart.installationIdFor(Firebase.app()),
      ),
      httpClient: client,
      store: analyticsStore,
      onWarning: (AnalyticsWarning w) =>
          run.warnings.value = <String>[...run.warnings.value, w.message],
      useDartCore: useDartCore,
    );
    FirebaseRemoteConfigDart.use(
      store: remoteConfigStore,
      httpClient: client,
      useDartCore: useDartCore,
      analyticsFor: (FirebaseApp app) => run.connector = AbtConnector(app),
    );
    await Firebase.initializeApp(
      options: FirebaseOptions(
        apiKey: settings.apiKey,
        appId: settings.appId,
        messagingSenderId: settings.senderId,
        projectId: settings.projectId,
        measurementId: settings.measurementId,
      ),
    );
    return run;
  }

  /// Fetches and activates (which hands the experiment to Analytics), logs the
  /// variant and maybe the goal, and sends everything now.
  Future<void> run() async {
    try {
      final FirebaseAnalytics analytics = FirebaseAnalytics.instance;
      await analytics.setDefaultEventParameters(<String, Object?>{
        'run_id': settings.runId,
      });
      await analytics.setUserProperty(
        name: runUserProperty,
        value: settings.runId,
      );
      await analytics.logEvent(name: startEvent);

      final FirebaseRemoteConfig remoteConfig = FirebaseRemoteConfig.instance;
      await remoteConfig.setConfigSettings(
        RemoteConfigSettings(
          fetchTimeout: const Duration(seconds: 30),
          minimumFetchInterval: Duration.zero,
        ),
      );
      await remoteConfig.setDefaults(<String, dynamic>{
        variantParameter: noVariant,
        goalRateParameter: 0.0,
      });
      await remoteConfig.setCustomSignals(<String, Object?>{demoSignal: 1});
      activated = await remoteConfig.fetchAndActivate();

      final RemoteConfigValue value = remoteConfig.getValue(variantParameter);
      variant = value.asString();
      variantSource = value.source.name;
      final RemoteConfigValue rate = remoteConfig.getValue(goalRateParameter);
      goalRateSource = rate.source.name;
      goalRate = rate.source == ValueSource.valueRemote
          ? rate.asDouble()
          : null;

      await analytics.logEvent(
        name: variantEvent,
        parameters: <String, Object>{
          'variant': variant,
          'source': variantSource,
          if (settings.debugMode) 'debug_mode': true,
        },
      );
      // Synthetic: with the rate the experiment gives each variant, so that
      // the results page shows a difference; always without one.
      final double? p = goalRate;
      goalLogged = p == null || _random.nextDouble() < p;
      if (goalLogged) {
        await analytics.logEvent(
          name: goalEvent,
          parameters: <String, Object>{'variant': variant},
        );
      }
      // The official API has no flush; the adapter gives the client for it.
      await (await FirebaseAnalyticsDart.clientFor(Firebase.app())).flush();
      status.value = succeeded ? RunStatus.done : RunStatus.failed;
    } catch (e) {
      error = '$e';
      status.value = RunStatus.failed;
    }
  }

  /// The events of every `/g/collect` request, in order.
  List<SentEvent> get sentEvents => <SentEvent>[
    for (final SentRequest r in client.requests.value) ...r.events,
  ];

  /// The `firebase_exp_<n>` user properties that went out in some request,
  /// with the value sent.
  Map<String, String> get experimentPropertiesSent => <String, String>{
    for (final SentEvent e in sentEvents)
      for (final MapEntry<String, String> p in e.userProperties.entries)
        if (p.key.startsWith('firebase_exp_')) p.key: p.value,
  };

  /// Whether every `/g/collect` request carried `_fid`.
  bool get fidSentEverywhere {
    final Iterable<SentRequest> analytics = client.requests.value.where(
      (SentRequest r) => r.isAnalytics,
    );
    return analytics.isNotEmpty &&
        analytics.every((SentRequest r) => r.fidSent);
  }

  /// Whether the run did what the demo needs: every request accepted, the
  /// variant from the server, the experiment property sent, and the app's
  /// events out with the run id.
  bool get succeeded {
    final List<SentRequest> requests = client.requests.value;
    final Set<String> sent = <String>{
      for (final SentEvent e in sentEvents)
        if (e.parameters['run_id'] == settings.runId) e.name,
    };
    return error == null &&
        warnings.value.isEmpty &&
        requests.isNotEmpty &&
        requests.every((SentRequest r) => r.accepted) &&
        variantSource == ValueSource.valueRemote.name &&
        experimentPropertiesSent.isNotEmpty &&
        <String>[
          startEvent,
          experimentStateEvent,
          variantEvent,
          if (goalLogged) goalEvent,
        ].every(sent.contains);
  }

  /// The run as JSON. It holds no client id and no installation id.
  Map<String, Object?> report() => <String, Object?>{
    'runId': settings.runId,
    'measurementId': settings.measurementId,
    'appId': settings.appId,
    'transport': 'gtag',
    'succeeded': succeeded,
    'activated': activated,
    'variant': variant,
    'variantSource': variantSource,
    'goalRate': goalRate,
    'goalRateSource': goalRateSource,
    'goalLogged': goalLogged,
    // What Remote Config handed to Analytics: the experiments received in the
    // fetch, as `firebase_exp_<n>` (from `_exp_<n>`) to the variant id.
    'experimentsReceived': connector?.experiments ?? const <String, String?>{},
    // The same as they went out as `up.firebase_exp_<n>`.
    'experimentPropertiesSent': experimentPropertiesSent,
    'fidSentEverywhere': fidSentEverywhere,
    'error': error,
    'warnings': warnings.value,
    'requests': <Object?>[
      for (final SentRequest r in client.requests.value) r.toJson(),
    ],
  };

  /// Prints the summary, writes the report to [Settings.reportPath] when set,
  /// and closes the Analytics client. Returns the exit code: 0 when
  /// [succeeded].
  Future<int> finish() async {
    final Map<String, Object?> r = report();
    final String? path = settings.reportPath;
    if (path != null) {
      await File(
        path,
      ).writeAsString('${const JsonEncoder.withIndent('  ').convert(r)}\n');
    }
    debugPrint(
      'abt-example run_id=${settings.runId} variant=$variant '
      'source=$variantSource goal=${goalLogged ? 'logged' : 'not drawn'} '
      'experiments=${jsonEncode(r['experimentsReceived'])} '
      'sent=${jsonEncode(r['experimentPropertiesSent'])} '
      'fid=${fidSentEverywhere ? 'sent' : 'missing'}',
    );
    for (final SentRequest q in client.requests.value) {
      debugPrint(
        'abt-example request ${q.endpoint} '
        'status=${q.statusCode ?? q.error}'
        '${q.isAnalytics ? ' events=${q.events.map((SentEvent e) => e.name).join(',')}' : ''}',
      );
    }
    for (final String w in warnings.value) {
      debugPrint('abt-example warning $w');
    }
    if (error != null) {
      debugPrint('abt-example error $error');
    }
    debugPrint('abt-example result ${succeeded ? 'OK' : 'FAILED'}');
    await (await FirebaseAnalyticsDart.clientFor(Firebase.app())).close();
    return succeeded ? 0 : 1;
  }
}
