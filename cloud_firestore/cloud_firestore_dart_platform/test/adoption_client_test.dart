// The cloud_firestore_dart instance behind a FirebaseFirestore that is used
// while the delete of its app runs, and again by the apps created after it
// under the name: each app gets an instance whose token provider was made
// for that app (design note "wrong user after a delete-window use",
// 2026-11-29). "n#k" is the k-th FlutterFire app of the name. The core is one
// that knows nothing of firebase_app_dart, with a delete that takes its time.
// No request is sent: the tests read the provider the instance asks for its
// tokens (the token of a request needs the emulator; see auth_test.dart).

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_firestore_dart/cloud_firestore_dart.dart' as fs;
import 'package:cloud_firestore_dart_platform/cloud_firestore_dart_platform.dart';
import 'package:cloud_firestore_platform_interface/cloud_firestore_platform_interface.dart'
    show FirebaseFirestorePlatform;
import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';

// The copy of dartAppFor of another platform package of this repository.
// ignore: avoid_relative_lib_imports
import '../../../firebase_storage/firebase_storage_dart_platform/lib/src/app.dart'
    as other;

import 'window_core.dart';

const FirebaseOptions _options = FirebaseOptions(
  apiKey: 'test-api-key',
  appId: '1:1:web:1',
  messagingSenderId: '1',
  projectId: 'demo-unit',
);

class _Token extends dart_app.AuthTokenProvider {
  _Token(this.token);

  final String token;

  @override
  Future<dart_app.GetTokenResult> getAccessToken({
    required bool forceRefresh,
  }) async => dart_app.GetTokenResult(token);

  @override
  String? get uid => token;

  @override
  Stream<dart_app.AuthTokenChange> get onTokenChanged =>
      const Stream<dart_app.AuthTokenChange>.empty();
}

void main() {
  final WindowCore core = WindowCore();

  // Which app of the name lives: the factory gives each its own token.
  int incarnation = 0;
  // The incarnation of each call of the token factory.
  final List<int> factoryAskedIn = <int>[];

  setUpAll(() {
    CloudFirestoreDart.use(
      useDartCore: false,
      tokenProviderFor: (FirebaseApp app) {
        factoryAskedIn.add(incarnation);
        return _Token('token-n$incarnation');
      },
    );
    FirebasePlatform.instance = core;
  });

  setUp(() {
    incarnation = 0;
    factoryAskedIn.clear();
    core
      ..holdDelete = null
      ..failNextDelete = false;
  });

  tearDown(() async {
    for (final FirebaseApp app in Firebase.apps.toList()) {
      await app.delete();
    }
    for (final dart_app.FirebaseApp app in dart_app.Firebase.apps.toList()) {
      await app.delete();
    }
  });

  Future<FirebaseApp> create(String name, {String appId = '1:1:web:1'}) {
    incarnation++;
    return Firebase.initializeApp(
      name: name,
      options: FirebaseOptions(
        apiKey: _options.apiKey,
        appId: appId,
        messagingSenderId: _options.messagingSenderId,
        projectId: _options.projectId,
      ),
    );
  }

  /// The cloud_firestore_dart instance that an operation on [firestore] runs
  /// on now (`delegate` is what every operation of the platform instance
  /// calls first).
  fs.FirebaseFirestore instanceOf(FirebaseFirestore firestore) =>
      (FirebaseFirestorePlatform.instanceFor(
                app: firestore.app,
                databaseId: firestore.databaseId,
              )
              as DartFirebaseFirestore)
          .delegate;

  /// The token the instance behind [firestore] gets from its app's provider,
  /// or what reaching the instance throws.
  Future<String> tokenOf(FirebaseFirestore firestore) async {
    final fs.FirebaseFirestore instance;
    try {
      instance = instanceOf(firestore);
    } on Object catch (e) {
      return 'threw ${e.runtimeType}';
    }
    final dart_app.GetTokenResult result = await instance.app.authProvider
        .getAccessToken(forceRefresh: false);
    return result.token;
  }

  test('one FirebaseFirestore, first used while the delete of n#1 runs, then '
      'by n#2 and n#3: each gets an instance with the provider made for its '
      'app, and the instance of the window is shut down', () async {
    final FirebaseApp first = await create('three');
    final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
      app: first,
    );
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    final String inWindow = await tokenOf(firestore);
    final fs.FirebaseFirestore ofWindow = instanceOf(firestore);
    window.release();
    await window.deleting;

    final FirebaseApp second = await create('three');
    final String inSecond = await tokenOf(firestore);
    final fs.FirebaseFirestore ofSecond = instanceOf(firestore);
    await second.delete();

    await create('three');
    final String inThird = await tokenOf(firestore);

    expect(inWindow, 'token-n1');
    expect(
      <String>[inSecond, inThird],
      <String>['token-n2', 'token-n3'],
      reason: 'the instance made in the window of n#1 is still used',
    );
    expect(factoryAskedIn, <int>[1, 2, 3]);
    expect(ofSecond, isNot(same(ofWindow)));
    // The first operation of n#2 is the call that shuts the instance of the
    // window down, with its listeners: its firebase_app_dart app is deleted.
    expect(dart_app.Firebase.apps, isNot(contains(same(ofWindow.app))));
  });

  test('not used by n#2 (whose user the provider of n#1 may have seen): n#3 '
      'gets an instance with the provider made for n#3', () async {
    final FirebaseApp first = await create('skipped');
    final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
      app: first,
    );
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    await tokenOf(firestore);
    window.release();
    await window.deleting;
    final FirebaseApp second = await create('skipped');
    await second.delete();

    await create('skipped');
    expect(await tokenOf(firestore), 'token-n3');
    expect(factoryAskedIn, <int>[1, 3]);
  });

  test('a firebase_app_dart app set up from outside, found in the window of '
      'n#1: n#3 gets an instance with the provider made for n#3', () async {
    final dart_app.FirebaseApp outside = dart_app.FirebaseApp.withOptions(
      dartOptionsOf(_options),
      name: 'finder',
    );
    final FirebaseApp first = await create('finder');
    final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
      app: first,
    );
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    expect(await tokenOf(firestore), 'token-n1');
    window.release();
    await window.deleting;
    final FirebaseApp second = await create('finder');
    await second.delete();

    await create('finder');
    expect(await tokenOf(firestore), 'token-n3');
    expect(dart_app.Firebase.apps, contains(same(outside)), reason: 'kept');
  });

  test('another package made the firebase_app_dart app in the window of '
      'n#1, this package finds it in n#3: the instance has the provider made '
      'for n#3, not the one of the other package', () async {
    final FirebaseApp first = await create('other-made');
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    final dart_app.FirebaseApp orphan = other.dartAppFor(
      first,
      tokenProviderFor: (FirebaseApp app) => _Token('token-of-other-n1'),
    );
    window.release();
    await window.deleting;
    final FirebaseApp second = await create('other-made');
    await second.delete();

    final FirebaseApp third = await create('other-made');
    expect(
      await tokenOf(FirebaseFirestore.instanceFor(app: third)),
      'token-n3',
    );
    expect(dart_app.Firebase.apps, isNot(contains(same(orphan))));
  });

  test('n#2 with other options is refused, also for a FirebaseFirestore n#1 '
      'used (passes on main: it pins the refusal)', () async {
    final FirebaseApp first = await create('other-options');
    final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
      app: first,
    );
    expect(await tokenOf(firestore), 'token-n1');
    await first.delete();

    await create('other-options', appId: '1:1:web:2');
    expect(await tokenOf(firestore), 'threw StateError');
  });
}
