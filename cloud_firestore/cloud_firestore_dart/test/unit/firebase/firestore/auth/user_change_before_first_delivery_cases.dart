// A user change in the synchronous step in which the client is created.
//
// The credentials provider hands the user it was created with to a new listener a microtask after the listener
// subscribed. These tests announce other users before that microtask: the client must hear of each inside the
// event of the auth provider all the same, with the first user ahead of it, so that what the app requests after the
// event is queued behind the change.
part of 'firebase_auth_listener_user_switch_test.dart';

/// The documents the mutation queue of [uid] in [client] writes.
Future<List<String>> _queuedOf(FirestoreClient client, String? uid) async {
  final List<MutationBatch> batches = await client.persistence
      .getMutationQueue(firestore.User(uid))
      .getAllMutationBatches();
  return <String>[
    for (final MutationBatch batch in batches)
      for (final Mutation mutation in batch.mutations) '${mutation.key}',
  ];
}

/// Brings every user of [users] back once and waits for a write of each: what the queue of that user held went out
/// before it.
Future<void> _visitUsers(_FakeAuthClient f, List<String?> users) async {
  int round = 0;
  for (final String? user in users) {
    if (f.auth.uid != user) {
      f.auth.show(user);
    }
    await f.write('visit/${round++}').timeout(_patience);
    expect(f.client.syncEngine.currentUser.uid, user);
  }
}

/// Runs [body] and returns what reached the zone uncaught.
Future<List<Object>> _uncaughtOf(Future<void> Function() body) async {
  final List<Object> uncaught = <Object>[];
  final Completer<void> done = Completer<void>();
  runZonedGuarded(
    () => unawaited(body().whenComplete(done.complete)),
    (Object error, StackTrace _) => uncaught.add(error),
  );
  await done.future;
  return uncaught;
}

