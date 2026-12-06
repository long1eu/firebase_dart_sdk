import 'dart:convert';
import 'dart:io';

import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:firebase_analytics_dart_platform/firebase_analytics_dart_platform.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

import 'example_events.dart';
import 'recording_client.dart';
import 'settings.dart';

/// Where a run is.
enum RunStatus { sending, sent, failed }

/// One run of the example: the configuration of the adapter, the events, and
/// what came of them.
class ExampleRun {
  ExampleRun._(this.settings, this.client);

  final Settings settings;

  /// The client every request goes through; it keeps what was sent.
  final RecordingClient client;

  final ValueNotifier<RunStatus> status = ValueNotifier<RunStatus>(
    RunStatus.sending,
  );

  /// What the Analytics client reported and could not throw (a refused
  /// request, a store that failed), as text.
  final ValueNotifier<List<String>> warnings = ValueNotifier<List<String>>(
    const <String>[],
  );

  /// Why the run failed, when an Analytics call threw.
  String? error;

  /// Configures the adapter with the gtag transport (no secret, no relay) and
  /// initializes Firebase: the two calls an app on Linux makes at start.
  ///
  /// [store] and [useDartCore] are for the tests; the app keeps the defaults
  /// (a file store under the application support directory, and the small
  /// Dart `firebase_core` the adapter installs on Linux).
  static Future<ExampleRun> start({
    required Settings settings,
    required RecordingClient client,
    AnalyticsStore? store,
    bool? useDartCore,
  }) async {
    final ExampleRun run = ExampleRun._(settings, client);
    FirebaseAnalyticsDart.configure(
      // The experimental transport: events go to Google as gtag.js sends them
      // from a web page, with the public measurement id and no API secret.
      // ignore: experimental_member_use
      transport: AnalyticsTransport.gtag(measurementId: settings.measurementId),
      httpClient: client,
      store: store,
      onWarning: (AnalyticsWarning w) =>
          run.warnings.value = <String>[...run.warnings.value, w.message],
      useDartCore: useDartCore,
    );
    // Analytics reaches no Firebase backend: of these options it reads only
    // the app id (in the page_location of screen views) and the measurement
    // id. On Linux there is no native configuration file to read them from.
    await Firebase.initializeApp(
      options: FirebaseOptions(
        apiKey: 'not-used-by-analytics',
        appId: '1:0:web:flutterfire-analytics-on-linux',
        messagingSenderId: '0',
        projectId: 'flutterfire-analytics-on-linux',
        measurementId: settings.measurementId,
      ),
    );
    return run;
  }

  /// Logs the events and sends them now, instead of after the batch delay.
  Future<void> send() async {
    try {
      await logExampleEvents(FirebaseAnalytics.instance, settings.runId);
      // The official API has no flush; the adapter gives the client for it.
      await (await FirebaseAnalyticsDart.clientFor(Firebase.app())).flush();
      status.value = succeeded ? RunStatus.sent : RunStatus.failed;
    } catch (e) {
      error = '$e';
      status.value = RunStatus.failed;
    }
  }

  /// The events of every request, in order.
  List<SentEvent> get sentEvents => <SentEvent>[
    for (final SentRequest r in client.requests.value) ...r.events,
  ];

  /// Whether every example event went out in a request Google accepted, with
  /// this run's id, and nothing was reported.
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
        exampleEventNames.every(sent.contains);
  }

  /// The run as JSON: what was sent and the answers. It holds no client id.
  Map<String, Object?> report() => <String, Object?>{
    'runId': settings.runId,
    'measurementId': settings.measurementId,
    'transport': 'gtag',
    'succeeded': succeeded,
    'error': error,
    'warnings': warnings.value,
    'requests': <Object?>[
      for (final SentRequest r in client.requests.value) r.toJson(),
    ],
  };

  /// Prints the report, writes it to [Settings.reportPath] when set, and
  /// closes the client. Returns the exit code: 0 when [succeeded].
  Future<int> finish() async {
    final String json = const JsonEncoder.withIndent('  ').convert(report());
    final String? path = settings.reportPath;
    if (path != null) {
      await File(path).writeAsString('$json\n');
    }
    // One line each, for the log of a CI run.
    debugPrint('analytics-example run_id=${settings.runId}');
    for (final SentRequest r in client.requests.value) {
      debugPrint(
        'analytics-example request ${r.endpoint} status=${r.statusCode ?? r.error} '
        'events=${r.events.map((SentEvent e) => e.name).join(',')}',
      );
    }
    for (final String w in warnings.value) {
      debugPrint('analytics-example warning $w');
    }
    if (error != null) {
      debugPrint('analytics-example error $error');
    }
    debugPrint('analytics-example result ${succeeded ? 'OK' : 'FAILED'}');
    await (await FirebaseAnalyticsDart.clientFor(Firebase.app())).close();
    return succeeded ? 0 : 1;
  }
}
