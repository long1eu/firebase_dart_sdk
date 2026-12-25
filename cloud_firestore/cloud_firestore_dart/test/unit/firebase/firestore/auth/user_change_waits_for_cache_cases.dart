// A user change that waits for the cache: nothing the app requests meanwhile runs as the earlier user.
//
// A change of user is a retryable operation: while the persistent cache fails (IndexedDB errors, a locked or full
// SQLite file) its task on the queue of the client completes after the failed attempt, the queue goes on, and the
// change is retried after a backoff. Until then the engine belongs to the earlier user. What these tests protect: an
// operation of the app that was requested after the auth event, and whose turn comes while the change still waits,
// first tries the change itself and fails with `unavailable` when the cache still refuses, instead of running as the
// earlier user (a write stored in, and later sent from, the earlier user's queue; a read or a listener that shows
// the earlier user's pending writes).
//
// A memory cache whose transactions fail on demand stands for the failing cache: the client treats every persistence
// the same way.
part of 'firebase_auth_listener_user_switch_test.dart';

/// The transactions of a user change (`LocalStore.handleUserChangeWithBatchIds`).
const Set<String> _changeActions = <String>{
  'Handle user change',
  'Start IndexManager',
  'Start MutationQueue',
};

const Set<String> _backendResultActions = <String>{
  'Acknowledge batch',
  'Reject batch',
  'Apply remote event',
};

/// A [FirestoreClient] over a [_SyncAuth], a recording transport and a memory cache that fails on demand.
class _FailingCacheClient {
  _FailingCacheClient(String? uid) : auth = _SyncAuth(uid) {
    Datastore.transportOverride =
        (DatabaseInfo info, ChannelOptionsProvider options) =>
            _transport = _RecordingTransport(options);
    addTearDown(() => Datastore.transportOverride = null);
    client = FirestoreClient.start(
      DatabaseInfo(
        DatabaseId.forProject('demo-p'),
        'failing-cache-${_apps++}',
        'firestore.googleapis.com',
        sslEnabled: true,
      ),
      Settings(persistenceEnabled: false),
      FirebaseAuthCredentialsProvider(auth),
      null,
      BehaviorSubject<bool>.seeded(true),
      scheduler,
    );
    addTearDown(client.shutdown);
  }

  static Future<_FailingCacheClient> start(String? uid) async {
    final _FailingCacheClient f = _FailingCacheClient(uid);
    await f.client.initialized;
    f.client.persistence.beforeTransaction = f._beforeTransaction;
    return f;
  }

  final _SyncAuth auth;
  final TaskScheduler scheduler = TaskScheduler('');
  late final FirestoreClient client;
  _RecordingTransport? _transport;

  _RecordingTransport get transport => _transport!;

  /// Which transactions fail, by their action; null: none.
  bool Function(String action)? fails;

  /// The error a failing transaction throws; null: the error of a cache that is not available right now.
  Object Function(String action)? failure;

  /// How many times a transaction of a user change failed.
  int failedChangeAttempts = 0;

  void _beforeTransaction(String action) {
    if (fails?.call(action) ?? false) {
      if (action == 'Handle user change') {
        failedChangeAttempts++;
      }
      // ignore: only_throw_errors
      throw failure?.call(action) ??
          TransientDatabaseException(
            'Simulated error',
            'Simulated retryable error: $action',
          );
    }
  }

  /// Only a user change fails: the worst case, a cache that would take a write.
  void failChanges() => fails = _changeActions.contains;

  void failEverything() => fails = (String _) => true;

  /// A cache that reads and cannot write what the backend reports (a full disk): a user change would work.
  void failBackendResults() => fails = _backendResultActions.contains;

  void heal() => fails = null;

  /// The user the engine works for.
  String? get engineUser => client.syncEngine.currentUser.uid;

  /// The documents the mutation queue of [uid] writes.
  Future<List<String>> queued(String? uid) async {
    final List<MutationBatch> batches = await client.persistence
        .getMutationQueue(firestore.User(uid))
        .getAllMutationBatches();
    return <String>[
      for (final MutationBatch batch in batches)
        for (final Mutation mutation in batch.mutations) '${mutation.key}',
    ];
  }

  Future<void> write(String path) =>
      client.write(<Mutation>[setMutation(path, _data)]);

  /// Announces [uid] and waits until the change failed twice: its first attempt and the retry without a delay. The
  /// next retry is then at least half a second away, so what the test requests next has its turn first.
  Future<void> showWhileFailing(String? uid) async {
    final int before = failedChangeAttempts;
    auth.show(uid);
    await _until(
      () => failedChangeAttempts >= before + 2,
      'two failed attempts of the change to $uid',
    );
    await _drained(client);
    expect(client.pendingUserChanges, greaterThan(0));
  }

