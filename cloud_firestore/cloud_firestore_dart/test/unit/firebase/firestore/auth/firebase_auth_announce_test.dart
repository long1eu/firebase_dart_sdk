// The real FirebaseAuth of firebase_auth_providers_dart behind the real FirebaseAuthCredentialsProvider,
// FirestoreClient, sync engine, remote store and datastore, over a transport that records the token each stream
// takes: what Firestore sends while the storage of FirebaseAuth is slow or fails (design note "FirebaseAuth shows
// only what it has announced", F1 to F3, from its Firestore probe).
//
// What these tests protect: FirebaseAuth announces a change of user in the step that shows it, before its storage
// is entered. Firestore switches its user (and its mutation queue) only on an event, and takes the token of
// whoever FirebaseAuth shows when a stream starts. When the event comes after the storage call instead, a stream
// that starts while the storage works takes the new user's token for the old user's queue and listeners. Every
// test asserts the event while the storage call is still held (or after it failed); each fails when an announce
// moves back behind its storage call.
import 'dart:async';

import 'package:cloud_firestore_dart/src/firebase/firestore/auth/firebase_auth_credentials_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/auth/user.dart'
    as firestore;
import 'package:cloud_firestore_dart/src/firebase/firestore/core/database_info.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/event_manager.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/firestore_client.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/firestore_settings.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/database_id.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/channel_options_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/datastore.dart'
    show Datastore;
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/firestore_transport.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/timer_task.dart';
import 'package:cloud_firestore_dart/src/proto/index.dart' as proto;
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:grpc/grpc.dart' as grpc;
import 'package:protobuf/protobuf.dart';
import 'package:protobuf/well_known_types/google/protobuf/timestamp.pb.dart';
import 'package:rxdart/rxdart.dart';
import 'package:test/test.dart';

import '../../../../../../../firebase_auth/firebase_auth_providers_dart/test/fakes.dart'
    show pump;
import '../../../../../../../firebase_auth/firebase_auth_providers_dart/test/harness.dart';
import '../../../../util/test_util.dart';

/// The label of a request without a token, and of a state with nobody signed in.
const String _nobody = '<nobody>';

/// A storage whose writes (and deletes) wait for [gate] while it is set, and throw while [failWrites] is set.
class _GatedStorage extends AuthStorage {
  final Map<String, String> values = <String, String>{};
  Completer<void>? gate;
  bool failWrites = false;

  @override
  FutureOr<String?> read(String key) => values[key];

  @override
  Future<void> write(String key, String? value) async {
    await gate?.future;
    if (failWrites) {
      throw StateError('keyring locked');
    }
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }

  void open() {
    gate?.complete();
    gate = null;
  }
}

String _subOf(String? authorization) {
  if (authorization == null) {
    return _nobody;
  }
  final String token = authorization.startsWith('Bearer ')
      ? authorization.substring(7)
      : authorization;
  return IdTokenResult(token).claims['sub'] as String? ?? '<no sub>';
}

/// One stream the transport started: the user whose token it took, and what the test's view of the state was at
/// that moment.
class _Call {
  _Call(this.rpc);

  final String rpc;

  /// The `sub` of the token the stream took, or [_nobody].
  String who = '<pending>';

  /// The uid of the last event of `onTokenChanged` when the stream took its token.
  String? announcedAtTake;

  /// The user Firestore had switched to (`onChange` of the credentials provider) when the stream took its token.
  String? firestoreAtTake;

  final List<String> sent = <String>[];

  bool get writes => sent.any((String s) => s.startsWith('write '));

  @override
  String toString() =>
      '$rpc as $who (announced $announcedAtTake, firestore $firestoreAtTake) '
      'sent=$sent';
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

class _RecordingTransport implements FirestoreTransport {
  _RecordingTransport(this.options, this.rig);

  final ChannelOptionsProvider options;
  final _Rig rig;
  final List<_Call> calls = <_Call>[];

