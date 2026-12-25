// What the app requests from Firestore in its own auth listener belongs to the user of the event.
//
// The real FirebaseAuth of firebase_auth_providers_dart behind the public FirebaseFirestore (and, for the
// initialization, the FirestoreClient), over a transport with latency that records the token each stream takes.
//
// What these tests protect: the client takes the place of a user change on its queue inside the event of the auth
// provider, so a write, a batch, a listen or a waitForPendingWrites that a listener of authStateChanges(),
// idTokenChanges(), userChanges() or onTokenChanged issues in the turn of the event is queued behind the change. When
// the change is queued later instead (an asynchronous subject, a `then` on the initialization), such a request runs
// as the earlier user: it goes out with that user's token, or stays in that user's mutation queue.
//
// Not covered, and documented in the guide: a listener of `onTokenChanged` that was registered before Firestore's
// own (before the FirebaseFirestore instance was first used).
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/auth/credentials_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/auth/firebase_auth_credentials_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/auth/user.dart'
    as firestore;
import 'package:cloud_firestore_dart/src/firebase/firestore/core/database_info.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/event_manager.dart'
    show ListenOptions;
import 'package:cloud_firestore_dart/src/firebase/firestore/core/firestore_client.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/query_stream.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/transaction.dart'
    as core
    show Transaction;
import 'package:cloud_firestore_dart/src/firebase/firestore/core/view_snapshot.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/load_bundle_task.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/database_id.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/mutation.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/mutation_batch.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/channel_options_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/datastore.dart'
    show Datastore;
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/firestore_transport.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/timer_task.dart';
import 'package:cloud_firestore_dart/src/proto/index.dart' as proto;
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    as auth;
import 'package:grpc/grpc.dart' as grpc;
import 'package:protobuf/protobuf.dart';
import 'package:protobuf/well_known_types/google/protobuf/timestamp.pb.dart'
    as pb;
import 'package:rxdart/rxdart.dart';
import 'package:test/test.dart';

import '../../../../../../../firebase_auth/firebase_auth_providers_dart/test/fakes.dart'
    show pump;
import '../../../../../../../firebase_auth/firebase_auth_providers_dart/test/harness.dart';
import '../../../../util/test_util.dart';
import '../init_error_test.dart' show failingOpener;

part 'user_change_before_first_delivery_cases.dart';
part 'user_change_waits_for_cache_cases.dart';

/// How long the transport takes to hand out metadata and to answer.
const Duration _latency = Duration(milliseconds: 10);

/// How long a condition may take to hold, on a slow machine.
const Duration _patience = Duration(seconds: 20);