  /// Waits until no user change waits any more.
  Future<void> switched() async {
    await _until(() => client.pendingUserChanges == 0, 'the user change');
    await _drained(client);
  }
}

/// What an app can request from the client.
enum _Op {
  write,
  batch,
  delete,
  getDocument,
  getQuery,
  listen,
  waitForPendingWrites,
  pendingWriteCount,
  runExclusive,
  loadNamedQuery,
}

/// The `unavailable` error of an operation that was refused because a user change waits for the cache.
final Matcher _refused = isA<FirestoreException>()
    .having(
      (FirestoreException e) => e.errorCode,
      'code',
      FirestoreErrorCode.unavailable,
    )
    .having(
      (FirestoreException e) => e.message,
      'message',
      FirestoreClient.userChangePendingMessage,
    );

final Matcher _terminated = isA<FirestoreException>()
    .having(
      (FirestoreException e) => e.errorCode,
      'code',
      FirestoreErrorCode.failedPrecondition,
    )
    .having(
      (FirestoreException e) => e.message,
      'message',
      FirestoreClient.terminatedMessage,
    );

/// Requests [op] and returns what the app gets: the result, or the error. `<pending>` when nothing came within
/// [within] (a write that was stored and waits for the backend).
Future<Object?> _request(
  _FailingCacheClient f,
  _Op op, {
  Duration within = const Duration(milliseconds: 400),
}) {
  final FirestoreClient client = f.client;
  final Future<Object?> requested = switch (op) {
    _Op.write => f.write('new/write').then<Object?>((_) => 'written'),
    _Op.batch =>
      client
          .write(<Mutation>[
            setMutation('new/batch1', _data),
            setMutation('new/batch2', _data),
          ])
          .then<Object?>((_) => 'written'),
    _Op.delete =>
      client
          .write(<Mutation>[deleteMutation('own/doc')])
          .then<Object?>((_) => 'written'),
    _Op.getDocument =>
      client
          .getDocumentFromLocalCache(key('own/doc'))
          .then<Object?>((Document? d) => 'document ${d?.key}'),
    _Op.getQuery =>
      client
          .getDocumentsFromLocalCache(query('own'))
          .then<Object?>(
            (ViewSnapshot s) =>
                'documents ${s.documents.map((Document d) => '${d.key}').toList()}',
          ),
    _Op.listen => () async {
      final QueryStream stream = await client.listen(
        query('own'),
        const ListenOptions(),
      );
      final ViewSnapshot first = await stream.first;
      return 'documents ${first.documents.map((Document d) => '${d.key}').toList()}';
    }(),
    _Op.waitForPendingWrites => client.waitForPendingWrites().then<Object?>(
      (_) => 'no pending writes',
    ),
    _Op.pendingWriteCount => client.getPendingWriteCount().then<Object?>(
      (int count) => 'count $count',
    ),
    _Op.runExclusive =>
      client
          .runExclusive<String?>(() async => client.syncEngine.currentUser.uid)
          .then<Object?>((String? uid) => 'ran as $uid'),
    _Op.loadNamedQuery =>
      client
          .getNamedQuery('none')
          .then<Object?>((Object? q) => 'named query $q'),
  };
  return requested
      .then<Object?>((Object? value) => value, onError: (Object e) => e)
      .timeout(within, onTimeout: () => '<pending>');
}

/// User A with one write that the backend holds: it stays in the queue of A, and A sees its document.
Future<_FailingCacheClient> _startedWithPendingWriteOfA() async {
  final _FailingCacheClient f = await _FailingCacheClient.start('a');
  await f.write('warm/up').timeout(_patience);
  f.transport.holdWrites = true;
  f.write('own/doc').ignore();
  await _until(
    () => f.transport.senders('write own/doc').isNotEmpty,
    'the write of A on the stream',
  );
  expect(await f.queued('a'), <String>['own/doc']);
  return f;
}

