// Waits for a realtime update while the template is changed elsewhere (the
// console, or the REST API as in the README):
//
//   flutter test integration_test/realtime_test.dart -d linux \
//     --dart-define=API_KEY=... (as for app_test.dart) \
//     --dart-define=WAIT_FOR_KEY=welcome_message
//
// Publish a template that changes WAIT_FOR_KEY within three minutes of the
// "listening" line.
import 'dart:async';

import 'package:firebase_remote_config/firebase_remote_config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutterfire_remote_config_on_linux/bootstrap.dart';
import 'package:flutterfire_remote_config_on_linux/main.dart';
import 'package:integration_test/integration_test.dart';

import 'helpers.dart';

const String waitForKey = String.fromEnvironment(
  'WAIT_FOR_KEY',
  defaultValue: 'welcome_message',
);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(bootstrap);

  testWidgets('onConfigUpdated delivers a change published meanwhile', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const RemoteConfigOnLinuxApp());
    await pumpUntil(tester, statusContains('fetchAndActivate:'));
    final FirebaseRemoteConfig rc = FirebaseRemoteConfig.instance;
    final String before = rc.getString(waitForKey);

    // The page has its own listener, which activates; this one only watches.
    final Completer<RemoteConfigUpdate> update =
        Completer<RemoteConfigUpdate>();
    final StreamSubscription<RemoteConfigUpdate> subscription = rc
        .onConfigUpdated
        .listen((RemoteConfigUpdate u) {
          if (u.updatedKeys.contains(waitForKey) && !update.isCompleted) {
            update.complete(u);
          }
        });
    // ignore: avoid_print
    print('listening; $waitForKey is "$before"');

    final DateTime end = DateTime.now().add(const Duration(minutes: 3));
    while (!update.isCompleted && DateTime.now().isBefore(end)) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await subscription.cancel();
    expect(update.isCompleted, isTrue, reason: 'no update in three minutes');
    final RemoteConfigUpdate received = await update.future;

    // The page's listener activates the new template and logs the keys.
    await pumpUntil(
      tester,
      find.textContaining(RegExp('updated: .*$waitForKey')),
    );
    final String after = rc.getString(waitForKey);
    expect(after, isNot(before));
    expect(find.text(after), findsWidgets);
    // ignore: avoid_print
    print('updated keys ${received.updatedKeys}; $waitForKey is "$after"');
  });
}
