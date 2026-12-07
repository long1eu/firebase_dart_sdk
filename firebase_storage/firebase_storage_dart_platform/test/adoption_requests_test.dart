// The requests of a FirebaseStorage instance that is used while the delete of
// its app runs, and again by the apps created after it under the name: each
// app's requests carry the token of the provider made for that app (design
// note "wrong user after a delete-window use", 2026-11-29). "n#k" is the k-th
// FlutterFire app of the name. The core is one that knows nothing of
// firebase_app_dart, with a delete that takes its time.

import 'dart:async';
import 'dart:typed_data';

import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:firebase_storage_dart_platform/firebase_storage_dart_platform.dart';
import 'package:firebase_storage_dart/firebase_storage_dart.dart' as fs;
import 'package:firebase_storage_dart_platform/src/app.dart' show dartOptionsOf;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

// The copy of dartAppFor of another platform package of this repository.
// ignore: avoid_relative_lib_imports
import '../../../cloud_firestore/cloud_firestore_dart_platform/lib/src/app.dart'
    as other;

import 'fake_backend.dart';
import 'harness.dart' show FixedToken, bucket, options;
import 'window_core.dart';

class _AppCheck extends dart_app.AppCheckTokenProvider {
  _AppCheck(this.token);

  final String token;

  @override
  Future<dart_app.AppCheckTokenResult> getToken({
    required bool forceRefresh,
  }) async => dart_app.AppCheckTokenResult(token);

  @override
  Stream<dart_app.AppCheckTokenResult> get onTokenChanged =>
      const Stream<dart_app.AppCheckTokenResult>.empty();
}