/// Seeded: writes, user changes and cache failures interleaved. Every write either failed with `unavailable` and is
/// in no queue, or went out as the user who was signed in when it was requested, and as nobody else.
Future<void> _interleavedWithFailures(int seed) async {
  final Random random = Random(seed);
  const List<String?> users = <String?>['a', 'b', 'c', null];
  final _FailingCacheClient f = await _FailingCacheClient.start('a');

  final List<String> log = <String>[];
  final Map<String, String?> requestedAs = <String, String?>{};
  final Map<String, Future<Object?>> outcomes = <String, Future<Object?>>{};
  // Every request in the order it was made: how many changes of users were announced before it, and what it got.
  final List<(String, int, Future<Object?>)> requests =
      <(String, int, Future<Object?>)>[];
  int userChanges = 0;
  int writes = 0;
  int reads = 0;
  final int steps = 10 + random.nextInt(14);
  for (int i = 0; i < steps; i++) {
    switch (random.nextInt(14)) {
      case 10:
        // A refreshed token: the provider publishes the user it shows already.
        log.add('refresh ${f.auth.uid}');
        f.auth.show(f.auth.uid);
      case 11:
        // With a write whose acknowledgement then cannot be stored, when the engine is free to send it: the
        // acknowledgement waits on the retry list, ahead of whatever comes next.
        final String path = 'w/${writes++}';
        log.add('fail backend results, write $path as ${f.auth.uid}, wait');
        f.failBackendResults();
        requestedAs[path] = f.auth.uid;
        outcomes[path] = f
            .write(path)
            .then<Object?>((_) => null, onError: (Object e) => e);
        requests.add((path, userChanges, outcomes[path]!));
        await Future<void>.delayed(_latency * 4);
      case 12:
      case 13:
        final String name = 'read ${reads++}';
        log.add('$name as ${f.auth.uid}');
        requests.add((
          name,
          userChanges,
          f.client.getPendingWriteCount().then<Object?>(
            (_) => null,
            onError: (Object e) => e,
          ),
        ));
      case 0:
      case 1:
      case 2:
        String? next = users[random.nextInt(users.length)];
        if (next == f.auth.uid) {
          next = users[(users.indexOf(next) + 1) % users.length];
        }
        log.add('show $next');
        userChanges++;
        f.auth.show(next);
      case 3:
      case 4:
      case 5:
        final String path = 'w/${writes++}';
        log.add('write $path as ${f.auth.uid}');
        requestedAs[path] = f.auth.uid;
        outcomes[path] = f
            .write(path)
            .then<Object?>((_) => null, onError: (Object e) => e);
        requests.add((path, userChanges, outcomes[path]!));
      case 6:
        log.add('fail changes');
        f.failChanges();
      case 7:
        log.add('fail everything');
        f.failEverything();
      case 8:
        log.add('heal');
        f.heal();
      case 9:
        // Short, or long enough for the backend to answer a write.
        final int ms = random.nextBool()
            ? random.nextInt(6)
            : 12 + random.nextInt(20);
        log.add('wait $ms ms');
        if (ms == 0) {
          await pump();
        } else {
          await Future<void>.delayed(Duration(milliseconds: ms));
        }
    }
  }
  final String trace = 'seed $seed: ${log.join(', ')}';
  f.heal();
  // An operation of the app applies the changes that still wait.
  await f.client.getPendingWriteCount().timeout(_patience);
  expect(f.client.pendingUserChanges, 0, reason: trace);
  expect(f.engineUser, f.auth.uid, reason: 'the engine\'s user. $trace');

  // Every user comes back once, and a write of that user is acknowledged: what the queue of that user held went out
  // before it.
  int round = 0;
  for (final String? user in <String?>[...users, users.first]) {
    if (f.auth.uid != user) {
      f.auth.show(user);
    }
    await f.write('sync/${round++}').timeout(_patience);
    expect(f.engineUser, user, reason: trace);
  }
  for (final MapEntry<String, String?> entry in requestedAs.entries) {
    final String path = entry.key;
    final Object? error = await outcomes[path]!.timeout(
      _patience,
      onTimeout: () => fail('$path never completed. $trace'),
    );
    final List<String> senders = f.transport.senders('write $path');
    if (error != null) {
      expect(
        error,
        isA<FirestoreException>().having(
          (FirestoreException e) => e.errorCode,
          'code',
          FirestoreErrorCode.unavailable,
        ),
        reason: '$path. $trace',
      );
      expect(senders, isEmpty, reason: '$path failed and was sent. $trace');
      for (final String? user in users) {
        expect(
          await f.queued(user),
          isNot(contains(path)),
          reason: '$path failed and is in the queue of $user. $trace',
        );
      }
    } else {
      expect(senders, isNotEmpty, reason: '$path. $trace');
      expect(
        senders,
        everyElement(entry.value ?? _nobody),
        reason: '$path. $trace',
      );
    }
  }
  // A request is refused for a waiting user change only while one waits. Once a request got through, every change
  // announced before it was applied: a later request is refused only when another change was announced in between.
  // A refreshed token is no change, and a cache that cannot store what the backend reports refuses nothing.
  int applied = -1;
  for (final (String name, int changesBefore, Future<Object?> outcome)
      in requests) {
    final Object? error = await outcome.timeout(
      _patience,
      onTimeout: () => fail('$name never completed. $trace'),
    );
    final bool refused =
        error is FirestoreException &&
        error.message == FirestoreClient.userChangePendingMessage;
    if (!refused) {
      applied = changesBefore;
    } else {
      expect(
        changesBefore,
        greaterThan(max(applied, 0)),
        reason: '$name was refused and no user change waits. $trace',
      );
    }
  }
  await f.client.shutdown();
}

