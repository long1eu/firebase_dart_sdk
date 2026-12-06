import 'package:firebase_analytics/firebase_analytics.dart';

/// The user property that carries the run id.
const String runUserProperty = 'linux_run';

/// The events the app logs, in order, as they reach Google Analytics:
/// `logScreenView` is sent as `page_view` (a web stream has no `screen_view`)
/// and `logLogin` as `login`.
const List<String> exampleEventNames = <String>[
  'page_view',
  'linux_example_start',
  'login',
  'linux_example_debug',
  'linux_example_done',
];

/// Logs the example's events through the official `firebase_analytics` API.
/// Every event carries `run_id` (a default event parameter); only
/// `linux_example_debug` carries `debug_mode`, so that it alone shows in
/// DebugView and the others count in Realtime and the reports as ordinary
/// traffic.
Future<void> logExampleEvents(FirebaseAnalytics analytics, String runId) async {
  await analytics.setDefaultEventParameters(<String, Object?>{'run_id': runId});
  await analytics.setUserProperty(name: runUserProperty, value: runId);
  await analytics.logScreenView(
    screenName: 'linux_example_home',
    screenClass: 'AnalyticsPage',
  );
  await analytics.logEvent(
    name: 'linux_example_start',
    parameters: <String, Object>{'platform': 'linux'},
  );
  await analytics.logLogin(loginMethod: 'linux_example');
  await analytics.logEvent(
    name: 'linux_example_debug',
    // FlutterFire takes only strings and numbers; gtag.js itself sends the
    // parameter as the text `true` (ep.debug_mode=true), which is what marks
    // an event for DebugView (docs/analytics_gtag.md).
    parameters: <String, Object>{'debug_mode': 'true'},
  );
  await analytics.logEvent(
    name: 'linux_example_done',
    parameters: <String, Object>{'events_logged': exampleEventNames.length},
  );
}
