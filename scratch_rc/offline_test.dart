// Scratch: started with the fake server stopped, on the store of an earlier run.
import 'dart:convert';

import 'package:firebase_remote_config/firebase_remote_config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutterfire_remote_config_on_linux/bootstrap.dart';
import 'package:flutterfire_remote_config_on_linux/main.dart';
import 'package:integration_test/integration_test.dart';

import 'helpers.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(bootstrap);
  testWidgets('offline restart', (WidgetTester tester) async {
    final FirebaseRemoteConfig rc = FirebaseRemoteConfig.instance;
    const bool expectRemote = bool.fromEnvironment('EXPECT_REMOTE');
    void check(String when) {
      for (final String key in remoteConfigDefaults.keys) {
        final RemoteConfigValue v = rc.getValue(key);
        // ignore: avoid_print
        print('OFFLINE $when $key = ${v.asString()} (${v.source.name})');
        expect(v.source, expectRemote ? ValueSource.valueRemote : ValueSource.valueDefault);
      }
      if (expectRemote) {
        final bool b = rc.getString('ab_group') == 'B';
        expect(rc.getString('welcome_message'), contains('changed while running'));
        expect(rc.getBool('new_layout_enabled'), b);
        expect(rc.getInt('max_items'), b ? 5 : 3);
        expect((jsonDecode(rc.getString('theme_json')) as Map<String, dynamic>)['label'], b ? 'teal' : 'indigo');
      } else {
        expect(rc.getString('welcome_message'), 'Hello from the in-app defaults');
      }
    }

    check('before fetch');
    await tester.pumpWidget(const RemoteConfigOnLinuxApp());
    await pumpUntil(tester, statusContains('error:'));
    // ignore: avoid_print
    print('OFFLINE status: ${statusText()}');
    check('after failed fetch');
  });
}