/// Waits until [condition] holds; fails the test when it does not within [_patience].
Future<void> _until(bool Function() condition, String what) async {
  final Stopwatch waited = Stopwatch()..start();
  while (!condition()) {
    if (waited.elapsed > _patience) {
      fail('Waited $_patience for $what.');
    }
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
}

/// Completes when everything that is on the queue of [client] now has run.
Future<void> _drained(FirestoreClient client) =>
    client.queue.run<void>(() async {});

/// The label of a request without a token.
const String _nobody = '<nobody>';

String _subOf(String? authorization) {
  if (authorization == null) {
    return _nobody;
  }
  final String token = authorization.startsWith('Bearer ')
      ? authorization.substring(7)
      : authorization;
  return IdTokenResult(token).claims['sub'] as String? ?? '<no sub>';
}

/// One stream the transport started, the user whose token it took and what was sent on it.
class _Call {
  String who = '<pending>';
  final List<String> sent = <String>[];

  @override
  String toString() => '$who sent=$sent';
}

class _Response implements grpc.Response {
  _Response(this.onCancel);

  final Future<void> Function() onCancel;

  @override
  Future<void> cancel() async => onCancel();

  @override
  Future<Map<String, String>> get headers async => <String, String>{};

  @override
  Future<Map<String, String>> get trailers async => <String, String>{};
}

/// Records who each stream belongs to; acknowledges writes after [_latency], unless [holdWrites].
class _RecordingTransport implements FirestoreTransport {
  _RecordingTransport(this.options);

  final ChannelOptionsProvider options;
  final List<_Call> calls = <_Call>[];

  /// While set, writes are recorded and not acknowledged.
  bool holdWrites = false;

  @override
  ResponseStream<Res>
  startCall<Req extends GeneratedMessage, Res extends GeneratedMessage>(
    FirestoreRpc<Req, Res> rpc,
    Stream<Req> requests, {
    grpc.CallOptions? options,
  }) {
    final _Call call = _Call();
    calls.add(call);
    final StreamController<Res> out = StreamController<Res>();
    StreamSubscription<Req>? subscription;
    void answer(Res response) => Timer(_latency, () {
      if (!out.isClosed) {
        out.add(response);
      }
    });
    unawaited(() async {
      final Map<String, String> metadata = <String, String>{};
      final grpc.CallOptions merged = this.options.callOptions.mergedWith(
        options,
      );
      try {
        for (final grpc.MetadataProvider provider in merged.metadataProviders) {
          await provider(metadata, 'https://firestore.googleapis.com/');
        }
        await Future<void>.delayed(_latency);
      } on Object catch (e) {
        call.who = '<token error ${e.runtimeType}>';
        out.addError(const grpc.GrpcError.unauthenticated());
        return;
      }
      String? authorization;
      metadata.forEach((String k, String v) {
        if (k.toLowerCase() == 'authorization') {
          authorization = v;
        }
      });
      call.who = _subOf(authorization);
      subscription = requests.listen((Req request) {
        if (request is proto.WriteRequest) {
          if (request.writes.isEmpty) {
            call.sent.add('handshake');
            answer((proto.WriteResponse()..streamToken = <int>[1]) as Res);
            return;
          }
          call.sent.addAll(<String>[
            for (final proto.Write w in request.writes)
              'write ${w.update.name.split('/documents/').last}',
          ]);
          if (holdWrites) {
            return;
          }
          final pb.Timestamp time = pb.Timestamp.fromDateTime(
            DateTime.utc(2026),
          );
          answer(
            (proto.WriteResponse()
                  ..streamToken = <int>[2]
                  ..commitTime = time
                  ..writeResults.addAll(<proto.WriteResult>[
                    for (final proto.Write _ in request.writes)
                      proto.WriteResult()..updateTime = time,
                  ]))
                as Res,
          );
        } else if (request is proto.ListenRequest) {
          call.sent.add(
            request.hasAddTarget()
                ? 'listen ${request.addTarget.query.structuredQuery.from.map((proto.StructuredQuery_CollectionSelector c) => c.collectionId).join(',')}'
                : 'unlisten',
          );
        }
      });
    }());
    return ResponseStream<Res>(
      _Response(() async {
        await subscription?.cancel();
        unawaited(out.close());
      }),
      out.stream,
    );
  }

  @override
  Future<void> shutdown() async {}

  /// Who sent [what], one entry per stream it went out on.
  List<String> senders(String what) => <String>[
    for (final _Call c in calls)
      if (c.sent.contains(what)) c.who,
  ];
}

enum _Stream { authStateChanges, idTokenChanges, userChanges, onTokenChanged }

/// From whom to whom: nobody to B, A to B, A to nobody.
enum _Change {
  nobodyToB('nobody to B'),
  aToB('A to B'),
  aToNobody('A to signed out');

  const _Change(this.label);

  final String label;

  bool get startsSignedIn => this != nobodyToB;

  bool get endsSignedIn => this != aToNobody;
}

enum _Request { write, batch, listen, waitForPendingWrites }

int _apps = 0;

class _Rig {
  final FakeBackend backend = FakeBackend();
  late final auth.FirebaseAuth firebaseAuth = backend.create(
    storage: auth.InMemoryAuthStorage(),
  );
  _RecordingTransport? _transport;

  _RecordingTransport get transport => _transport!;

  /// The first user, when the change starts signed in.
  auth.User? userA;

  void install() {
    addTearDown(firebaseAuth.dispose);
    Datastore.transportOverride =
        (DatabaseInfo info, ChannelOptionsProvider options) =>
            _transport = _RecordingTransport(options);
    addTearDown(() => Datastore.transportOverride = null);
  }

  Future<void> signInA() async {
    await firebaseAuth.signInAnonymously();
    userA = firebaseAuth.currentUser;
  }

  /// The label the transport gives the user who is signed in now.
  String get current => firebaseAuth.uid ?? _nobody;

  Future<void> change(_Change change) async {
    if (change.endsSignedIn) {
      await firebaseAuth.signInWithEmailAndPassword(
        email: 'b@example.com',
        password: 'x',
      );
    } else {
      await firebaseAuth.signOut();
    }
  }

  /// Brings the first user back (or signs out, when there was none).
  Future<void> changeBack() async {
    final auth.User? first = userA;
    if (first != null) {
      await firebaseAuth.updateCurrentUser(first);
    } else {
      await firebaseAuth.signOut();
    }
  }

  /// Calls [onEvent] for every event of [stream], as an app's listener would be.
  StreamSubscription<Object?> listen(_Stream stream, void Function() onEvent) {
    void on(Object? _) => onEvent();
    return switch (stream) {
      _Stream.authStateChanges => firebaseAuth.authStateChanges().listen(on),
      _Stream.idTokenChanges => firebaseAuth.idTokenChanges().listen(on),
      _Stream.userChanges => firebaseAuth.userChanges().listen(on),
      _Stream.onTokenChanged => firebaseAuth.onTokenChanged.listen(on),
    };
  }
}

const Map<String, Object?> _data = <String, Object?>{'a': 1};

/// A listener of [stream] issues [request] in the turn of the event of [change].
Future<void> _listenerRequests(
  _Stream stream,
  _Change change,
  _Request request, {
  required bool online,
}) async {
  final _Rig r = _Rig()..install();
  if (change.startsSignedIn) {
    await r.signInA();
  }
  final String first = r.current;
  final FirebaseApp app = FirebaseApp.withOptions(
    const FirebaseOptions(apiKey: 'key', appId: 'appId', projectId: 'demo-p'),
    dependencies: null,
    name: 'listener-user-switch-${_apps++}',
  );
  addTearDown(app.delete);
  app.authProvider = r.firebaseAuth;
  final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
    app: app,
    settings: Settings(persistenceEnabled: false),
  );
  addTearDown(firestore.terminate);

  // The first user uses Firestore, so its streams are open (online) and the client listens to the auth provider.
  if (online) {
    await firestore.doc('warm/up').set(_data);
    expect(r.transport.senders('write warm/up'), <String>[first]);
  } else {
    await firestore.disableNetwork();
  }
  if (request == _Request.listen && online) {
    // The first user's listen stream is open: a listen queued for the first user goes out on it at once. (Offline
    // nothing is sent before the switch either way: those cases are controls.)
    addTearDown(
      firestore
          .collection('warm')
          .snapshots()
          .listen((_) {}, onError: (Object _) {})
          .cancel,
    );
    await _until(
      () => r.transport.senders('listen warm').isNotEmpty,
      'the first listen',
    );
    expect(r.transport.senders('listen warm'), <String>[first]);
  }
  if (request == _Request.waitForPendingWrites) {
    // A write of the first user that is not acknowledged: a wait registered for the first user hangs on it.
    if (online) {
      r.transport.holdWrites = true;
    }
    firestore.doc('first/pending').set(_data).ignore();
    if (online) {
      await _until(
        () => r.transport.senders('write first/pending').isNotEmpty,
        'the pending write',
      );
    } else {
      await pump();
    }
    expect(
      r.transport.senders('write first/pending'),
      online ? <String>[first] : isEmpty,
    );
  }

  // The app's listener, registered after the Firestore instance was used.
  bool armed = false;
  Future<void>? requested;
  void onEvent() {
    if (!armed) {
      return;
    }
    armed = false;
    switch (request) {
      case _Request.write:
        requested = firestore.doc('x/profile').set(_data);
      case _Request.batch:
        requested =
            (firestore.batch()
                  ..set(firestore.doc('x/profile'), _data)
                  ..set(firestore.doc('x/settings'), _data))
                .commit();
      case _Request.listen:
        addTearDown(
          firestore
              .collection('inbox')
              .snapshots()
              .listen((_) {}, onError: (Object _) {})
              .cancel,
        );
      case _Request.waitForPendingWrites:
        requested = firestore.waitForPendingWrites();
    }
    requested?.ignore();
  }

  addTearDown(r.listen(stream, onEvent).cancel);
  // The streams that start with the current user have emitted it.
  await pump();

  armed = true;
  await r.change(change);
  final String second = r.current;
  expect(second, isNot(first));
  await _until(() => !armed, 'the listener');
  expect(armed, isFalse, reason: 'the listener ran');

  if (request == _Request.waitForPendingWrites) {
    // The second user has no writes: its wait is over, and it did not fail with the first user's.
    await requested!.timeout(_patience);
    return;
  }

  if (!online) {
    await firestore.enableNetwork();
  }
  if (request == _Request.listen) {
    await _until(
      () => r.transport.senders('listen inbox').isNotEmpty,
      'the listen',
    );
  } else {
    await _until(
      () => r.transport.senders('write x/profile').isNotEmpty,
      'the write',
    );
    // The batch is one request: its second document went with the first.
  }

  if (request == _Request.listen) {
    expect(r.transport.senders('listen inbox'), <String>[second]);
    return;
  }

  final List<String> documents = <String>[
    'x/profile',
    if (request == _Request.batch) 'x/settings',
  ];
  for (final String document in documents) {
    expect(r.transport.senders('write $document'), <String>[
      second,
    ], reason: document);
  }
  await requested!.timeout(_patience);

  // Nothing of it was left in the first user's queue.
  await r.changeBack();
  // A write of the user who is back, acknowledged: what was left in that user's queue went out before it.
  await firestore.doc('sync/back').set(_data).timeout(_patience);
  for (final String document in documents) {
    expect(
      r.transport.senders('write $document'),
      <String>[second],
      reason: '$document, after the first user is back',
    );
  }
}