void _userChangeWaitsForCacheTests() {
  group('a user change that waits for the cache', () {
    group('the cache still fails at the turn of the operation: it is refused, '
        'and nothing runs as the earlier user', () {
      for (final _Op op in _Op.values) {
        test(op.name, () async {
          final _FailingCacheClient f = await _startedWithPendingWriteOfA();
          f.failChanges();
          await f.showWhileFailing('b');

          expect(await _request(f, op), _refused);
          expect(f.engineUser, 'a');
          expect(await f.queued('a'), <String>['own/doc']);
          expect(await f.queued('b'), isEmpty);

          // The failure ends: the next operation applies the change and runs as the new user.
          f
            ..heal()
            ..transport.holdWrites = false;
          await f.write('after/doc').timeout(_patience);
          expect(f.engineUser, 'b');
          expect(f.client.pendingUserChanges, 0);
          expect(f.transport.senders('write after/doc'), <String>['b']);
          expect(await f.queued('a'), <String>['own/doc']);
          // What the earlier user queued never went out with the token of the new one.
          expect(f.transport.senders('write own/doc'), everyElement('a'));
          expect(f.transport.senders('write new/write'), isEmpty);
          expect(f.transport.senders('write new/batch1'), isEmpty);
        });
      }

      test('requested in the turn of the event', () async {
        final _FailingCacheClient f = await _startedWithPendingWriteOfA();
        f
          ..failChanges()
          ..auth.show('b');
        final Future<Object?> result = _request(f, _Op.write);
        expect(await result, _refused);
        expect(await f.queued('a'), <String>['own/doc']);
        expect(await f.queued('b'), isEmpty);
      });
    });

    group('the cache works again at the turn of the operation: the change is '
        'applied first, and it runs as the new user', () {
      const Map<_Op, String> expected = <_Op, String>{
        // Stored for B; the backend of the test holds the writes.
        _Op.write: '<pending>',
        _Op.batch: '<pending>',
        _Op.delete: '<pending>',
        // B has no such document: A's pending write is not shown.
        _Op.getQuery: 'documents []',
        // An empty first snapshot waits for the backend, which never answers here. A's document would come at once.
        _Op.listen: '<pending>',
        _Op.waitForPendingWrites: 'no pending writes',
        _Op.pendingWriteCount: 'count 0',
        _Op.runExclusive: 'ran as b',
        _Op.loadNamedQuery: 'named query null',
      };
      for (final _Op op in _Op.values) {
        test(op.name, () async {
          final _FailingCacheClient f = await _startedWithPendingWriteOfA();
          f.failChanges();
          await f.showWhileFailing('b');
          // The retry of the change is at least half a second away.
          f.heal();

          final Object? result = await _request(f, op);
          if (op == _Op.getDocument) {
            // Not in the cache of B.
            expect(
              result,
              isA<FirestoreException>()
                  .having(
                    (FirestoreException e) => e.errorCode,
                    'code',
                    FirestoreErrorCode.unavailable,
                  )
                  .having(
                    (FirestoreException e) => e.message,
                    'message',
                    startsWith('Failed to get document from cache.'),
                  ),
            );
          } else {
            expect(result, expected[op]);
          }
          expect(f.engineUser, 'b');
          expect(f.client.pendingUserChanges, 0);
          expect(await f.queued('a'), <String>['own/doc']);
          expect(await f.queued('b'), switch (op) {
            _Op.write => <String>['new/write'],
            _Op.batch => <String>['new/batch1', 'new/batch2'],
            _Op.delete => <String>['own/doc'],
            _ => isEmpty,
          });
          await _until(
            () => f.transport.calls.every((_Call c) => c.who != '<pending>'),
            'the streams',
          );
          // What A queued went out as A only. (The delete of B is in the queue of B, above.)
          expect(f.transport.senders('write own/doc'), isNotEmpty);
          expect(f.transport.senders('write own/doc'), everyElement('a'));
          expect(f.transport.senders('write new/write'), everyElement('b'));
          expect(f.transport.senders('write new/batch1'), everyElement('b'));
        });
      }
    });

    test('a transaction requested meanwhile never takes the token of the '
        'earlier user', () async {
      final _FailingCacheClient f = await _startedWithPendingWriteOfA();
      f.failChanges();
      await f.showWhileFailing('b');
      final int before = f.transport.calls.length;
      f.client
          .transaction<void>(
            (core.Transaction transaction) async =>
                transaction.delete(key('tx/doc')),
            1,
          )
          .ignore();
      await _until(
        () =>
            f.transport.calls.length > before &&
            f.transport.calls
                .skip(before)
                .every((_Call c) => c.who != '<pending>'),
        'the commit',
      );
      expect(
        f.transport.calls.skip(before).map((_Call c) => c.who),
        everyElement('b'),
      );
    });

    group('what was requested before the event stays the earlier user\'s', () {
      test('a write right before a change that fails', () async {
        final _FailingCacheClient f = await _FailingCacheClient.start('a');
        await f.write('warm/up').timeout(_patience);
        f
          ..transport.holdWrites = true
          ..failChanges();
        f.write('before/doc').ignore();
        f.auth.show('b');
        final Future<Object?> after = _request(f, _Op.write);
        await _drained(f.client);
        expect(await f.queued('a'), <String>['before/doc']);
        expect(await after, _refused);
        expect(await f.queued('b'), isEmpty);

        f.heal();
        await f.switched();
        expect(f.engineUser, 'b');
        expect(await f.queued('a'), <String>['before/doc']);
        expect(f.transport.senders('write before/doc'), everyElement('a'));
      });

      test('a write requested while an earlier change waits, before the next '
          'one', () async {
        final _FailingCacheClient f = await _FailingCacheClient.start('a');
        await f.write('warm/up').timeout(_patience);
        f.transport.holdWrites = true;
        f.failChanges();
        await f.showWhileFailing('b');
        f.heal();
        // Requested as B, in the turn in which C is announced: B's.
        f.write('b/doc').ignore();
        f.auth.show('c');
        f.write('c/doc').ignore();
        await f.switched();
        expect(f.engineUser, 'c');
        expect(await f.queued('a'), isEmpty);
        expect(await f.queued('b'), <String>['b/doc']);
        expect(await f.queued('c'), <String>['c/doc']);
      });
    });

    group('several changes', () {
      test('A to B to A while the cache fails: a write belongs to A, and the '
          'changes are applied in order', () async {
        final _FailingCacheClient f = await _startedWithPendingWriteOfA();
        final List<String?> switches = <String?>[];
        f.client.syncEngine.onPendingWritesChanged = () {
          if (switches.isEmpty || switches.last != f.engineUser) {
            switches.add(f.engineUser);
          }
        };
        f.failChanges();
        await f.showWhileFailing('b');
        f.auth.show('a');
        await _drained(f.client);
        expect(f.client.pendingUserChanges, 2);
        expect(await _request(f, _Op.write), _refused);

        f.heal();
        expect(await _request(f, _Op.write), '<pending>');
        expect(f.client.pendingUserChanges, 0);
        expect(f.engineUser, 'a');
        expect(switches, <String?>['b', 'a']);
        expect(await f.queued('a'), <String>['own/doc', 'new/write']);
        expect(await f.queued('b'), isEmpty);
      });

      test('sign-out and sign-in as somebody else', () async {
        final _FailingCacheClient f = await _startedWithPendingWriteOfA();
        f.failChanges();
        await f.showWhileFailing(null);
        expect(await _request(f, _Op.write), _refused);
        f.auth.show('c');
        await _drained(f.client);
        expect(f.client.pendingUserChanges, 2);
        expect(await _request(f, _Op.pendingWriteCount), _refused);

        f.heal();
        expect(await _request(f, _Op.write), '<pending>');
        expect(f.engineUser, 'c');
        expect(await f.queued('a'), <String>['own/doc']);
        expect(await f.queued(null), isEmpty);
        expect(await f.queued('c'), <String>['new/write']);
      });

      test('each operation runs as the user of its place between the '
          'changes', () async {
        final _FailingCacheClient f = await _FailingCacheClient.start('a');
        await f.write('warm/up').timeout(_patience);
        f.transport.holdWrites = true;
        f.failChanges();
        await f.showWhileFailing('b');
        f.heal();
        // One turn: a write of B, the change to C, a write of C, the change back to A, a write of A.
        f.write('w/b').ignore();
        f.auth.show('c');
        f.write('w/c').ignore();
        f.auth.show('a');
        f.write('w/a').ignore();
        await f.switched();
        expect(f.engineUser, 'a');
        expect(await f.queued('b'), <String>['w/b']);
        expect(await f.queued('c'), <String>['w/c']);
        expect(await f.queued('a'), <String>['w/a']);
      });
    });

    group('how the wait ends', () {
      test('the failure ends: the client switches on its own, and the '
          'listeners of the app follow', () async {
        final _FailingCacheClient f = await _startedWithPendingWriteOfA();
        final QueryStream stream = await f.client.listen(
          query('own'),
          const ListenOptions(),
        );
        final List<int> sizes = <int>[];
        final StreamSubscription<ViewSnapshot> sub = stream.listen(
          (ViewSnapshot s) => sizes.add(s.documents.length),
        );
        addTearDown(sub.cancel);
        await _until(() => sizes.isNotEmpty, 'the first snapshot');
        expect(sizes.last, 1);

        f.failChanges();
        await f.showWhileFailing('b');
        f.heal();
        // No operation of the app: the retry after the backoff.
        await f.switched();
        expect(f.engineUser, 'b');
        await _until(() => sizes.last == 0, 'the view of the new user');
        expect(await f.queued('a'), <String>['own/doc']);
      });

      test('the failure lasts until terminate: nothing hangs, and nothing '
          'runs afterwards', () async {
        final _FailingCacheClient f = await _startedWithPendingWriteOfA();
        f.failChanges();
        await f.showWhileFailing('b');
        expect(await _request(f, _Op.write), _refused);
        // Requested before the terminate: refused at its turn.
        final Future<Object?> last = _request(f, _Op.batch);
        final Future<Object?> waiting = _request(f, _Op.waitForPendingWrites);
        await f.client.shutdown().timeout(_patience);
        expect(await last, anyOf(_refused, _terminated));
        expect(await waiting, anyOf(_refused, _terminated));

        f.heal();
        expect(await _request(f, _Op.write), _terminated);
        await f.client.clearPersistence().timeout(_patience);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(f.engineUser, 'a');
        expect(await f.queued('a'), <String>['own/doc']);
        expect(await f.queued('b'), isEmpty);
      });

      test('terminate called before the turn of the change, with a working '
          'cache: what was requested behind the change is not run as the '
          'earlier user', () async {
        final _FailingCacheClient f = await _startedWithPendingWriteOfA();
        f.auth.show('b');
        final Future<Object?> written = _request(f, _Op.write);
        final Future<Object?> read = _request(f, _Op.getQuery);
        final Future<void> terminated = f.client.shutdown();
        expect(await written, _terminated);
        expect(await read, _terminated);
        await terminated.timeout(_patience);
        expect(await f.queued('a'), <String>['own/doc']);
        expect(await f.queued('b'), isEmpty);
      });

      test('terminate called while the change waits, before the turn of an '
          'operation', () async {
        final _FailingCacheClient f = await _startedWithPendingWriteOfA();
        f.failChanges();
        await f.showWhileFailing('b');
        f.heal();
        // A task ahead: the turn of the write comes after the terminate was called.
        f.client.queue.run<void>(pump).ignore();
        final Future<Object?> written = _request(f, _Op.write);
        final Future<void> terminated = f.client.shutdown();
        expect(await written, _terminated);
        await terminated.timeout(_patience);
        expect(await f.queued('a'), <String>['own/doc']);
        expect(await f.queued('b'), isEmpty);
      });

      test('a change that fails for another reason fails the client: an '
          'operation behind it fails too', () async {
        final _FailingCacheClient f = await _startedWithPendingWriteOfA();
        f.failChanges();
        f.failure = (String _) => StateError('broken invariant');
        f.auth.show('b');
        final Object? result = await _request(f, _Op.write);
        expect(result, isStateError);
        expect(f.client.queue.isFailed, isTrue);
        expect('${await _request(f, _Op.getQuery)}', contains('broken'));
        await f.client.shutdown().timeout(_patience);
        expect(await f.queued('a'), <String>['own/doc']);
        expect(await f.queued('b'), isEmpty);
      });

      test('a waiting change that then fails for another reason, at the turn '
          'of an operation', () async {
        final _FailingCacheClient f = await _startedWithPendingWriteOfA();
        f.failChanges();
        await f.showWhileFailing('b');
        f.failure = (String _) => StateError('broken invariant');
        expect(await _request(f, _Op.write), isStateError);
        expect(f.client.queue.isFailed, isTrue);
        expect('${await _request(f, _Op.write)}', contains('broken'));
        await f.client.shutdown().timeout(_patience);
        expect(await f.queued('a'), <String>['own/doc']);
        expect(await f.queued('b'), isEmpty);
      });
    });

    group('while the change waits, the rest of the client goes on', () {
      test('removing a listener, the network switch, snapshots in sync and '
          'other retryable operations complete', () async {
        final _FailingCacheClient f = await _startedWithPendingWriteOfA();
        final QueryStream stream = await f.client.listen(
          query('own'),
          const ListenOptions(),
        );
        f.failChanges();
        await f.showWhileFailing('b');

        await f.client.stopListening(stream).timeout(_patience);
        int inSync = 0;
        void onInSync() => inSync++;
        await f.client.addSnapshotsInSyncListener(onInSync).timeout(_patience);
        expect(inSync, 1);
        await f.client
            .removeSnapshotsInSyncListener(onInSync)
            .timeout(_patience);
        await f.client.disableNetwork().timeout(_patience);
        await f.client.enableNetwork().timeout(_patience);
        // Another retryable operation: its attempt completes, behind the change that still waits.
        bool ran = false;
        await f.client.remoteStore
            .enqueueRetryable(() async => ran = true)
            .timeout(_patience);
        expect(ran, isFalse);
        expect(f.engineUser, 'a');

        f.heal();
        await f.switched();
        await _until(() => ran, 'the operation behind the change');
        expect(f.engineUser, 'b');
        expect(await _request(f, _Op.pendingWriteCount), 'count 0');
      });

      test('a stream opened between the event and the switch never sends the '
          'earlier user\'s queue with the new user\'s token', () async {
        final _FailingCacheClient f = await _startedWithPendingWriteOfA();
        // Another retryable operation waits ahead of the change: the change is not tried, and the network stays on.
        bool blocked = true;
        await f.client.remoteStore.enqueueRetryable(() async {
          if (blocked) {
            throw TransientDatabaseException('Simulated error', 'busy');
          }
        });
        f.auth.show('b');
        await _drained(f.client);
        expect(f.client.pendingUserChanges, 1);
        expect(f.engineUser, 'a');

        // New streams, while the engine still holds the queue of A and the provider shows B.
        final int before = f.transport.calls.length;
        await f.client.disableNetwork().timeout(_patience);
        await f.client.enableNetwork().timeout(_patience);
        await Future<void>.delayed(_latency * 10);
        await _until(
          () => f.transport.calls.every((_Call c) => c.who != '<pending>'),
          'the streams',
        );
        for (final _Call call in f.transport.calls.skip(before)) {
          if (call.who != 'a') {
            expect(
              call.sent,
              isNot(contains('write own/doc')),
              reason: '$call',
            );
          }
        }
        // And nothing of B goes into the queue of A.
        expect(await _request(f, _Op.write), _refused);
        expect(await f.queued('a'), <String>['own/doc']);

        blocked = false;
        f.transport.holdWrites = false;
        await f.write('after/doc').timeout(_patience);
        expect(f.engineUser, 'b');
        expect(f.transport.senders('write after/doc'), <String>['b']);
        expect(f.transport.senders('write own/doc'), everyElement('a'));
        expect(f.transport.senders('write new/write'), isEmpty);
      });

      test('an operation does not push the retry of the change away', () async {
        final _FailingCacheClient f = await _startedWithPendingWriteOfA();
        f.failChanges();
        await f.showWhileFailing('b');
        final TimerTask? retry = f.scheduler.getTask(TaskId.asyncQueueRetry);
        expect(retry, isNotNull);
        for (int i = 0; i < 5; i++) {
          expect(await _request(f, _Op.pendingWriteCount), _refused);
        }
        expect(
          identical(f.scheduler.getTask(TaskId.asyncQueueRetry), retry),
          isTrue,
          reason: 'the retry that was scheduled is still the one that waits',
        );
      });

      test('with a working cache nothing is refused, and a write still '
          'reaches a listener before anything else runs', () async {
        final _FailingCacheClient f = await _FailingCacheClient.start('a');
        f.transport.holdWrites = true;
        final QueryStream stream = await f.client.listen(
          query('own'),
          const ListenOptions(),
        );
        final List<String> log = <String>[];
        final StreamSubscription<ViewSnapshot> sub = stream.listen(
          (ViewSnapshot s) => log.add('snapshot ${s.documents.length}'),
        );
        addTearDown(sub.cancel);
        await _until(() => log.isNotEmpty, 'the first snapshot');
        log.clear();

        f.auth.show('b');
        f.write('own/doc').ignore();
        f.client.queue.run<void>(() async => log.add('next task')).ignore();
        await _drained(f.client);
        await pump();
        expect(f.client.pendingUserChanges, 0);
        expect(log, <String>['snapshot 1', 'next task']);
        expect(await f.queued('b'), <String>['own/doc']);
      });
    });

    group('an event for the user who was announced last (a refreshed token) '
        'is no user change', () {
      /// What the app gets from a cached read and a new listener.
      Future<void> expectReadsWork(_FailingCacheClient f, String docs) async {
        expect(await _request(f, _Op.getDocument), 'document own/doc');
        expect(await _request(f, _Op.listen), 'documents $docs');
        expect(await _request(f, _Op.pendingWriteCount), isA<String>());
      }

      for (final String? user in <String?>['a', null]) {
        test('while an acknowledgement cannot be stored, user $user', () async {
          final _FailingCacheClient f = await _FailingCacheClient.start(user);
          // The acknowledgement failed and so did its retry without a delay: the next one is a second away.
          int failedAcknowledgements = 0;
          f.fails = (String action) {
            if (action == 'Acknowledge batch') {
              failedAcknowledgements++;
              return true;
            }
            return false;
          };
          f.write('own/doc').ignore();
          await _until(
            () => failedAcknowledgements >= 2,
            'the acknowledgement that cannot be stored',
          );
          await _drained(f.client);
          expect(f.client.remoteStore.hasPendingRetryableOperations, isTrue);
          await expectReadsWork(f, '[own/doc]');

          f.auth.show(user);
          await _drained(f.client);
          expect(f.client.pendingUserChanges, 0);
          await expectReadsWork(f, '[own/doc]');
          expect(await _request(f, _Op.write), isNot(_refused));
          await Future<void>.delayed(const Duration(milliseconds: 1200));
          expect(f.client.pendingUserChanges, 0);
          await expectReadsWork(f, '[own/doc]');
          expect(await f.queued(user), contains('new/write'));
        });
      }

      test('behind another operation that waits for the cache: nothing is '
          'refused and the network stays on', () async {
        final _FailingCacheClient f = await _startedWithPendingWriteOfA();
        bool blocked = true;
        await f.client.remoteStore.enqueueRetryable(() async {
          if (blocked) {
            throw TransientDatabaseException('Simulated error', 'busy');
          }
        });
        f.auth.show('a');
        await _drained(f.client);
        expect(f.client.pendingUserChanges, 0);
        expect(f.client.remoteStore.canUseNetwork, isTrue);
        await expectReadsWork(f, '[own/doc]');
        expect(await _request(f, _Op.write), '<pending>');
        expect(await f.queued('a'), <String>['own/doc', 'new/write']);

        blocked = false;
        await _until(
          () => !f.client.remoteStore.hasPendingRetryableOperations,
          'the retry',
        );
        expect(f.client.pendingUserChanges, 0);
        expect(f.engineUser, 'a');
        expect(f.client.remoteStore.canUseNetwork, isTrue);
      });

      test('while a change from A to B waits, a refresh of B neither ends nor '
          'adds to the wait', () async {
        final _FailingCacheClient f = await _startedWithPendingWriteOfA()
          ..failChanges();
        await f.showWhileFailing('b');
        expect(f.client.pendingUserChanges, 1);
        f.auth.show('b');
        await _drained(f.client);
        expect(f.client.pendingUserChanges, 1);
        expect(await _request(f, _Op.write), _refused);
        expect(await _request(f, _Op.getDocument), _refused);
        expect(f.engineUser, 'a');

        f.heal();
        expect(await _request(f, _Op.write), '<pending>');
        expect(f.client.pendingUserChanges, 0);
        expect(f.engineUser, 'b');
        expect(await f.queued('a'), <String>['own/doc']);
        expect(await f.queued('b'), <String>['new/write']);
      });

      test('A to B, B again, back to A: two changes wait, and the engine ends '
          'with A', () async {
        final _FailingCacheClient f = await _startedWithPendingWriteOfA()
          ..failChanges();
        await f.showWhileFailing('b');
        f.auth.show('b');
        f.auth.show('a');
        await _drained(f.client);
        expect(f.client.pendingUserChanges, 2);
        expect(await _request(f, _Op.write), _refused);
        expect(await _request(f, _Op.getDocument), _refused);

        f.heal();
        expect(await _request(f, _Op.write), '<pending>');
        expect(f.client.pendingUserChanges, 0);
        expect(f.engineUser, 'a');
        expect(await f.queued('a'), <String>['own/doc', 'new/write']);
        expect(await f.queued('b'), isEmpty);
        f.auth.show('a');
        await _drained(f.client);
        expect(f.client.pendingUserChanges, 0);
      });

      test('requested in the turn of a refresh that terminate drops: the '
          'request gets what it gets without the refresh', () async {
        Future<Object?> outcome({required bool refresh}) async {
          final _FailingCacheClient f = await _FailingCacheClient.start('a');
          if (refresh) {
            f.auth.show('a');
          }
          final Future<Object?> requested = _request(f, _Op.pendingWriteCount);
          await f.client.shutdown();
          return requested;
        }

        final Object? without = await outcome(refresh: false);
        expect(without, isNot(_terminated));
        expect(await outcome(refresh: true), without);
      });
    });

    // Fixed seeds: a failure names its seed and its steps.
    for (int seed = 1; seed <= 80; seed++) {
      test('writes, user changes and cache failures interleaved, seed '
          '$seed', () {
        return _interleavedWithFailures(seed);
      });
    }
  });
}