void _userChangeBeforeFirstDeliveryTests() {
  group('a user change in the step that creates the client, before the '
      'provider delivered its first user', () {
    test('a write after the change goes out as the new user', () async {
      final _FakeAuthClient f = _FakeAuthClient(_SyncAuth('a'));
      f.auth.show('b');
      final Future<void> written = f.write('init/doc')..ignore();

      await written.timeout(_patience);
      expect(f.transport.senders('write init/doc'), <String>['b']);
      expect(f.client.syncEngine.currentUser.uid, 'b');
      expect(await _queuedOf(f.client, 'a'), isEmpty);
      expect(await _queuedOf(f.client, 'b'), isEmpty);
    });

    test('a write before and one after the change: each goes to its own '
        'user', () async {
      final _FakeAuthClient f = _FakeAuthClient(_SyncAuth('a'));
      final Future<void> before = f.write('before/doc')..ignore();
      f.auth.show('b');
      final Future<void> after = f.write('after/doc')..ignore();

      await after.timeout(_patience);
      expect(f.transport.senders('write after/doc'), <String>['b']);
      expect(f.transport.senders('write before/doc'), isEmpty);
      expect(await _queuedOf(f.client, 'a'), <String>['before/doc']);

      f.auth.show('a');
      await before.timeout(_patience);
      expect(f.transport.senders('write before/doc'), <String>['a']);
      expect(f.transport.senders('write after/doc'), <String>['b']);
    });

    test('nobody to a user', () async {
      final _FakeAuthClient f = _FakeAuthClient(_SyncAuth(null));
      final Future<void> before = f.write('before/doc')..ignore();
      f.auth.show('b');
      final Future<void> after = f.write('after/doc')..ignore();

      await after.timeout(_patience);
      expect(f.transport.senders('write after/doc'), <String>['b']);
      expect(f.transport.senders('write before/doc'), isEmpty);
      expect(await _queuedOf(f.client, null), <String>['before/doc']);

      f.auth.show(null);
      await before.timeout(_patience);
      expect(f.transport.senders('write before/doc'), <String>[_nobody]);
      expect(f.transport.senders('write after/doc'), <String>['b']);
    });

    test('a user to nobody', () async {
      final _FakeAuthClient f = _FakeAuthClient(_SyncAuth('a'));
      final Future<void> before = f.write('before/doc')..ignore();
      f.auth.show(null);
      final Future<void> after = f.write('after/doc')..ignore();

      await after.timeout(_patience);
      expect(f.transport.senders('write after/doc'), <String>[_nobody]);
      expect(f.transport.senders('write before/doc'), isEmpty);
      expect(await _queuedOf(f.client, 'a'), <String>['before/doc']);

      f.auth.show('a');
      await before.timeout(_patience);
      expect(f.transport.senders('write before/doc'), <String>['a']);
      expect(f.transport.senders('write after/doc'), <String>[_nobody]);
    });

    test('A to B to A: the engine ends on A, and each write belongs to the '
        'user of its place between the events', () async {
      final _FakeAuthClient f = _FakeAuthClient(_SyncAuth('a'));
      final Future<void> first = f.write('first/doc')..ignore();
      f.auth.show('b');
      final Future<void> second = f.write('second/doc')..ignore();
      f.auth.show('a');
      final Future<void> third = f.write('third/doc')..ignore();

      await Future.wait(<Future<void>>[first, third]).timeout(_patience);
      expect(f.client.syncEngine.currentUser.uid, 'a');
      expect(f.transport.senders('write first/doc'), <String>['a']);
      expect(f.transport.senders('write third/doc'), <String>['a']);
      expect(f.transport.senders('write second/doc'), isEmpty);
      expect(await _queuedOf(f.client, 'b'), <String>['second/doc']);

      f.auth.show('b');
      await second.timeout(_patience);
      expect(f.transport.senders('write second/doc'), <String>['b']);
      expect(f.transport.senders('write first/doc'), <String>['a']);
      expect(f.transport.senders('write third/doc'), <String>['a']);
    });

    test('an event for the first user (a refreshed token) is no user '
        'change, and the first user is announced once', () async {
      final _SyncAuth auth = _SyncAuth('a');
      final FirebaseAuthCredentialsProvider credentials =
          FirebaseAuthCredentialsProvider(auth);
      final List<String?> seen = <String?>[];
      final StreamSubscription<firestore.User> subscription = credentials
          .onChange
          .listen((firestore.User user) => seen.add(user.uid));
      expect(seen, isEmpty, reason: 'nothing is delivered inside listen()');
      auth.show('a');
      expect(seen, <String?>['a', 'a'], reason: 'inside the event');
      auth.show('b');
      expect(seen, <String?>['a', 'a', 'b']);
      await pump();
      expect(seen, <String?>['a', 'a', 'b'], reason: 'no second first user');
      await subscription.cancel();

      final _FakeAuthClient f = _FakeAuthClient(_SyncAuth('a'));
      f.auth.show('a');
      final Future<void> written = f.write('init/doc')..ignore();
      await written.timeout(_patience);
      expect(f.client.pendingUserChanges, 0);
      expect(f.transport.senders('write init/doc'), <String>['a']);
    });

    test('a listener that comes after the last one left gets the user '
        'published last, then the one it missed, as before', () async {
      final _SyncAuth auth = _SyncAuth('a');
      final FirebaseAuthCredentialsProvider credentials =
          FirebaseAuthCredentialsProvider(auth);
      final List<String?> gone = <String?>[];
      final StreamSubscription<firestore.User> leaving = credentials.onChange
          .listen((firestore.User user) => gone.add(user.uid));
      await leaving.cancel();
      auth.show('b');
      final List<String?> seen = <String?>[];
      final StreamSubscription<firestore.User> subscription = credentials
          .onChange
          .listen((firestore.User user) => seen.add(user.uid));
      expect(seen, isEmpty);
      await pump();
      // The provider does not follow the auth provider while nobody listens: it looks again when somebody does.
      expect(seen, <String?>['a', 'b']);
      expect(gone, <String?>[]);

      final List<String?> second = <String?>[];
      final StreamSubscription<firestore.User> other = credentials.onChange
          .listen((firestore.User user) => second.add(user.uid));
      await pump();
      expect(second, <String?>['b']);
      expect(seen, <String?>['a', 'b']);
      await other.cancel();
      await subscription.cancel();
    });

    test('through the public API: the instance is first used, the user '
        'changes and the app writes again, in one step', () async {
      final _SyncAuth auth = _SyncAuth('a');
      _RecordingTransport? transport;
      Datastore.transportOverride =
          (DatabaseInfo info, ChannelOptionsProvider options) =>
              transport = _RecordingTransport(options);
      addTearDown(() => Datastore.transportOverride = null);
      final FirebaseApp app = FirebaseApp.withOptions(
        const FirebaseOptions(
          apiKey: 'key',
          appId: 'appId',
          projectId: 'demo-p',
        ),
        dependencies: null,
        name: 'first-delivery-${_apps++}',
      );
      addTearDown(app.delete);
      app.authProvider = auth;
      final FirebaseFirestore db = FirebaseFirestore.instanceFor(
        app: app,
        settings: Settings(persistenceEnabled: false),
      );
      addTearDown(db.terminate);

      // The first use creates the client and its credentials provider.
      final Future<void> before = db.doc('before/doc').set(_data)..ignore();
      auth.show('b');
      final Future<void> after = db.doc('after/doc').set(_data)..ignore();

      await after.timeout(_patience);
      expect(transport!.senders('write after/doc'), <String>['b']);
      expect(transport!.senders('write before/doc'), isEmpty);

      auth.show('a');
      await before.timeout(_patience);
      expect(transport!.senders('write before/doc'), <String>['a']);
      expect(transport!.senders('write after/doc'), <String>['b']);
    });

    test('with a cache that fails the change at start: the write is refused, '
        'and stored for nobody', () async {
      final _FailingCacheClient f = _FailingCacheClient('a');
      // Behind the initialization and ahead of the change: the cache fails from its first transaction after the
      // start.
      f.client.queue.run<void>(() async {
        f.client.persistence.beforeTransaction = f._beforeTransaction;
        f.failChanges();
      }).ignore();
      f.auth.show('b');
      final Future<Object?> result = f
          .write('init/doc')
          .then<Object?>((_) => 'written', onError: (Object e) => e);

      expect(await result.timeout(_patience), _refused);
      expect(await f.queued('a'), isEmpty);
      expect(await f.queued('b'), isEmpty);
      expect(f.transport.senders('write init/doc'), isEmpty);

      f.heal();
      await f.switched();
      expect(f.engineUser, 'b');
      await f.write('healed/doc').timeout(_patience);
      expect(f.transport.senders('write healed/doc'), <String>['b']);
    });

    test('with a cache that cannot be opened: the write fails with the '
        'error of the initialization, and nothing is left uncaught', () async {
      final Completer<void> opening = Completer<void>();
      Object? writeError;
      final List<Object> uncaught = await _uncaughtOf(() async {
        final _FakeAuthClient f = _FakeAuthClient(
          _SyncAuth('a'),
          openDatabase: failingOpener(
            opening,
            const Duration(milliseconds: 50),
          ),
        );
        f.auth.show('b');
        final Future<void> written = f.write('init/doc');
        f.auth.show(null);
        try {
          await written.timeout(_patience);
        } on Object catch (error) {
          writeError = error;
        }
        // In this zone: the error of the initialization does not cross into another error zone.
        await f.client.shutdown();
      });
      expect(uncaught, isEmpty);
      expect(writeError, isA<FirestoreException>());
    });

    test('several users in that step, then every user comes back', () async {
      final _FakeAuthClient f = _FakeAuthClient(_SyncAuth(null));
      final Map<String, String?> requestedAs = <String, String?>{};
      final List<Future<void>> written = <Future<void>>[];
      int writes = 0;
      for (final String? user in <String?>['a', null, 'b', 'c', 'b']) {
        f.auth.show(user);
        final String path = 'w/${writes++}';
        requestedAs[path] = user;
        written.add(f.write(path)..ignore());
      }
      await _drained(f.client);
      expect(f.client.syncEngine.currentUser.uid, 'b');
      await _visitUsers(f, <String?>['a', 'b', 'c', null]);
      await Future.wait(written).timeout(_patience);
      requestedAs.forEach((String path, String? user) {
        expect(
          f.transport.senders('write $path'),
          everyElement(user ?? _nobody),
          reason: path,
        );
        expect(f.transport.senders('write $path'), isNotEmpty, reason: path);
      });
    });
  });
}