/// A token whose `sub` claim is [uid].
String _tokenOf(String uid) {
  String enc(Object o) =>
      base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
  return '${enc(<String, String>{'alg': 'none'})}.'
      '${enc(<String, String>{'sub': uid})}.sig';
}

/// An auth provider that announces synchronously, as FirebaseAuth does, when the test calls [show].
class _SyncAuth extends AuthTokenProvider {
  _SyncAuth(this.uid);

  final StreamController<AuthTokenChange> changes =
      StreamController<AuthTokenChange>.broadcast(sync: true);

  @override
  String? uid;

  void show(String? next) {
    uid = next;
    changes.add(AuthTokenChange(next == null ? '' : 'placeholder'));
  }

  @override
  Future<IdTokenResult> getAccessToken({required bool forceRefresh}) async {
    final String? user = uid;
    if (user == null) {
      throw FirebaseNoSignedInUserException('No user is signed in.');
    }
    return IdTokenResult(_tokenOf(user));
  }

  @override
  Stream<AuthTokenChange> get onTokenChanged => changes.stream;
}

/// A [FirestoreClient] over [auth] and a recording transport.
class _FakeAuthClient {
  _FakeAuthClient(this.auth, {OpenDatabase? openDatabase}) {
    Datastore.transportOverride =
        (DatabaseInfo info, ChannelOptionsProvider options) =>
            _transport = _RecordingTransport(options);
    addTearDown(() => Datastore.transportOverride = null);
    client = FirestoreClient.start(
      DatabaseInfo(
        DatabaseId.forProject('demo-p'),
        'fake-auth-${_apps++}',
        'firestore.googleapis.com',
        sslEnabled: true,
      ),
      Settings(persistenceEnabled: openDatabase != null),
      credentials,
      openDatabase,
      BehaviorSubject<bool>.seeded(true),
      TaskScheduler(''),
    );
    addTearDown(client.shutdown);
  }

