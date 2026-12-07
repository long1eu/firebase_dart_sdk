// GENERATED from the README files by test/readme_snippets_test.dart. Do not edit: change the
// README and regenerate (see that file).
//
// This file is only analyzed, never run.

// ignore_for_file: type=lint, unused_local_variable, unused_import, unnecessary_import
// ignore_for_file: unused_element

import 'dart:async';
import 'dart:io';
import 'package:firebase_analytics_dart/firebase_analytics_dart.dart';
import 'package:firebase_analytics_dart/io.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';

late FirebaseApp app;
late AnalyticsStore store;
late FirebaseAnalytics analytics;

// README.md#use/1
Future<void> analyticsReadme_use_1() async {
  Future<void> main() async {
    final FirebaseApp app = await Firebase.initializeApp(
      options: const FirebaseOptions(
        apiKey: 'my-api-key',
        appId: '1:1234567890:web:0123456789abcdef',
        projectId: 'my-project',
        measurementId: 'G-XXXXXXXXXX',
      ),
    );
    final FirebaseAnalytics analytics = FirebaseAnalytics(
      app,
      transport: AnalyticsTransport.gtag(measurementId: 'G-XXXXXXXXXX'),
    );
    await analytics.logEvent(name: 'level_up', parameters: <String, Object>{'level': 3});
    await analytics.close();
  }
}

// README.md#experimental-the-gtag-transport/1
Future<void> analyticsReadme_experimental_the_gtag_transport_1() async {
  final FirebaseAnalytics gtag = FirebaseAnalytics(
    app,
    transport: AnalyticsTransport.gtag(measurementId: 'G-XXXXXXXXXX'),
  );
  await gtag.logEvent(name: 'level_up', parameters: <String, Object>{'level': 3});
}

// ../../docs/guides/analytics.md#set-up/1
Future<void> analyticsGuide_set_up_1() async {
  Future<FirebaseAnalytics> create() async {
    final FirebaseApp app = await Firebase.initializeApp(
      options: const FirebaseOptions(
        apiKey: 'my-api-key',
        appId: '1:1234567890:web:0123456789abcdef',
        projectId: 'my-project',
        measurementId: 'G-XXXXXXXXXX',
      ),
    );
    return FirebaseAnalytics(
      app,
      transport: AnalyticsTransport.gtag(measurementId: 'G-XXXXXXXXXX'),
    );
  }
}

// ../../docs/guides/analytics.md#the-store/1
Future<void> analyticsGuide_the_store_1() async {
  FirebaseAnalytics withFiles(FirebaseApp app) {
    final String home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '.';
    return FirebaseAnalytics(
      app,
      transport: AnalyticsTransport.gtag(measurementId: 'G-XXXXXXXXXX'),
      store: FileAnalyticsStore(Directory('$home/.my_app/analytics')),
    );
  }
}

// ../../docs/guides/analytics.md#log-events/1
Future<void> analyticsGuide_log_events_1() async {
  Future<void> logging(FirebaseAnalytics analytics) async {
    await analytics.logEvent(name: 'level_up', parameters: <String, Object?>{'level': 3, 'character': 'mage'});
    await analytics.logScreenView(screenName: 'home', screenClass: 'HomeScreen');
  }
}

// ../../docs/guides/analytics.md#user-id-user-properties-default-parameters/1
Future<void> analyticsGuide_user_id_user_properties_default_parameters_1() async {
  Future<void> userState(FirebaseAnalytics analytics) async {
    await analytics.setUserId(id: 'user-1234'); // not an email address or other personal data
    await analytics.setUserProperty(name: 'plan', value: 'free'); // a null value removes it
    await analytics.setDefaultEventParameters(<String, Object?>{'app_flavor': 'beta'});
  }
}

// ../../docs/guides/analytics.md#consent-and-the-collection-switch/1
Future<void> analyticsGuide_consent_and_the_collection_switch_1() async {
  Future<void> privacy(FirebaseAnalytics analytics) async {
    await analytics.setAnalyticsCollectionEnabled(false); // drops the queue and stops sending
    await analytics.setConsent(
      analyticsStorage: ConsentStatus.denied,
      adUserData: ConsentStatus.denied,
      adPersonalization: ConsentStatus.denied,
    );
    final ConsentState consent = await analytics.getConsent(); // what was set; null for a consent never set
    print(consent.analyticsStorage);
    await analytics.resetAnalyticsData(); // a new client id, no user id, no properties, no queue
  }
}

// ../../docs/guides/analytics.md#sessions-and-engagement/1
Future<void> analyticsGuide_sessions_and_engagement_1() async {
  void lifecycle(FirebaseAnalytics analytics, bool inForeground) {
    analytics.setAppActive(inForeground);
  }
}

// ../../docs/guides/analytics.md#send-and-close/1
Future<void> analyticsGuide_send_and_close_1() async {
  Future<void> finish(FirebaseAnalytics analytics) async {
    await analytics.flush(); // send what is queued now; never throws
    await analytics.close(); // flush, save, release the HTTP client
  }
}

// ../../docs/guides/analytics.md#errors/1
Future<void> analyticsGuide_errors_1() async {
  Future<void> safeLog(FirebaseAnalytics analytics, String name) async {
    try {
      await analytics.logEvent(name: name);
    } on FirebaseAnalyticsException catch (e) {
      print('Not logged: ${e.kind.name}');
    }
  }
}
