// The errors of AppIdentity, as the tests expect them.

import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';

/// The plugin the tests pass to AppIdentity.
const String testPlugin = 'test_plugin';

/// The refusal of a core that gives no identity of its apps, or the identity
/// of another app.
final Matcher isUnsupportedCore = isA<FirebaseException>()
    .having((FirebaseException e) => e.code, 'code', 'unsupported-core')
    .having((FirebaseException e) => e.plugin, 'plugin', testPlugin);

final Matcher throwsUnsupportedCore = throwsA(isUnsupportedCore);

final Matcher throwsNoApp = throwsA(
  isA<FirebaseException>().having(
    (FirebaseException e) => e.code,
    'code',
    'no-app',
  ),
);