  final _SyncAuth auth;
  late final FirebaseAuthCredentialsProvider credentials =
      FirebaseAuthCredentialsProvider(auth);
  late final FirestoreClient client;
  _RecordingTransport? _transport;

  _RecordingTransport get transport => _transport!;

  Future<void> write(String path) =>
      client.write(<Mutation>[setMutation(path, _data)]);
}

/// A [FirestoreClient] whose initialization waits for [release].
class _HeldClient {
  _HeldClient(this.r) {
    client = FirestoreClient.start(
      DatabaseInfo(
        DatabaseId.forProject('demo-p'),
        'held-${_apps++}',
        'firestore.googleapis.com',
        sslEnabled: true,
      ),
      Settings(persistenceEnabled: false),
      FirebaseAuthCredentialsProvider(r.firebaseAuth),
      null,
      BehaviorSubject<bool>.seeded(true),
      TaskScheduler(''),
      after: _release.future,
    );
    addTearDown(client.shutdown);
    addTearDown(release);
  }

  final _Rig r;
  late final FirestoreClient client;
  final Completer<void> _release = Completer<void>();

  void release() {
    if (!_release.isCompleted) {
      _release.complete();
    }
  }

  Future<void> write(String path) =>
      client.write(<Mutation>[setMutation(path, _data)]);
}

/// A [FirestoreClient] over a [_SyncAuth] and a recording transport, whose initialization waits for [release].
class _HeldFakeAuthClient {
  _HeldFakeAuthClient(this.auth) {
    Datastore.transportOverride =
        (DatabaseInfo info, ChannelOptionsProvider options) =>
            _transport = _RecordingTransport(options);
    addTearDown(() => Datastore.transportOverride = null);
    client = FirestoreClient.start(
      DatabaseInfo(
        DatabaseId.forProject('demo-p'),
        'held-fake-auth-${_apps++}',
        'firestore.googleapis.com',
        sslEnabled: true,
      ),
      Settings(persistenceEnabled: false),
      FirebaseAuthCredentialsProvider(auth),
      null,
      BehaviorSubject<bool>.seeded(true),
      TaskScheduler(''),
      after: _release.future,
    );
    addTearDown(client.shutdown);
    addTearDown(release);
  }

  final _SyncAuth auth;
  late final FirestoreClient client;
  final Completer<void> _release = Completer<void>();
  _RecordingTransport? _transport;

  _RecordingTransport get transport => _transport!;

  bool get released => _release.isCompleted;

  void release() {
    if (!_release.isCompleted) {
      _release.complete();
    }
  }

  /// The user the engine works for.
  String? get engineUser => client.syncEngine.currentUser.uid;

  Future<void> write(String path) =>
      client.write(<Mutation>[setMutation(path, _data)]);
}