void main() {
  final WindowCore core = WindowCore();
  final FakeBackend backend = FakeBackend();

  // Which app of the name lives: the factory gives each its own token.
  int incarnation = 0;
  // The incarnation of each call of the token factory.
  final List<int> factoryAskedIn = <int>[];

  setUpAll(() {
    FirebaseStorageDart.use(
      httpClient: backend.client,
      maxUploadChunkSize: 256 * 1024,
      useDartCore: false,
      tokenProviderFor: (FirebaseApp app) {
        factoryAskedIn.add(incarnation);
        return FixedToken('token-n$incarnation');
      },
    );
    FirebasePlatform.instance = core;
  });

  setUp(() {
    backend.reset();
    backend.put(bucket, 'a.txt', <int>[1, 2, 3]);
    incarnation = 0;
    factoryAskedIn.clear();
    core
      ..holdDelete = null
      ..failNextDelete = false
      ..removeFirst = false;
  });

  tearDown(() async {
    for (final FirebaseApp app in Firebase.apps.toList()) {
      await app.delete();
    }
    for (final dart_app.FirebaseApp app in dart_app.Firebase.apps.toList()) {
      await app.delete();
    }
  });

  Future<FirebaseApp> create(String name, {FirebaseOptions? other}) {
    incarnation++;
    return Firebase.initializeApp(name: name, options: other ?? options);
  }

  /// Whether [request] is a chunk of a resumable upload.
  bool isOfUpload(http.Request request) =>
      request.url.queryParameters.containsKey('upload_id');

  /// The `Authorization` header of the request that reading the metadata of
  /// `a.txt` through [storage] sends, or what the call throws.
  Future<String> tokenSentBy(FirebaseStorage storage) async {
    final int before = backend.requests.length;
    try {
      await storage.ref('a.txt').getMetadata();
    } on Object catch (e) {
      return 'threw ${e.runtimeType}';
    }
    final List<http.Request> sent = backend.requests.sublist(before);
    return sent.map((http.Request r) => '${r.headers['authorization']}').join();
  }

  test('one instance, first used while the delete of n#1 runs, then by n#2 '
      'and n#3: each request carries the token made for its app', () async {
    final FirebaseApp first = await create('three');
    final FirebaseStorage storage = FirebaseStorage.instanceFor(
      app: first,
      bucket: bucket,
    );
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    final String inWindow = await tokenSentBy(storage);
    window.release();
    await window.deleting;

    final FirebaseApp second = await create('three');
    final String inSecond = await tokenSentBy(storage);
    await second.delete();

    await create('three');
    final String inThird = await tokenSentBy(storage);

    expect(inWindow, 'Firebase token-n1');
    expect(
      <String>[inSecond, inThird],
      <String>['Firebase token-n2', 'Firebase token-n3'],
      reason: 'the client made in the window of n#1 is still used',
    );
    expect(factoryAskedIn, <int>[1, 2, 3]);
  });

  test('not used by n#2 (whose user the provider of n#1 may have seen): the '
      'request of n#3 carries the token made for n#3', () async {
    final FirebaseApp first = await create('skipped');
    final FirebaseStorage storage = FirebaseStorage.instanceFor(
      app: first,
      bucket: bucket,
    );
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    await tokenSentBy(storage);
    window.release();
    await window.deleting;
    final FirebaseApp second = await create('skipped');
    await second.delete();

    await create('skipped');
    expect(await tokenSentBy(storage), 'Firebase token-n3');
    expect(factoryAskedIn, <int>[1, 3]);
  });

  test('a firebase_app_dart app set up from outside, found in the window of '
      'n#1: the request of n#3 carries the token made for n#3', () async {
    final dart_app.FirebaseApp outside = dart_app.FirebaseApp.withOptions(
      dartOptionsOf(options),
      name: 'finder',
    );
    final FirebaseApp first = await create('finder');
    final FirebaseStorage storage = FirebaseStorage.instanceFor(
      app: first,
      bucket: bucket,
    );
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    expect(await tokenSentBy(storage), 'Firebase token-n1');
    window.release();
    await window.deleting;
    final FirebaseApp second = await create('finder');
    await second.delete();

    await create('finder');
    expect(await tokenSentBy(storage), 'Firebase token-n3');
    expect(dart_app.Firebase.apps, contains(same(outside)), reason: 'kept');
  });

  test('another package made the firebase_app_dart app in the window of '
      'n#1, this package finds it in n#3: the request carries the token made '
      'for n#3, not the one of the other package\'s provider', () async {
    final FirebaseApp first = await create('other-made');
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    final dart_app.FirebaseApp orphan = other.dartAppFor(
      first,
      tokenProviderFor: (FirebaseApp app) => FixedToken('token-of-other-n1'),
    );
    window.release();
    await window.deleting;
    final FirebaseApp second = await create('other-made');
    await second.delete();

    final FirebaseApp third = await create('other-made');
    final FirebaseStorage storage = FirebaseStorage.instanceFor(
      app: third,
      bucket: bucket,
    );
    expect(await tokenSentBy(storage), 'Firebase token-n3');
    expect(dart_app.Firebase.apps, isNot(contains(same(orphan))));
  });

  test('an upload started in the window of n#1 and still running when n#2 '
      'uses the instance: that use ends it with an error, and no later '
      'request carries the token of n#1', () async {
    final FirebaseApp first = await create('upload');
    final FirebaseStorage storage = FirebaseStorage.instanceFor(
      app: first,
      bucket: bucket,
    );
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    final Completer<void> gate = backend.chunkGate = Completer<void>();
    final UploadTask task = storage
        .ref('big.bin')
        .putData(Uint8List(600 * 1024));
    final Future<String> outcome = task.then<String>(
      (TaskSnapshot snapshot) => 'completed',
      onError: (Object e) => 'failed',
    );
    // The first chunk is on its way, held by the backend.
    while (!backend.requests.any(
      (http.Request r) => r.url.queryParameters.containsKey('upload_id'),
    )) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    window.release();
    await window.deleting;

    await create('upload');
    // The call that closes the client of n#1: the first use by n#2.
    await tokenSentBy(storage);
    final int sentBefore = backend.requests.length;
    backend.chunkGate = null;
    gate.complete();

    expect(
      await outcome.timeout(const Duration(seconds: 10)),
      'failed',
      reason: 'the upload of n#1 went on after n#2 used the instance',
    );
    expect(
      backend.requests
          .sublist(sentBefore)
          .map((http.Request r) => r.headers['authorization']),
      isNot(contains('Firebase token-n1')),
    );
  });

  /// Starts an upload of three chunks through [storage] and returns once
  /// its first chunk is on its way, held by the backend. `release` lets the
  /// backend answer; `outcome` is how the upload ended.
  Future<({Future<String> outcome, void Function() release})> heldUpload(
    FirebaseStorage storage,
  ) async {
    final Completer<void> gate = backend.chunkGate = Completer<void>();
    final UploadTask task = storage
        .ref('big.bin')
        .putData(Uint8List(600 * 1024));
    final Future<String> outcome = task.then<String>(
      (TaskSnapshot snapshot) => 'completed',
      onError: (Object e) => 'failed',
    );
    while (!backend.requests.any(isOfUpload)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    return (
      outcome: outcome,
      release: () {
        backend.chunkGate = null;
        gate.complete();
      },
    );
  }

  test('a firebase_app_dart app set up from outside: an upload of n#1 that '
      'is still running when n#3 uses the instance is ended by that use, and '
      'does not go on with the token of n#3', () async {
    final dart_app.FirebaseApp outside = dart_app.FirebaseApp.withOptions(
      dartOptionsOf(options),
      name: 'finder-upload',
    );
    final FirebaseApp first = await create('finder-upload');
    final FirebaseStorage storage = FirebaseStorage.instanceFor(
      app: first,
      bucket: bucket,
    );
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    final ({Future<String> outcome, void Function() release}) upload =
        await heldUpload(storage);
    window.release();
    await window.deleting;
    final FirebaseApp second = await create('finder-upload');
    await second.delete();

    await create('finder-upload');
    // The call that closes the client of n#1: the first use by n#3. The app
    // from outside is kept, so nothing else ends the upload.
    await tokenSentBy(storage);
    final int sentBefore = backend.requests.length;
    upload.release();

    expect(
      await upload.outcome.timeout(const Duration(seconds: 10)),
      'failed',
      reason: 'the upload of n#1 went on after n#3 used the instance',
    );
    expect(
      backend.requests.sublist(sentBefore).where(isOfUpload),
      isEmpty,
      reason: 'the upload of n#1 sent a request for n#3',
    );
    expect(dart_app.Firebase.apps, contains(same(outside)), reason: 'kept');
  });

  test('a firebase_app_dart app set up from outside: an upload of n#1 that '
      'is still running when another package installs its provider for n#2 '
      'on that app fails at its next request, before this instance is used '
      'again, and sends nothing with the token of n#2', () async {
    final dart_app.FirebaseApp outside = dart_app.FirebaseApp.withOptions(
      dartOptionsOf(options),
      name: 'held-on-found',
    );
    final FirebaseApp first = await create('held-on-found');
    final FirebaseStorage storage = FirebaseStorage.instanceFor(
      app: first,
      bucket: bucket,
    );
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    final ({Future<String> outcome, void Function() release}) upload =
        await heldUpload(storage);
    window.release();
    await window.deleting;

    final FirebaseApp second = await create('held-on-found');
    // The app from outside is kept, and the client of the upload reads its
    // token provider at each request: the copy of another package replaces
    // the provider of the window with one made for n#2.
    other.dartAppFor(
      second,
      tokenProviderFor: (FirebaseApp app) => FixedToken('token-of-other-n2'),
    );
    expect((outside.authProvider as FixedToken).token, 'token-of-other-n2');
    final int sentBefore = backend.requests.length;
    upload.release();

    expect(
      await upload.outcome.timeout(const Duration(seconds: 10)),
      'failed',
      reason: 'the upload of n#1 went on for n#2',
    );
    expect(
      backend.requests
          .sublist(sentBefore)
          .map((http.Request r) => '${r.headers['authorization']}'),
      isEmpty,
      reason: 'the upload of n#1 sent a request with the token of n#2',
    );
  });

  test('a firebase_app_dart app set up from outside with its own provider: '
      'an upload of n#1 still running when that provider is replaced (no '
      'host before or after) fails at its next request', () async {
    final dart_app.FirebaseApp outside = dart_app.FirebaseApp.withOptions(
      dartOptionsOf(options),
      name: 'replaced-outside',
    )..authProvider = FixedToken('token-of-outside-1');
    final FirebaseApp first = await create('replaced-outside');
    final FirebaseStorage storage = FirebaseStorage.instanceFor(
      app: first,
      bucket: bucket,
    );
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    final ({Future<String> outcome, void Function() release}) upload =
        await heldUpload(storage);
    window.release();
    await window.deleting;
    await create('replaced-outside');
    outside.authProvider = FixedToken('token-of-outside-2');
    final int sentBefore = backend.requests.length;
    upload.release();

    expect(await upload.outcome.timeout(const Duration(seconds: 10)), 'failed');
    expect(backend.requests.sublist(sentBefore), isEmpty);
  });

  test(
    'a firebase_app_dart app set up from outside, used by n#1: a '
    'provider that another package installs on it for n#1 is used by the '
    'client made before (the FlutterFire app of the client is current)',
    () async {
      final dart_app.FirebaseApp outside = dart_app.FirebaseApp.withOptions(
        dartOptionsOf(options),
        name: 'installed-later',
      );
      final FirebaseApp first = await create('installed-later');
      final FirebaseStorage storage = FirebaseStorage.instanceFor(
        app: first,
        bucket: bucket,
      );
      expect(await tokenSentBy(storage), 'Firebase token-n1');
      // This package's factory has no App Check provider: the slot is empty
      // until the other package fills it.
      other.dartAppFor(
        first,
        appCheckProviderFor: (FirebaseApp app) => _AppCheck('app-check-n1'),
      );
      expect(outside.appCheckProviderHost, isNotNull);
      final int before = backend.requests.length;
      expect(await tokenSentBy(storage), 'Firebase token-n1');
      expect(
        backend.requests.sublist(before).single.headers['x-firebase-appcheck'],
        'app-check-n1',
      );
    },
  );

  test('a setting replaces the client: the replaced one is closed when '
      'nothing runs on it, and kept for an upload until it ends', () async {
    final FirebaseApp first = await create('pruned');
    final FirebaseStorage storage = FirebaseStorage.instanceFor(
      app: first,
      bucket: bucket,
    );
    final DartFirebaseStorage platform = DartFirebaseStorage.forApp(
      first,
      bucket,
    );
    for (int i = 1; i <= 5; i++) {
      storage.setMaxOperationRetryTime(Duration(seconds: i));
      expect(await tokenSentBy(storage), 'Firebase token-n1');
    }
    expect(platform.debugClientCount, 1);

    final ({Future<String> outcome, void Function() release}) upload =
        await heldUpload(storage);
    storage.setMaxUploadRetryTime(const Duration(minutes: 5));
    expect(await tokenSentBy(storage), 'Firebase token-n1');
    expect(platform.debugClientCount, 2, reason: 'the upload runs on it');
    upload.release();
    expect(
      await upload.outcome.timeout(const Duration(seconds: 10)),
      'completed',
    );
    await pumpEventQueue();
    expect(platform.debugClientCount, 1);
  });

  test('a client that a setting replaced in the window of n#1 '
      '(setMaxUploadRetryTime) is closed too: its upload ends when n#2 uses '
      'the instance', () async {
    final FirebaseApp first = await create('reconfigured');
    final FirebaseStorage storage = FirebaseStorage.instanceFor(
      app: first,
      bucket: bucket,
    );
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    final ({Future<String> outcome, void Function() release}) upload =
        await heldUpload(storage);
    // The instance forgets the client of the upload, without closing it.
    storage.setMaxUploadRetryTime(const Duration(minutes: 5));
    expect(await tokenSentBy(storage), 'Firebase token-n1');
    window.release();
    await window.deleting;

    await create('reconfigured');
    await tokenSentBy(storage);
    final int sentBefore = backend.requests.length;
    upload.release();

    expect(
      await upload.outcome.timeout(const Duration(seconds: 10)),
      'failed',
      reason: 'the upload of n#1 went on after n#2 used the instance',
    );
    expect(backend.requests.sublist(sentBefore).where(isOfUpload), isEmpty);
  });

  test('the same on an app set up from outside, which is kept: the replaced '
      'client of n#1 does not go on with the token of n#3', () async {
    dart_app.FirebaseApp.withOptions(
      dartOptionsOf(options),
      name: 'finder-reconfigured',
    );
    final FirebaseApp first = await create('finder-reconfigured');
    final FirebaseStorage storage = FirebaseStorage.instanceFor(
      app: first,
      bucket: bucket,
    );
    final ({Future<String> outcome, void Function() release}) upload =
        await heldUpload(storage);
    storage.setMaxUploadRetryTime(const Duration(minutes: 5));
    await first.delete();

    await create('finder-reconfigured');
    await tokenSentBy(storage);
    final int sentBefore = backend.requests.length;
    upload.release();

    expect(
      await upload.outcome.timeout(const Duration(seconds: 10)),
      'failed',
      reason: 'the upload of n#1 went on in n#2',
    );
    expect(backend.requests.sublist(sentBefore).where(isOfUpload), isEmpty);
  });

  test('a firebase_app_dart app set up from outside, used by n#1: the '
      'delete of n#1 closes the client, without a later use of the '
      'instance', () async {
    final dart_app.FirebaseApp outside = dart_app.FirebaseApp.withOptions(
      dartOptionsOf(options),
      name: 'closed-with-app',
    );
    final FirebaseApp first = await create('closed-with-app');
    final FirebaseStorage storage = FirebaseStorage.instanceFor(
      app: first,
      bucket: bucket,
    );
    expect(await tokenSentBy(storage), 'Firebase token-n1');
    final fs.FirebaseStorage client = DartFirebaseStorage.forApp(
      first,
      bucket,
    ).client;
    expect(client.app, same(outside));

    await first.delete();

    final int before = backend.requests.length;
    await expectLater(
      client.ref('a.txt').getMetadata(),
      throwsA(
        isA<StateError>().having(
          (StateError e) => e.message,
          'message',
          'This FirebaseStorage was closed.',
        ),
      ),
      reason: 'no service closes the client with its FlutterFire app',
    );
    expect(backend.requests, hasLength(before), reason: 'nothing is sent');
    expect(dart_app.Firebase.apps, contains(same(outside)), reason: 'kept');
  });

  test('n#2 with other options is refused for an instance that n#1 used '
      'only while its delete ran, and the token factory is not asked for '
      'n#2', () async {
    final FirebaseApp first = await create('other-options-window');
    final FirebaseStorage storage = FirebaseStorage.instanceFor(
      app: first,
      bucket: bucket,
    );
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    expect(await tokenSentBy(storage), 'Firebase token-n1');
    window.release();
    await window.deleting;

    await create(
      'other-options-window',
      other: FirebaseOptions(
        apiKey: options.apiKey,
        appId: '1:1:web:2',
        messagingSenderId: options.messagingSenderId,
        projectId: options.projectId,
        storageBucket: bucket,
      ),
    );
    final int before = backend.requests.length;
    expect(
      await tokenSentBy(storage),
      'threw StateError',
      reason: 'the client of n#1 serves an app with other options',
    );
    expect(backend.requests, hasLength(before), reason: 'nothing is sent');
    expect(factoryAskedIn, <int>[1]);
  });

  test('n#2 with other options is refused, also for an instance n#1 used '
      '(passes on main: it pins the refusal that passing the current app to '
      'dartAppFor would remove)', () async {
    final FirebaseApp first = await create('other-options');
    final FirebaseStorage storage = FirebaseStorage.instanceFor(
      app: first,
      bucket: bucket,
    );
    expect(await tokenSentBy(storage), 'Firebase token-n1');
    await first.delete();

    await create(
      'other-options',
      other: FirebaseOptions(
        apiKey: options.apiKey,
        appId: '1:1:web:2',
        messagingSenderId: options.messagingSenderId,
        projectId: options.projectId,
        storageBucket: bucket,
      ),
    );
    final int before = backend.requests.length;
    expect(await tokenSentBy(storage), 'threw StateError');
    expect(backend.requests, hasLength(before), reason: 'nothing is sent');
  });
}
