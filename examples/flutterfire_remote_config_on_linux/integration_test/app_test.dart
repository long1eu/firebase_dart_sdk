// Drives the app on the desktop device against a real Firebase project with
// the template of remote_config_template.json published:
//
//   flutter test integration_test/app_test.dart -d linux \
//     --dart-define=API_KEY=... --dart-define=APP_ID=... \
//     --dart-define=PROJECT_ID=... --dart-define=SENDER_ID=...
import 'dart:convert';

import 'package:firebase_remote_config/firebase_remote_config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutterfire_remote_config_on_linux/bootstrap.dart';
import 'package:flutterfire_remote_config_on_linux/main.dart';
import 'package:integration_test/integration_test.dart';

import 'helpers.dart';

/// The values of remote_config_template.json on each side of its condition
/// `rc_linux_half` (`percent('rc_linux_example') between 0 and 50`): side B
/// inside it, side A (the defaults of the template) outside.
const Map<String, Map<String, Object>> expected = <String, Map<String, Object>>{
  'A': <String, Object>{
    'welcome_message': 'Hello from Remote Config (side A)',
    'new_layout_enabled': false,
    'max_items': 3,
    'theme_seed': '#3F51B5',
  },
  'B': <String, Object>{
    'welcome_message': 'Hello from Remote Config (side B)',
    'new_layout_enabled': true,
    'max_items': 5,
    'theme_seed': '#00897B',
  },
};

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(bootstrap);

  testWidgets('fetchAndActivate gets the template of the project', (
    WidgetTester tester,
  ) async {
    final DateTime started = DateTime.now();
    await tester.pumpWidget(const RemoteConfigOnLinuxApp());
    await pumpUntil(tester, statusContains('fetchAndActivate:'));

    final FirebaseRemoteConfig rc = FirebaseRemoteConfig.instance;
    expect(rc.lastFetchStatus, RemoteConfigFetchStatus.success);
    expect(
      rc.lastFetchTime.isAfter(started.subtract(const Duration(seconds: 5))),
      isTrue,
      reason: 'lastFetchTime ${rc.lastFetchTime} is before the test started',
    );
    for (final String key in remoteConfigDefaults.keys) {
      expect(
        rc.getValue(key).source,
        ValueSource.valueRemote,
        reason: '$key did not come from the server',
      );
    }

    final String group = rc.getString('ab_group');
    expect(<String>['A', 'B'], contains(group));
    final Map<String, Object> side = expected[group]!;
    expect(rc.getString('welcome_message'), side['welcome_message']);
    expect(rc.getBool('new_layout_enabled'), side['new_layout_enabled']);
    expect(rc.getInt('max_items'), side['max_items']);
    final Object? theme = jsonDecode(rc.getString('theme_json'));
    expect(theme, isA<Map<String, dynamic>>());
    expect((theme! as Map<String, dynamic>)['seed'], side['theme_seed']);

    // The page shows what the API returns.
    expect(find.text(side['welcome_message']! as String), findsOneWidget);
    expect(find.text('Side $group of the percentile split'), findsOneWidget);
    expect(
      find.text(
        side['new_layout_enabled']! as bool
            ? 'Layout: new (grid of ${side['max_items']})'
            : 'Layout: classic (list of ${side['max_items']})',
      ),
      findsOneWidget,
    );
    expect(find.text('valueRemote'), findsNWidgets(5));
    // ignore: avoid_print
    print('side $group; ${statusText()}');
  });

  testWidgets('Fetch again reaches the server again', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const RemoteConfigOnLinuxApp());
    await pumpUntil(tester, statusContains('fetchAndActivate:'));
    final DateTime first = FirebaseRemoteConfig.instance.lastFetchTime;

    await tester.pump(const Duration(seconds: 1));
    await tester.tap(byKey('fetchButton'));
    await pumpUntil(tester, statusContains('fetching...'));
    await pumpUntil(tester, statusContains('fetchAndActivate:'));

    final FirebaseRemoteConfig rc = FirebaseRemoteConfig.instance;
    expect(rc.lastFetchStatus, RemoteConfigFetchStatus.success);
    expect(rc.lastFetchTime.isAfter(first), isTrue);
  });
}