/// Init, operations and user changes interleaved as [seed] says. Checks that the engine ends on the user the provider
/// shows, and that every write went out as the user shown when it was requested, and as nobody else.
///
/// With [beforeFirstDelivery] the steps start in the synchronous step that created the client, so the first of them
/// (user changes and writes) come before the credentials provider delivered its first user.
Future<void> _interleaved(int seed, {bool beforeFirstDelivery = false}) async {
  final Random random = Random(seed);
  const List<String?> users = <String?>['a', 'b', 'c', null];
  final _HeldFakeAuthClient h = _HeldFakeAuthClient(_SyncAuth('a'));
  if (!beforeFirstDelivery) {
    await pump();
  }

  final List<String> log = <String>[];
  final Map<String, String?> requestedAs = <String, String?>{};
  final List<Future<void>> written = <Future<void>>[];
  int writes = 0;
  // A step that waits for the initialization only makes sense once it was let go; the others fit anywhere.
  final int steps = 8 + random.nextInt(8);
  for (int i = 0; i < steps; i++) {
    switch (random.nextInt(h.released ? 7 : 6)) {
      case 0:
      case 1:
        String? next = users[random.nextInt(users.length)];
        if (next == h.auth.uid) {
          next = users[(users.indexOf(next) + 1) % users.length];
        }
        log.add('show $next');
        h.auth.show(next);
      case 2:
        final String path = 'w/${writes++}';
        log.add('write $path as ${h.auth.uid}');
        requestedAs[path] = h.auth.uid;
        written.add(h.write(path)..ignore());
      case 3:
        final int ms = random.nextInt(8);
        log.add('task of $ms ms');
        h.client.queue
            .run<void>(() => Future<void>.delayed(Duration(milliseconds: ms)))
            .ignore();
      case 4:
        log.add('release');
        h.release();
      case 5:
        final int ms = random.nextInt(6);
        log.add('wait $ms ms');
        if (ms == 0) {
          await pump();
        } else {
          await Future<void>.delayed(Duration(milliseconds: ms));
        }
      case 6:
        log.add('await initialized');
        await h.client.initialized;
    }
  }
  h.release();
  await h.client.initialized;
  await _drained(h.client);
  final String trace = 'seed $seed: ${log.join(', ')}';

  expect(h.engineUser, h.auth.uid, reason: 'the engine\'s user. $trace');

  // Every user comes back once, and a write of that user is acknowledged: what the queue of that user held went out
  // before it.
  int round = 0;
  for (final String? user in <String?>[...users, users.first]) {
    if (h.auth.uid != user) {
      h.auth.show(user);
    }
    await h.write('sync/${round++}').timeout(_patience);
    expect(h.engineUser, user, reason: trace);
  }
  await Future.wait(written).timeout(_patience);
  requestedAs.forEach((String path, String? user) {
    final List<String> senders = h.transport.senders('write $path');
    expect(senders, isNotEmpty, reason: '$path. $trace');
    expect(senders, everyElement(user ?? _nobody), reason: '$path. $trace');
  });
  await h.client.shutdown();
}

