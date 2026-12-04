// The registration, in a file of its own: it must run before anything else
// installs the package.

import 'package:cloud_functions/cloud_functions.dart';
import 'package:cloud_functions_dart_platform/cloud_functions_dart_platform.dart';
import 'package:cloud_functions_dart_platform/src/core.dart';
import 'package:cloud_functions_platform_interface/cloud_functions_platform_interface.dart'
    show FirebaseFunctionsPlatform;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart'
    show FirebasePlatform, MethodChannelFirebase;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_server.dart';
import 'harness.dart' show options;

void main() {
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
  });

  test('registerWith on Linux under flutter test leaves firebase_core alone; '
      'use installs the Dart core; use after the first call throws', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    expect(FirebaseFunctionsDart.isRegistered, isFalse);

    FirebaseFunctionsDart.registerWith();
    expect(FirebaseFunctionsDart.isRegistered, isTrue);
    expect(FirebaseFunctionsPlatform.instance, isA<DartFirebaseFunctions>());
    expect(FirebasePlatform.instance, isA<MethodChannelFirebase>());

    final FakeServer fake = FakeServer();
    FirebaseFunctionsDart.use(httpClient: fake.client);
    expect(FirebasePlatform.instance, isA<LinuxFirebaseCore>());
    final FirebasePlatform core = FirebasePlatform.instance;
    installCoreIfNeeded(force: true);
    expect(FirebasePlatform.instance, same(core), reason: 'kept, with apps');

    final FirebaseApp app = await Firebase.initializeApp(options: options);
    final HttpsCallableResult<Object?> result =
        await FirebaseFunctions.instanceFor(
          app: app,
        ).httpsCallable('echo').call('hi');
    expect(result.data, 'hi');
    expect(fake.requests, hasLength(1));
    expect(FirebaseFunctionsDart.use, throwsStateError);
  });
}
