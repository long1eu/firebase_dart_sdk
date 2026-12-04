// The clients of a FlutterFire app end with it: a call in flight when the app
// is deleted ends with `cancelled`, a call in the window of the delete creates
// nothing, and an app created again under the name gets a new client with the
// providers made for it. The core is one that knows nothing of
// firebase_app_dart, as on Android, iOS, macOS, Windows and the web.

import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:cloud_functions_dart_platform/cloud_functions_dart_platform.dart';
import 'package:cloud_functions_platform_interface/cloud_functions_platform_interface.dart'
    show FirebaseFunctionsPlatform;
import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_server.dart';
import 'harness.dart'
    show FixedToken, isFunctionsCode, options, throwsFunctionsCode;
import 'window_core.dart';

const FirebaseOptions _otherOptions = FirebaseOptions(
  apiKey: 'test-api-key',
  appId: '1:1:web:2',
  messagingSenderId: '1',
  projectId: 'demo-unit',
);

void main() {
  final WindowCore core = WindowCore();
  final FakeServer server = FakeServer();
  int tokensMade = 0;

  setUpAll(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    FirebaseFunctionsDart.use(
      httpClient: server.client,
      useDartCore: false,
      // A new token for each app the factory is asked about.
      tokenProviderFor: (FirebaseApp app) =>
          FixedToken('${app.name}-${tokensMade++}'),
    );
    FirebasePlatform.instance = core;
  });

  tearDownAll(() {
    debugDefaultTargetPlatformOverride = null;
  });

  setUp(server.reset);

  DartFirebaseFunctions platformOf(FirebaseApp app) =>
      FirebaseFunctionsPlatform.instanceFor(app: app, region: 'us-central1')
          as DartFirebaseFunctions;

  test('a call in flight when the app is deleted ends with cancelled, and '
      'the firebase_app_dart app is deleted with it', () async {
    final FirebaseApp app = await Firebase.initializeApp(
      name: 'in-flight',
      options: options,
    );
    server.answers['slow'] = const Hangs();
    final Future<HttpsCallableResult<Object?>> call =
        FirebaseFunctions.instanceFor(app: app).httpsCallable('slow').call();
    await pumpEventQueue();
    expect(server.requests, hasLength(1));
    expect(platformOf(app).debugClientCount, 1);

    final Future<void> cancelled = expectLater(
      call,
      throwsFunctionsCode('cancelled'),
    );
    await app.delete();

    await cancelled;
    expect(
      dart_app.Firebase.apps.where(
        (dart_app.FirebaseApp a) => a.name == 'in-flight',
      ),
      isEmpty,
    );
    expect(platformOf(app).debugClientCount, 0);
  });

  test('a call in the window of the delete is no-app and creates '
      'nothing', () async {
    final FirebaseApp app = await Firebase.initializeApp(
      name: 'window',
      options: options,
    );
    final FirebaseFunctions functions = FirebaseFunctions.instanceFor(app: app);
    await functions.httpsCallable('echo').call();
    final (:Future<void> deleting, :void Function() release) = await core
        .startDelete(app);

    await expectLater(
      functions.httpsCallable('echo').call(),
      throwsA(
        isA<FirebaseException>().having(
          (FirebaseException e) => e.code,
          'code',
          'no-app',
        ),
      ),
    );
    expect(server.requests, hasLength(1));
    expect(
      dart_app.Firebase.apps.where(
        (dart_app.FirebaseApp a) => a.name == 'window',
      ),
      isEmpty,
    );
    release();
    await deleting;
  });

  test('an app created again under the name with the same options: the '
      'cached FirebaseFunctions calls with a new client and the token made '
      'for the new app', () async {
    final FirebaseApp first = await Firebase.initializeApp(
      name: 'again',
      options: options,
    );
    final FirebaseFunctions functions = FirebaseFunctions.instanceFor(
      app: first,
    );
    await functions.httpsCallable('echo').call();
    final String? firstToken = server.requests.single.bearer;
    await first.delete();

    await Firebase.initializeApp(name: 'again', options: options);
    expect(
      FirebaseFunctions.instanceFor(app: Firebase.app('again')),
      same(functions),
      reason: 'cloud_functions caches the instance by the name',
    );
    await functions.httpsCallable('echo').call();

    expect(server.requests, hasLength(2));
    expect(server.requests.last.bearer, isNot(firstToken));
    expect(server.requests.last.bearer, startsWith('again-'));
  });

  test('an app created again under the name with other options: the call '
      'fails with internal and nothing is sent', () async {
    final FirebaseApp first = await Firebase.initializeApp(
      name: 'other',
      options: options,
    );
    final FirebaseFunctions functions = FirebaseFunctions.instanceFor(
      app: first,
    );
    await functions.httpsCallable('echo').call();
    await first.delete();
    await Firebase.initializeApp(name: 'other', options: _otherOptions);

    await expectLater(
      functions.httpsCallable('echo').call(),
      throwsA(
        isFunctionsCode('internal').having(
          (FirebaseFunctionsException e) => e.message,
          'message',
          contains('created again with other options'),
        ),
      ),
    );
    expect(server.requests, hasLength(1));
  });

  test('a stream open when the app is deleted ends with cancelled', () async {
    final FirebaseApp app = await Firebase.initializeApp(
      name: 'stream',
      options: options,
    );
    final Streams live = Streams(<Object?>['first'], live: true);
    server.answers['s'] = live;
    final Completer<void> first = Completer<void>();
    final Completer<Object> failed = Completer<Object>();
    FirebaseFunctions.instanceFor(app: app)
        .httpsCallable('s')
        .stream<Object?, Object?>()
        .listen((_) => first.complete(), onError: failed.complete);
    await first.future;

    await app.delete();

    expect(await failed.future, isFunctionsCode('cancelled'));
  });
}