void main() {
  group('a request in the app\'s auth listener belongs to the new user', () {
    for (final _Stream stream in _Stream.values) {
      for (final _Change change in _Change.values) {
        for (final _Request request in _Request.values) {
          for (final bool online in <bool>[true, false]) {
            test(
              '${request.name} in a ${stream.name} listener, ${change.label}, '
              '${online ? 'online' : 'offline'}',
              () {
                return _listenerRequests(
                  stream,
                  change,
                  request,
                  online: online,
                );
              },
            );
          }
        }
      }
    }
  });

  group('a user change while the client initializes', () {
    for (final _Change change in _Change.values) {
      test(
        'a write in an authStateChanges listener, ${change.label}',
        () async {
          final _Rig r = _Rig()..install();
          if (change.startsSignedIn) {
            await r.signInA();
          }
          final _HeldClient held = _HeldClient(r);
          bool armed = false;
          Future<void>? written;
          addTearDown(
            r.listen(_Stream.authStateChanges, () {
              if (armed) {
                armed = false;
                written = held.write('x/profile')..ignore();
              }
            }).cancel,
          );
          await pump();

          armed = true;
          await r.change(change);
          final String second = r.current;
          await _until(() => !armed, 'the listener');
          expect(armed, isFalse, reason: 'the listener ran');

          held.release();
          await held.client.initialized;
          await _until(
            () => r.transport.senders('write x/profile').isNotEmpty,
            'the write',
          );
          expect(r.transport.senders('write x/profile'), <String>[second]);
          await written!.timeout(_patience);

          await r.changeBack();
          await held.write('sync/back').timeout(_patience);
          expect(r.transport.senders('write x/profile'), <String>[second]);
        },
      );
    }

    test('a write right after the sign-in call returns, A to B', () async {
      final _Rig r = _Rig()..install();
      await r.signInA();
      final _HeldClient held = _HeldClient(r);
      await pump();

      await r.change(_Change.aToB);
      final String second = r.current;
      final Future<void> written = held.write('x/profile')..ignore();

      held.release();
      await held.client.initialized;
      await _until(
        () => r.transport.senders('write x/profile').isNotEmpty,
        'the write',
      );
      expect(r.transport.senders('write x/profile'), <String>[second]);
      await written.timeout(_patience);
    });
  });

  group('control: what the first user requested stays the first user\'s', () {
    test('a write queued before the sign-in, offline: sent when the first '
        'user is back, never as the second', () async {
      final _Rig r = _Rig()..install();
      await r.signInA();
      final String first = r.current;
      final _HeldClient held = _HeldClient(r)..release();
      await held.client.initialized;
      await held.client.disableNetwork();

      // In the turn that starts the sign-in.
      final Future<void> written = held.write('first/doc')..ignore();
      await r.change(_Change.aToB);
      final String second = r.current;
      await held.client.enableNetwork();
      final Future<void> other = held.write('second/doc');
      // Acknowledged: a write queued before it for the same user would have gone out first.
      await other.timeout(_patience);
      expect(r.transport.senders('write first/doc'), isEmpty);
      expect(r.transport.senders('write second/doc'), <String>[second]);
      await other.timeout(_patience);

      await r.changeBack();
      await _until(
        () => r.transport.senders('write first/doc').isNotEmpty,
        'the first write',
      );
      expect(r.transport.senders('write first/doc'), <String>[first]);
      await written.timeout(_patience);
    });

    test(
      'a write queued while the client initializes, before the event: it '
      'is the first user\'s, the one after the event the second\'s',
      () async {
        final _Rig r = _Rig()..install();
        await r.signInA();
        final String first = r.current;
        final _HeldClient held = _HeldClient(r);
        await pump();

        final Future<void> before = held.write('first/doc')..ignore();
        await r.change(_Change.aToB);
        final String second = r.current;
        final Future<void> after = held.write('second/doc')..ignore();

        held.release();
        await held.client.initialized;
        await after.timeout(_patience);
        expect(r.transport.senders('write second/doc'), <String>[second]);
        expect(r.transport.senders('write first/doc'), isNot(contains(second)));
        await after.timeout(_patience);

        await r.changeBack();
        await before.timeout(_patience);
        expect(r.transport.senders('write first/doc'), contains(first));
        expect(r.transport.senders('write first/doc'), everyElement(first));
        expect(r.transport.senders('write second/doc'), <String>[second]);
        await before.timeout(_patience);
      },
    );

    test('several changes in one turn: each request belongs to the user '
        'shown when it was made', () async {
      final _FakeAuthClient f = _FakeAuthClient(_SyncAuth('a'));
      await f.client.initialized;
      await f.write('warm/up');
      expect(f.transport.senders('write warm/up'), <String>['a']);

      final Future<void> ofA = f.write('of/a')..ignore();
      f.auth.show('b');
      f.auth.show(null);
      f.auth.show('c');
      final Future<void> ofC = f.write('of/c');
      await ofC.timeout(_patience);
      expect(f.transport.senders('write of/c'), <String>['c']);
      await ofC.timeout(_patience);
      expect(f.transport.senders('write of/a'), everyElement('a'));

      f.auth.show('a');
      await ofA.timeout(_patience);
      expect(f.transport.senders('write of/a'), contains('a'));
      expect(f.transport.senders('write of/a'), everyElement('a'));
      await ofA.timeout(_patience);
    });

    test('online, a write issued before the sign-in call goes out as the '
        'first user', () async {
      final _Rig r = _Rig()..install();
      await r.signInA();
      final String first = r.current;
      final _HeldClient held = _HeldClient(r)..release();
      await held.client.initialized;
      await held.write('warm/up');

      final Future<void> written = held.write('first/doc');
      await written.timeout(_patience);
      await r.change(_Change.aToB);
      // Acknowledged for the second user: what its queue held before it went out first.
      await held.write('sync/after').timeout(_patience);
      expect(r.transport.senders('write first/doc'), <String>[first]);
    });
  });

  group('inside the event', () {
    /// Runs [body] and returns what reached the zone uncaught.
    Future<List<Object>> uncaughtOf(Future<void> Function() body) async {
      final List<Object> uncaught = <Object>[];
      final Completer<void> done = Completer<void>();
      runZonedGuarded(
        () => unawaited(body().whenComplete(done.complete)),
        (Object error, StackTrace _) => uncaught.add(error),
      );
      await done.future;
      return uncaught;
    }

    test('a listener that terminates the client', () async {
      late _FakeAuthClient f;
      final List<Object> uncaught = await uncaughtOf(() async {
        f = _FakeAuthClient(_SyncAuth('a'));
        await f.client.initialized;
        await f.write('warm/up');
        final StreamSubscription<AuthTokenChange> app = f.auth.changes.stream
            .listen((AuthTokenChange _) => unawaited(f.client.shutdown()));
        f.auth.show('b');
        await _until(() => f.client.isTerminated, 'the terminate');
        await app.cancel();
        await f.client.shutdown();
      });
      expect(uncaught, isEmpty);
      expect(f.client.isTerminated, isTrue);
      // The change whose turn came after the terminate started nothing for the new user.
      expect(f.transport.calls.map((_Call c) => c.who), everyElement('a'));
    });

    test('a change after terminate was called, in the same turn', () async {
      late _FakeAuthClient f;
      final List<Object> uncaught = await uncaughtOf(() async {
        f = _FakeAuthClient(_SyncAuth('a'));
        await f.client.initialized;
        await f.write('warm/up');
        final Future<void> terminated = f.client.shutdown();
        f.auth.show('b');
        await terminated;
        // Nothing follows a terminate that could be waited for: time for a stream of the new user to show up.
        await Future<void>.delayed(_latency * 5);
      });
      expect(uncaught, isEmpty);
      expect(f.transport.calls.map((_Call c) => c.who), everyElement('a'));
    });

    test('a listener that writes and signs out: the write is never sent as '
        'somebody else', () async {
      final _Rig r = _Rig()..install();
      await r.signInA();
      final _HeldClient held = _HeldClient(r)..release();
      await held.client.initialized;
      await held.write('warm/up');
      bool armed = true;
      final List<Object> uncaught = await uncaughtOf(() async {
        final StreamSubscription<AuthTokenChange> app = r
            .firebaseAuth
            .onTokenChanged
            .listen((AuthTokenChange _) {
              if (armed && r.firebaseAuth.uid != r.userA!.uid) {
                armed = false;
                held.write('x/profile').ignore();
                unawaited(r.firebaseAuth.signOut());
              }
            });
        await r.change(_Change.aToB);
        await _until(
          () => !armed && r.firebaseAuth.uid == null,
          'the sign-out',
        );
        await app.cancel();
      });
      expect(uncaught, isEmpty);
      expect(armed, isFalse);
      expect(r.firebaseAuth.uid, isNull);
      expect(
        r.transport.senders('write x/profile'),
        everyElement('uid-of-b@example.com'),
      );
      // The client followed to the end: signed out.
      await held.write('public/doc').timeout(_patience);
      expect(r.transport.senders('write public/doc'), <String>[_nobody]);
    });

    test('changes during and after an initialization that failed', () async {
      final Completer<void> opening = Completer<void>();
      late _FakeAuthClient f;
      Object? writeError;
      final List<Object> uncaught = await uncaughtOf(() async {
        f = _FakeAuthClient(
          _SyncAuth('a'),
          openDatabase: failingOpener(
            opening,
            const Duration(milliseconds: 50),
          ),
        );
        await opening.future;
        f.auth.show('b');
        await f.client.initialized.then<void>((_) {}, onError: (Object _) {});
        f.auth.show('c');
        await pump();
        try {
          await f.write('x/doc');
        } on Object catch (error) {
          writeError = error;
        }
        // In this zone: the error of the initialization does not cross into another error zone.
        await f.client.shutdown();
      });
      expect(uncaught, isEmpty);
      expect(writeError, isA<FirestoreException>());
    });

    test('what a listener of onChange throws goes to its zone, and the other '
        'listeners and the later events are not affected', () async {
      final _SyncAuth auth = _SyncAuth('a');
      final FirebaseAuthCredentialsProvider credentials =
          FirebaseAuthCredentialsProvider(auth);
      final List<String?> seen = <String?>[];
      final List<Object> uncaught = <Object>[];
      late StreamSubscription<firestore.User> throwing;
      runZonedGuarded(() {
        throwing = credentials.onChange.listen(
          (firestore.User user) => throw StateError('listener ${user.uid}'),
        );
      }, (Object error, StackTrace _) => uncaught.add(error));
      final StreamSubscription<firestore.User> other = credentials.onChange
          .listen((firestore.User user) => seen.add(user.uid));
      await pump();
      auth.show('b');
      // Inside the event.
      expect(seen, <String?>['a', 'b']);
      auth.show('c');
      expect(seen, <String?>['a', 'b', 'c']);
      expect(uncaught, hasLength(3));
      await throwing.cancel();
      await other.cancel();
    });

    test('a listener of onChange that causes another publication: it is '
        'delivered after the current one, in order', () async {
      final _SyncAuth auth = _SyncAuth('a');
      final FirebaseAuthCredentialsProvider credentials =
          FirebaseAuthCredentialsProvider(auth);
      final List<String?> first = <String?>[];
      final List<String?> second = <String?>[];
      Future<String?>? token;
      final StreamSubscription<firestore.User>
      one = credentials.onChange.listen((firestore.User user) {
        first.add(user.uid);
        if (user.uid == 'b') {
          // The provider shows a user it does not announce, and a request asks for a token: the provider's
          // user is published from inside this event.
          auth.uid = 'c';
          token = credentials.token..ignore();
        }
      });
      final StreamSubscription<firestore.User> two = credentials.onChange
          .listen((firestore.User user) => second.add(user.uid));
      await pump();
      auth.show('b');
      expect(first, <String?>['a', 'b', 'c']);
      expect(second, <String?>['a', 'b', 'c']);
      await expectLater(token, throwsA(isA<CredentialsUserChangedException>()));
      await one.cancel();
      await two.cancel();
    });
  });
  group('user changes are applied in the order they were announced', () {
    test('one while the client initializes, one from a callback of the '
        'initialization', () async {
      final _HeldFakeAuthClient h = _HeldFakeAuthClient(_SyncAuth('a'));
      await pump();
      h.auth.show('b');
      unawaited(h.client.initialized.then((_) => h.auth.show('c')));
      h.release();
      await h.client.initialized;
      await _drained(h.client);
      expect(h.engineUser, 'c');
      await h.write('x/doc').timeout(_patience);
      expect(h.transport.senders('write x/doc'), <String>['c']);
      expect(h.engineUser, 'c');
    });

    test('one while the client initializes, one right after the app waited '
        'for the initialization', () async {
      final _HeldFakeAuthClient h = _HeldFakeAuthClient(_SyncAuth('a'));
      await pump();
      h.auth.show('b');
      h.release();
      await h.client.initialized;
      h.auth.show('c');
      await _drained(h.client);
      expect(h.engineUser, 'c');
    });

    test('the same when the app waited through two more asynchronous '
        'functions', () async {
      final _HeldFakeAuthClient h = _HeldFakeAuthClient(_SyncAuth('a'));
      await pump();
      h.auth.show('b');
      h.release();
      Future<void> ready() async {
        await h.client.initialized;
      }

      Future<void> readyToo() async {
        await ready();
      }

      await readyToo();
      h.auth.show('c');
      await _drained(h.client);
      expect(h.engineUser, 'c');
    });

    test('a write of the second user, queued while the client initializes, '
        'is not sent as the third', () async {
      final _HeldFakeAuthClient h = _HeldFakeAuthClient(_SyncAuth('a'));
      await pump();
      h.auth.show('b');
      final Future<void> ofB = h.write('of/b')..ignore();
      h.release();
      await h.client.initialized;
      h.auth.show('c');
      // Acknowledged for the third user: what its queue held before it went out first.
      await h.write('of/c').timeout(_patience);
      expect(h.engineUser, 'c');
      expect(h.transport.senders('write of/c'), <String>['c']);
      expect(h.transport.senders('write of/b'), everyElement('b'));

      h.auth.show('b');
      await ofB.timeout(_patience);
      expect(h.transport.senders('write of/b'), contains('b'));
      expect(h.transport.senders('write of/b'), everyElement('b'));
    });

    test('FirebaseAuth: a session that arrives while the client initializes '
        'behind a slow task, then a sign-in', () async {
      final _Rig r = _Rig()..install();
      final _HeldClient held = _HeldClient(r);
      await pump();
      // A bundle whose bytes arrive slowly, requested at the start.
      final StreamController<List<int>> bundle = StreamController<List<int>>();
      held.client
          .loadBundle(bundle.stream, LoadBundleTaskInternal.create())
          .ignore();
      await r.signInA();
      held.release();
      await held.client.initialized;
      // Turns of the event loop later, while the bundle is still loading.
      await Future<void>.delayed(_latency * 3);
      await r.change(_Change.aToB);
      final String second = r.current;
      await Future<void>.delayed(_latency * 3);
      // The bundle ends (and fails: it is empty).
      await bundle.close();
      await _drained(held.client);
      expect(held.client.syncEngine.currentUser.uid, second);
      await held.write('x/doc').timeout(_patience);
      expect(r.transport.senders('write x/doc'), <String>[second]);
    });

    // Fixed seeds: a failure names its seed and its steps.
    for (int seed = 1; seed <= 60; seed++) {
      test('init, operations and user changes interleaved, seed $seed', () {
        return _interleaved(seed);
      });
      test('the same from the step that created the client, before the '
          'first user was delivered, seed $seed', () {
        return _interleaved(seed, beforeFirstDelivery: true);
      });
    }

    test('a listener in a zone whose error handler throws: the users still to '
        'publish are published', () async {
      final _SyncAuth auth = _SyncAuth('a');
      final FirebaseAuthCredentialsProvider credentials =
          FirebaseAuthCredentialsProvider(auth);
      // What the throwing handler throws is reported to the zone around its own.
      final List<Object> reported = <Object>[];
      final List<String?> seen = <String?>[];
      // First: it causes the publication of another user from inside the event.
      final StreamSubscription<firestore.User> causing = credentials.onChange
          .listen((firestore.User user) {
            seen.add(user.uid);
            if (user.uid == 'b') {
              auth.uid = 'c';
              credentials.token.ignore();
            }
          });
      late StreamSubscription<firestore.User> throwing;
      runZonedGuarded(
        () => runZoned(
          () {
            throwing = credentials.onChange.listen((firestore.User user) {
              if (user.uid == 'b') {
                throw StateError('listener ${user.uid}');
              }
            });
          },
          zoneSpecification: ZoneSpecification(
            handleUncaughtError:
                (
                  Zone self,
                  ZoneDelegate parent,
                  Zone zone,
                  Object error,
                  StackTrace stackTrace,
                ) => throw StateError('handler'),
          ),
        ),
        (Object error, StackTrace _) => reported.add(error),
      );
      await pump();
      seen.clear();
      auth.show('b');
      expect(seen, <String?>['b', 'c']);
      expect(reported, hasLength(1));
      expect('${reported.single}', contains('handler'));
      expect(credentials.getUser().uid, 'c');
      await causing.cancel();
      await throwing.cancel();
    });
  });

  _userChangeWaitsForCacheTests();
  _userChangeBeforeFirstDeliveryTests();
}
