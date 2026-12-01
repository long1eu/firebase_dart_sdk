// A command-line program that logs two events to a GA4 web stream with the experimental gtag transport, which needs
// no secret (see the README).
//
//   dart run example/main.dart G-XXXXXXXXXX

import 'package:firebase_analytics_dart/firebase_analytics_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';

Future<void> main(List<String> args) async {
  if (args.length != 1) {
    print('Usage: dart run example/main.dart <measurement id>');
    return;
  }
  final FirebaseApp app = await Firebase.initializeApp(
    options: const FirebaseOptions(
      apiKey: 'my-api-key',
      appId: '1:1234567890:web:0123456789abcdef',
      projectId: 'my-project',
    ),
  );
  final FirebaseAnalytics analytics = FirebaseAnalytics(
    app,
    measurementId: args[0],
    transport: AnalyticsTransport.gtag(measurementId: args[0]),
  );
  await analytics.setUserProperty(name: 'plan', value: 'free');
  await analytics.logEvent(name: 'tutorial_begin');
  await analytics.logScreenView(screenName: 'home', screenClass: 'HomeScreen');
  await analytics.close();
}