  @override
  ResponseStream<Res>
  startCall<Req extends GeneratedMessage, Res extends GeneratedMessage>(
    FirestoreRpc<Req, Res> rpc,
    Stream<Req> requests, {
    grpc.CallOptions? options,
  }) {
    final _Call call = _Call(rpc.name);
    calls.add(call);
    final StreamController<Res> out = StreamController<Res>();
    StreamSubscription<Req>? subscription;
    unawaited(() async {
      final Map<String, String> metadata = <String, String>{};
      final grpc.CallOptions merged = this.options.callOptions.mergedWith(
        options,
      );
      try {
        for (final grpc.MetadataProvider provider in merged.metadataProviders) {
          await provider(metadata, 'https://firestore.googleapis.com/');
        }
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
      call
        ..who = _subOf(authorization)
        ..announcedAtTake = rig.announced.last
        ..firestoreAtTake = rig.firestoreUsers.last;
      subscription = requests.listen((Req request) {
        if (request is proto.WriteRequest) {
          if (request.writes.isEmpty) {
            call.sent.add('handshake');
            out.add((proto.WriteResponse()..streamToken = <int>[1]) as Res);
          } else {
            call.sent.addAll(<String>[
              for (final proto.Write w in request.writes)
                'write ${w.update.name.split('/documents/').last}',
            ]);
            final Timestamp time = Timestamp.fromDateTime(DateTime.utc(2026));
            out.add(
              (proto.WriteResponse()
                    ..streamToken = <int>[2]
                    ..commitTime = time
                    ..writeResults.addAll(<proto.WriteResult>[
                      for (final proto.Write _ in request.writes)
                        proto.WriteResult()..updateTime = time,
                    ]))
                  as Res,
            );
          }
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
}

Future<void> _until(bool Function() ok, String what) async {
  final Stopwatch watch = Stopwatch()..start();
  while (!ok()) {
    if (watch.elapsed > const Duration(seconds: 5)) {
      fail('timed out: $what');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

class _Rig {
  late final FakeBackend backend;
  late final _GatedStorage storage;
  late final FirebaseAuth auth;
  late final FirestoreClient client;
  late _RecordingTransport transport;

  /// The uid in each event of `onTokenChanged` ([_nobody] for nobody), after the state at the start.
  final List<String> announced = <String>[];

  /// The users Firestore switched to, starting with its first.
  final List<String> firestoreUsers = <String>[];

  /// The events after the start.
  List<String> get events => announced.sublist(1);

  Future<void> start({required bool signInA}) async {
    backend = FakeBackend();
    storage = _GatedStorage();
    auth = backend.create(storage: storage);
    addTearDown(auth.dispose);
    // Before the dispose: the lane of the storage key is shared by the process, and a write held there would
    // hold the tests that follow.
    addTearDown(storage.open);
    if (signInA) {
      await auth.signInAnonymously();
    }
    announced.add(auth.uid ?? _nobody);
    // Before Firestore's own listener, so that a stream started by Firestore's reaction finds the event here.
    final StreamSubscription<AuthTokenChange> subscription = auth.onTokenChanged
        .listen((AuthTokenChange _) => announced.add(auth.uid ?? _nobody));
    addTearDown(subscription.cancel);
    Datastore.transportOverride =
        (DatabaseInfo info, ChannelOptionsProvider options) =>
            transport = _RecordingTransport(options, this);
    addTearDown(() => Datastore.transportOverride = null);
    final FirebaseAuthCredentialsProvider credentials =
        FirebaseAuthCredentialsProvider(auth);
    credentials.onChange.listen(
      (firestore.User user) => firestoreUsers.add(user.uid ?? _nobody),
    );
    client = await FirestoreClient.initialize(
      DatabaseInfo(
        DatabaseId.forProject('demo-announce'),
        'announce',
        'firestore.googleapis.com',
        sslEnabled: true,
      ),
      Settings(persistenceEnabled: false),
      credentials,
      null,
      BehaviorSubject<bool>.seeded(true),
      TaskScheduler(''),
    );
    addTearDown(client.shutdown);
    await pump();
  }

  Future<void> write(String path, String owner) => client.write(
    <dynamic>[
      setMutation(path, <String, Object?>{'owner': owner}),
    ].cast(),
  );

  /// Who wrote each document, in the order the transport got them.
  List<String> get writes => <String>[
    for (final _Call c in transport.calls)
      for (final String s in c.sent)
        if (s.startsWith('write ')) '${c.who}: $s',
  ];

  /// Every stream took the token of the user that was announced last and that Firestore had switched to.
  void expectEveryTokenAnnounced() {
    expect(transport.calls, isNotEmpty);
    for (final _Call c in transport.calls) {
      expect(c.who, c.announcedAtTake, reason: 'announced, $c');
      expect(c.who, c.firestoreAtTake, reason: 'Firestore\'s user, $c');
    }
  }
}

void main() {
  test(
    'F1: a sign-in of B whose storage write is slow is announced before the '
    'write; a write and a listen issued then are B\'s and go out as B; A put '
    'back is announced before its write, and Firestore restarts as A',
    () async {
      final _Rig r = _Rig();
      await r.start(signInA: true);
      final User userA = r.auth.currentUser!;

      r.storage.gate = Completer<void>();
      final Future<Object?> signInB = r.auth
          .signInWithEmailAndPassword(email: 'b@example.com', password: 'x')
          .then<Object?>((UserCredential c) => 'ok', onError: (Object e) => e);
      await pump();
      await pump();
      final String uidB = r.auth.uid!;
      expect(uidB, isNot(userA.uid));
      // Breaks if the event of B waits for the storage write: Firestore would stay on A's queue while
      // FirebaseAuth hands out B's token.
      expect(r.events, <String>[uidB]);
      expect(r.firestoreUsers.last, uidB);

      final Future<void> write = r.write('private/doc', uidB);
      await r.client.listen(query('private'), ListenOptions());
      await _until(() => r.writes.isNotEmpty, 'the write goes out');
      await write;
      expect(r.writes, <String>['$uidB: write private/doc']);

      final Future<Object?> back = r.auth
          .updateCurrentUser(userA)
          .then<Object?>((_) => 'ok', onError: (Object e) => e);
      await pump();
      await pump();
      expect(r.events, <String>[uidB, userA.uid]);
      await _until(
        () => r.transport.calls.any(
          (_Call c) => c.rpc == 'Listen' && c.who == userA.uid,
        ),
        'the listen restarts as A',
      );

      r.storage.open();
      expect(await signInB, isA<FirebaseAuthException>());
      expect(await back, 'ok');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(r.auth.uid, userA.uid);
      expect(r.events, <String>[uidB, userA.uid]);
      expect(r.firestoreUsers, <String>[userA.uid, uidB, userA.uid]);
      expect(r.writes, <String>['$uidB: write private/doc']);
      r.expectEveryTokenAnnounced();
    },
  );

  test('F2: a sign-in of B whose storage write fails is announced before the '
      'error is thrown; Firestore switches to B and every request from then '
      'on is B\'s', () async {
    final _Rig r = _Rig();
    await r.start(signInA: false);
    r.storage.failWrites = true;
    final Object? signInB = await r.auth
        .signInWithEmailAndPassword(email: 'b@example.com', password: 'x')
        .then<Object?>((UserCredential c) => 'ok', onError: (Object e) => e);
    r.storage.failWrites = false;
    final String uidB = r.auth.uid!;
    expect(signInB, isA<FirebaseAuthSessionNotSavedException>());
    // Breaks if the event of B comes after the write: it would never come, and Firestore would send B's token
    // for the queue and listeners of nobody.
    expect(r.events, <String>[uidB]);
    expect(r.firestoreUsers, <String>[_nobody, uidB]);

    final Future<void> write = r.write('public/doc', uidB);
    await r.client.listen(query('private'), ListenOptions());
    await write;
    await _until(
      () => r.transport.calls.any((_Call c) => c.rpc == 'Listen'),
      'the listen goes out',
    );
    expect(r.writes, <String>['$uidB: write public/doc']);
    expect(
      <String>[for (final _Call c in r.transport.calls) c.who],
      <String>[for (final _Call _ in r.transport.calls) uidB],
    );
    r.expectEveryTokenAnnounced();
  });

  test('F3: a sign-out whose delete is slow is announced before the delete; '
      'Firestore switches to nobody, and a write issued then goes out '
      'without a token', () async {
    final _Rig r = _Rig();
    await r.start(signInA: true);
    r.storage.gate = Completer<void>();
    final Future<void> out = r.auth.signOut();
    await pump();
    await pump();
    expect(r.auth.uid, isNull);
    // Breaks if the event of the sign-out waits for the delete.
    expect(r.events, <String>[_nobody]);
    expect(r.firestoreUsers.last, _nobody);

    final Future<void> write = r.write('public/doc', _nobody);
    await _until(() => r.writes.isNotEmpty, 'the write goes out');
    await write;
    expect(r.writes, <String>['$_nobody: write public/doc']);

    r.storage.open();
    await out;
    expect(r.storage.values, isEmpty);
    expect(r.events, <String>[_nobody]);
    r.expectEveryTokenAnnounced();
  });

  test('a write queued as A before B is installed stays in A\'s queue: it '
      'never goes out with B\'s token, and goes out as A when A is back', () async {
    final _Rig r = _Rig();
    await r.start(signInA: true);
    final User userA = r.auth.currentUser!;

    // Queued as A: the network is off, so the write waits in A's mutation queue.
    await r.client.disableNetwork();
    bool written = false;
    final Future<void> writeOfA = r
        .write('private/doc-of-a', userA.uid)
        .then((_) => written = true);
    await pump();

    // B is installed while its storage write is held, and the network comes back meanwhile.
    r.storage.gate = Completer<void>();
    final Future<Object?> signInB = r.auth
        .signInWithEmailAndPassword(email: 'b@example.com', password: 'x')
        .then<Object?>((UserCredential c) => 'ok', onError: (Object e) => e);
    await pump();
    await pump();
    final String uidB = r.auth.uid!;
    await r.client.enableNetwork();
    await r.client.listen(query('private'), ListenOptions());
    await _until(
      () => r.transport.calls.any((_Call c) => c.rpc == 'Listen'),
      'the listen goes out',
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    // Breaks if the event of B waits for the storage write: Firestore, still on A, would send A's queued write
    // with the token FirebaseAuth hands out, B's.
    expect(r.writes, isEmpty);
    expect(written, isFalse);
    expect(r.events, <String>[uidB]);

    // A is back: A's queue is sent, as A.
    final Future<Object?> back = r.auth
        .updateCurrentUser(userA)
        .then<Object?>((_) => 'ok', onError: (Object e) => e);
    await _until(() => r.writes.isNotEmpty, 'A\'s write goes out');
    await writeOfA;
    expect(r.writes, <String>['${userA.uid}: write private/doc-of-a']);

    r.storage.open();
    expect(await signInB, isA<FirebaseAuthException>());
    expect(await back, 'ok');
    expect(r.events, <String>[uidB, userA.uid]);
    expect(r.writes, <String>['${userA.uid}: write private/doc-of-a']);
    r.expectEveryTokenAnnounced();
  });
}
