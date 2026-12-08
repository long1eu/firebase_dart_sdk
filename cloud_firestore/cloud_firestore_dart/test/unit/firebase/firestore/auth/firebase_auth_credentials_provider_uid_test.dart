// The second line of FirebaseAuthCredentialsProvider against an auth provider that shows a new user before it
// announces it, or never announces it (design note "FirebaseAuth shows only what it has announced", 2026-12-08, F1
// and F2): the provider's uid is compared with the user last published on onChange around every token fetch.
import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore_dart/src/firebase/firestore/auth/credentials_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/auth/firebase_auth_credentials_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/auth/user.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/database_info.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/event_manager.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/firestore_client.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/firestore_settings.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/database_id.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/channel_options_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/datastore.dart'
    show Datastore;
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/firestore_transport.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/firestore_call_credentials.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/timer_task.dart';
import 'package:cloud_firestore_dart/src/proto/index.dart' as proto;
import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:grpc/grpc.dart' as grpc;
import 'package:grpc/grpc.dart' show CallOptions, GrpcError, MetadataProvider;
import 'package:protobuf/protobuf.dart';
import 'package:protobuf/well_known_types/google/protobuf/timestamp.pb.dart';
import 'package:rxdart/rxdart.dart';
import 'package:test/test.dart';

import '../../../../util/test_util.dart';

/// A token whose `sub` claim is [uid].
String tokenOf(String uid) {
  String enc(Object o) =>
      base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
  return '${enc(<String, String>{'alg': 'none'})}.'
      '${enc(<String, String>{'sub': uid})}.sig';
}

/// An auth provider under the test's control. [uid] is what it shows; it announces only when the test calls
/// [announce]. A fetch runs [duringFetch] and answers with the token of the user shown when it returns (as
/// FirebaseAuth does).
class SwitchingAuth extends AuthTokenProvider {
  SwitchingAuth(this.uid);

  final StreamController<AuthTokenChange> changes =
      StreamController<AuthTokenChange>.broadcast();

  @override
  String? uid;

  /// Runs inside every fetch, before the answer.
  void Function()? duringFetch;

  /// When set, fetches never answer.
  bool hang = false;

  int fetches = 0;

  void announce() =>
      changes.add(AuthTokenChange(uid == null ? '' : tokenOf(uid!)));

  @override
  Future<IdTokenResult> getAccessToken({required bool forceRefresh}) async {
    fetches++;
    duringFetch?.call();
    // An event added in [duringFetch] reaches its listeners before the answer.
    await Future<void>.delayed(Duration.zero);
    if (hang) {
      await Completer<void>().future;
    }
    final String? shown = uid;
    if (shown == null) {
      throw const FirebaseNoSignedInUserException();
    }
    return IdTokenResult(tokenOf(shown));
  }

  @override
  Stream<AuthTokenChange> get onTokenChanged => changes.stream;
}

/// A provider that names no user (a service account): uid is always null and every fetch gives a new token.
/// Answers with the token of the user shown when the fetch started, and shows A again when it answers (review probe
/// P8): only the comparison before the fetch sees B.
class AtStartAuth extends AuthTokenProvider {
  @override
  String? uid = 'a';

  @override
  Future<IdTokenResult> getAccessToken({required bool forceRefresh}) async {
    final String at = uid!;
    await Future<void>.delayed(Duration.zero);
    uid = 'a';
    return IdTokenResult(tokenOf(at));
  }

  @override
  Stream<AuthTokenChange> get onTokenChanged =>
      const Stream<AuthTokenChange>.empty();
}

/// A provider whose `uid` getter throws while [throwOnUid] is set; fetches never answer.
class ThrowingUidAuth extends AuthTokenProvider {
  String? shown = 'a';
  bool throwOnUid = false;

  @override
  String? get uid => throwOnUid ? throw StateError('uid failed') : shown;

  @override
  Future<IdTokenResult> getAccessToken({required bool forceRefresh}) =>
      Completer<IdTokenResult>().future;

  @override
  Stream<AuthTokenChange> get onTokenChanged =>
      const Stream<AuthTokenChange>.empty();
}

class OpaqueAuth extends AuthTokenProvider {
  int fetches = 0;

  @override
  String? get uid => null;

  @override
  Future<IdTokenResult> getAccessToken({required bool forceRefresh}) async {
    await Future<void>.delayed(Duration.zero);
    return IdTokenResult('opaque-${++fetches}');
  }

  @override
  Stream<AuthTokenChange> get onTokenChanged =>
      const Stream<AuthTokenChange>.empty();
}

/// A provider whose user changes in every fetch, never announced.
class SpinningAuth extends AuthTokenProvider {
  int fetches = 0;

  @override
  String? uid = 'u0';

  @override
  Future<IdTokenResult> getAccessToken({required bool forceRefresh}) async {
    fetches++;
    await Future<void>.value();
    uid = 'u$fetches';
    return IdTokenResult(tokenOf(uid!));
  }

  @override
  Stream<AuthTokenChange> get onTokenChanged =>
      const Stream<AuthTokenChange>.empty();
}

Future<void> flush() async {
  for (int i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  group('the token getter', () {
    test('F1: a user shown before it is announced gets no token for a request '
        'of the earlier user, and is published', () async {
      final SwitchingAuth auth = SwitchingAuth('a');
      final FirebaseAuthCredentialsProvider provider =
          FirebaseAuthCredentialsProvider(auth);
      final List<User> users = <User>[];
      provider.onChange.listen(users.add);
      await flush();

      auth.uid = 'b';
      await expectLater(
        provider.token,
        throwsA(isA<CredentialsUserChangedException>()),
      );
      await flush();
      expect(users, <User>[const User('a'), const User('b')]);

      // The next request is one of B's and gets B's token.
      expect(await provider.token, tokenOf('b'));
    });

    test('F1: a user that appears during the fetch: the fetched token is not '
        'given to the request of the earlier user', () async {
      final SwitchingAuth auth = SwitchingAuth('a');
      final FirebaseAuthCredentialsProvider provider =
          FirebaseAuthCredentialsProvider(auth);
      final List<User> users = <User>[];
      provider.onChange.listen(users.add);
      await flush();

      auth.duringFetch = () {
        auth.duringFetch = null;
        auth.uid = 'b';
      };
      await expectLater(
        provider.token,
        throwsA(isA<CredentialsUserChangedException>()),
      );
      await flush();
      expect(users, <User>[const User('a'), const User('b')]);
      expect(await provider.token, tokenOf('b'));
    });

    test('F2: nobody published, a user shown and never announced: no token for '
        'the request of nobody, the user is published', () async {
      final SwitchingAuth auth = SwitchingAuth(null);
      final FirebaseAuthCredentialsProvider provider =
          FirebaseAuthCredentialsProvider(auth);
      final List<User> users = <User>[];
      provider.onChange.listen(users.add);
      await flush();

      auth.uid = 'b';
      await expectLater(
        provider.token,
        throwsA(isA<CredentialsUserChangedException>()),
      );
      await flush();
      expect(users, <User>[User.unauthenticated, const User('b')]);
      expect(await provider.token, tokenOf('b'));
    });

    test('a sign-out shown and not announced fails the request and is '
        'published', () async {
      final SwitchingAuth auth = SwitchingAuth('a');
      final FirebaseAuthCredentialsProvider provider =
          FirebaseAuthCredentialsProvider(auth);
      final List<User> users = <User>[];
      provider.onChange.listen(users.add);
      await flush();

      auth.duringFetch = () {
        auth.duringFetch = null;
        auth.uid = null;
      };
      await expectLater(
        provider.token,
        throwsA(isA<CredentialsUserChangedException>()),
      );
      await flush();
      expect(users, <User>[const User('a'), User.unauthenticated]);
    });

    test('a user change announced during the fetch fails the request of the '
        'earlier user instead of giving it the new token', () async {
      final SwitchingAuth auth = SwitchingAuth('a');
      final FirebaseAuthCredentialsProvider provider =
          FirebaseAuthCredentialsProvider(auth);
      final List<User> users = <User>[];
      provider.onChange.listen(users.add);
      await flush();

      auth.duringFetch = () {
        auth.duringFetch = null;
        auth.uid = 'b';
        auth.announce();
      };
      await expectLater(
        provider.token,
        throwsA(isA<CredentialsUserChangedException>()),
      );
      await flush();
      // Published once, by the provider's own event.
      expect(users, <User>[const User('a'), const User('b')]);
    });

    test('a refresh of the same user during the fetch is fetched again, as '
        'upstream', () async {
      final SwitchingAuth auth = SwitchingAuth('a');
      final FirebaseAuthCredentialsProvider provider =
          FirebaseAuthCredentialsProvider(auth);
      auth.duringFetch = () {
        auth.duringFetch = null;
        auth.announce();
      };

      expect(await provider.token, tokenOf('a'));
      expect(auth.fetches, 2);
    });

    test('a provider that names no user is never compared: its tokens are '
        'given as today', () async {
      final OpaqueAuth auth = OpaqueAuth();
      final FirebaseAuthCredentialsProvider provider =
          FirebaseAuthCredentialsProvider(auth);
      final List<User> users = <User>[];
      provider.onChange.listen(users.add);

      expect(await provider.token, 'opaque-1');
      expect(await provider.token, 'opaque-2');
      await flush();
      expect(users, <User>[User.unauthenticated]);
      expect(auth.fetches, 2);
    });

    test('a fetch that does not answer fails after the timeout', () {
      fakeAsync((FakeAsync async) {
        final SwitchingAuth auth = SwitchingAuth('a')..hang = true;
        final FirebaseAuthCredentialsProvider provider =
            FirebaseAuthCredentialsProvider(
              auth,
              tokenTimeout: const Duration(seconds: 30),
            );
        Object? error;
        unawaited(
          provider.token.then((_) {}, onError: (Object e) => error = e),
        );
        async.elapse(const Duration(seconds: 29));
        expect(error, isNull);
        async.elapse(const Duration(seconds: 2));
        expect(error, isA<TimeoutException>());
      });
    });

    test('a provider whose user changes in every fetch cannot spin: the first '
        'change is published at once, later ones after a growing delay, with '
        'one warning', () {
      final List<String> printed = <String>[];
      runZoned(
        () => fakeAsync((FakeAsync async) {
          final SpinningAuth auth = SpinningAuth();
          final FirebaseAuthCredentialsProvider provider =
              FirebaseAuthCredentialsProvider(auth);
          final List<User> users = <User>[];
          provider.onChange.listen(users.add);
          async.flushMicrotasks();

          // A client that asks again as soon as a request failed (as after the switch of user).
          int requests = 0;
          int tokens = 0;
          Future<void> client() async {
            while (requests < 1000) {
              requests++;
              try {
                await provider.token;
                tokens++;
              } on CredentialsUserChangedException {
                // asked again
              }
            }
          }

          unawaited(client());
          async.flushMicrotasks();
          // The first change was published at once.
          expect(users, <User>[const User('u0'), const User('u1')]);

          async.elapse(const Duration(seconds: 10));
          // 1 + 1.5 + 2.25 + 3.375 seconds: four more within ten seconds.
          expect(users.length, 6, reason: '$users');
          expect(requests, lessThan(10));
          expect(tokens, 0);
          expect(
            printed.where((String line) => line.startsWith('W:')),
            hasLength(1),
          );
        }),
        zoneSpecification: ZoneSpecification(
          print: (_, _, _, String line) => printed.add(line),
        ),
      );
    });
  });

  group('the checks and the mapping', () {
    test('B shown when the fetch starts and A again when it answers, with the '
        'token of B: the check before the fetch gives no token', () async {
      final AtStartAuth auth = AtStartAuth();
      final FirebaseAuthCredentialsProvider provider =
          FirebaseAuthCredentialsProvider(auth);
      auth.uid = 'b';
      Object? outcome;
      try {
        outcome = subOf(await provider.token);
      } on Object catch (e) {
        outcome = e;
      }
      expect(outcome, isA<CredentialsUserChangedException>());
    });

    test('a request that meets a change of user fails with unavailable, not '
        'unauthenticated', () async {
      final SwitchingAuth auth = SwitchingAuth('a');
      final FirebaseAuthCredentialsProvider provider =
          FirebaseAuthCredentialsProvider(auth);
      auth.duringFetch = () {
        auth.duringFetch = null;
        auth.uid = 'b';
        auth.announce();
      };
      final Map<String, String> metadata = <String, String>{};
      Object? error;
      try {
        await FirestoreCallCredentials(
          provider,
        ).getRequestMetadata(metadata, '');
      } on Object catch (e) {
        error = e;
      }
      expect(error, isA<GrpcError>());
      expect((error! as GrpcError).code, grpc.StatusCode.unavailable);
      expect(metadata, isEmpty);
    });

    test('a fetch that times out fails with unavailable, not unauthenticated '
        '(which would force a refresh)', () {
      fakeAsync((FakeAsync async) {
        final SwitchingAuth auth = SwitchingAuth('a')..hang = true;
        final FirebaseAuthCredentialsProvider provider =
            FirebaseAuthCredentialsProvider(auth);
        final FirestoreCallCredentials credentials = FirestoreCallCredentials(
          provider,
        );
        Object? error;
        unawaited(
          credentials
              .getRequestMetadata(<String, String>{}, '')
              .then((_) {}, onError: (Object e) => error = e),
        );
        async.elapse(const Duration(seconds: 31));
        expect(error, isA<GrpcError>());
        expect((error! as GrpcError).code, grpc.StatusCode.unavailable);
      });
    });

    test('the last listener leaving drops a delayed publication: no timer is '
        'left and the waiting request fails at once', () {
      fakeAsync((FakeAsync async) {
        final SwitchingAuth auth = SwitchingAuth('a');
        final FirebaseAuthCredentialsProvider provider =
            FirebaseAuthCredentialsProvider(auth);
        final List<User> users = <User>[];
        final StreamSubscription<User> sub = provider.onChange.listen(
          users.add,
        );
        async.flushMicrotasks();

        // The first unannounced user is published at once, the second waits.
        auth.uid = 'b';
        unawaited(provider.token.then((_) {}, onError: (Object _) {}));
        async.flushMicrotasks();
        auth.uid = 'c';
        Object? outcome;
        unawaited(
          provider.token.then((_) {}, onError: (Object e) => outcome = e),
        );
        async.flushMicrotasks();
        expect(outcome, isNull);
        expect(async.pendingTimers, isNotEmpty);

        unawaited(sub.cancel());
        async.flushMicrotasks();
        expect(async.pendingTimers, isEmpty);
        expect(outcome, isA<CredentialsUserChangedException>());
        expect(users, <User>[const User('a'), const User('b')]);
      });
    });
  });

  group('the delayed publication', () {
    test('a uid that throws when the delayed publication runs: the waiting '
        'request still fails, it does not hang', () {
      final List<String> printed = <String>[];
      runZoned(
        () => fakeAsync((FakeAsync async) {
          final ThrowingUidAuth auth = ThrowingUidAuth();
          final FirebaseAuthCredentialsProvider provider =
              FirebaseAuthCredentialsProvider(auth);
          provider.onChange.listen((_) {});
          async.flushMicrotasks();

          // The first unannounced user is published at once, the second waits.
          auth.shown = 'b';
          unawaited(provider.token.then((_) {}, onError: (Object _) {}));
          async.flushMicrotasks();
          auth.shown = 'c';
          Object? outcome;
          unawaited(
            provider.token.then((_) {}, onError: (Object e) => outcome = e),
          );
          async.flushMicrotasks();
          expect(outcome, isNull);

          auth.throwOnUid = true;
          async.elapse(const Duration(seconds: 2));
          auth.throwOnUid = false;
          expect(outcome, isA<CredentialsUserChangedException>());
          expect(async.pendingTimers, isEmpty);
        }),
        zoneSpecification: ZoneSpecification(
          print: (_, _, _, String line) => printed.add(line),
        ),
      );
      expect(
        printed.where((String l) => l.contains('StateError')),
        hasLength(1),
      );
    });

    test('the listener leaves and nobody comes back: the dropped publication '
        'does not block later requests (re-check probe R1)', () {
      fakeAsync((FakeAsync async) {
        final SwitchingAuth auth = SwitchingAuth('a');
        final FirebaseAuthCredentialsProvider provider =
            FirebaseAuthCredentialsProvider(auth);
        final List<String> outcomes = <String>[];
        void ask(String label) => unawaited(
          provider.token.then(
            (String? t) => outcomes.add('$label: token of ${subOf(t)}'),
            onError: (Object e) => outcomes.add('$label: ${e.runtimeType}'),
          ),
        );
        final StreamSubscription<User> sub = provider.onChange.listen((_) {});
        async.flushMicrotasks();
        auth.uid = 'u1';
        ask('first');
        async.elapse(const Duration(milliseconds: 10));
        auth.uid = 'u2';
        ask('waiting');
        async.elapse(const Duration(milliseconds: 10));
        expect(outcomes, <String>['first: CredentialsUserChangedException']);

        unawaited(sub.cancel());
        async.flushMicrotasks();
        expect(outcomes.last, 'waiting: CredentialsUserChangedException');
        ask('later 1');
        async.elapse(const Duration(seconds: 5));
        ask('later 2');
        async.elapse(const Duration(minutes: 5));
        // The second request starts a new delayed publication of u2; the third gets the token of u2.
        expect(outcomes.where((String o) => o.contains('token of')), <String>[
          'later 2: token of u2',
        ]);
      });
    });
  });

  group('the client', () {
    late SwitchingAuth auth;
    late Rig rig;

    tearDown(() async {
      await rig.stop();
      await auth.changes.close();
    });

    bool writeSentAs(String doc, String who) => rig.transport.calls.any(
      (Call c) => c.who == who && c.sent.contains('write $doc'),
    );

    test('F1: a write of A queued when B is shown and not announced never goes '
        'out with B\'s token', () async {
      auth = SwitchingAuth('a');
      rig = Rig();
      await rig.start(auth);

      auth.uid = 'b';
      final Future<void> write = rig.client.write(
        <dynamic>[
          setMutation('private/doc-of-a', <String, Object?>{'owner': 'a'}),
        ].cast(),
      );
      await rig.client.listen(query('private'), ListenOptions());
      await Future<void>.delayed(const Duration(milliseconds: 200));

      expect(rig.users, contains(const User('b')));
      expect(
        rig.transport.calls.where(
          (Call c) => c.sent.contains('write private/doc-of-a'),
        ),
        everyElement(predicate((Call c) => c.who == 'a')),
      );
      expect(writeSentAs('private/doc-of-a', 'b'), isFalse);

      // A comes back and says so: the write goes out as A.
      auth.uid = 'a';
      auth.announce();
      await write.timeout(const Duration(seconds: 5));
      expect(writeSentAs('private/doc-of-a', 'a'), isTrue);
      expect(writeSentAs('private/doc-of-a', 'b'), isFalse);
    });

    test('F1: B appears during the token fetch of A\'s write stream: the '
        'write is not sent with that token', () async {
      auth = SwitchingAuth('a');
      rig = Rig();
      await rig.start(auth);

      auth.duringFetch = () {
        auth.duringFetch = null;
        auth.uid = 'b';
      };
      final Future<void> write = rig.client.write(
        <dynamic>[
          setMutation('private/doc-of-a', <String, Object?>{'owner': 'a'}),
        ].cast(),
      );
      await Future<void>.delayed(const Duration(milliseconds: 200));

      expect(rig.users, contains(const User('b')));
      expect(writeSentAs('private/doc-of-a', 'b'), isFalse);

      auth.uid = 'a';
      auth.announce();
      await write.timeout(const Duration(seconds: 5));
      expect(writeSentAs('private/doc-of-a', 'a'), isTrue);
      expect(writeSentAs('private/doc-of-a', 'b'), isFalse);
    });

    test('F2: B shown and never announced while nobody was signed in: the '
        'write of nobody never goes out with B\'s token', () async {
      auth = SwitchingAuth(null);
      rig = Rig();
      await rig.start(auth);

      auth.uid = 'b';
      unawaited(
        rig.client
            .write(
              <dynamic>[
                setMutation('public/doc-of-nobody', <String, Object?>{'k': 1}),
              ].cast(),
            )
            .then((_) {}, onError: (Object _) {}),
      );
      await Future<void>.delayed(const Duration(milliseconds: 200));

      expect(rig.users.last, const User('b'));
      expect(writeSentAs('public/doc-of-nobody', 'b'), isFalse);
      expect(
        rig.transport.calls.any((Call c) => c.who == 'b'),
        isFalse,
        reason: 'B has nothing to send; ${rig.transport.calls}',
      );
    });
  });
}

// ---------------------------------------------------------------------------------------------------------------------
// The real client (credentials provider, sync engine, remote store, datastore) over a transport that records, per
// call, the user of the token it carried and what was sent on it.

String subOf(String? authorization) {
  if (authorization == null) {
    return '<no token>';
  }
  final String token = authorization.startsWith('Bearer ')
      ? authorization.substring(7)
      : authorization;
  return IdTokenResult(token).claims['sub'] as String? ?? '<no sub>';
}

class Call {
  Call(this.rpc);

  final String rpc;
  String who = '<pending>';
  final List<String> sent = <String>[];

  @override
  String toString() => '$rpc as $who sent=$sent';
}

class _Response implements grpc.Response {
  _Response(this.onCancel);

  final void Function() onCancel;

  @override
  Future<void> cancel() async => onCancel();

  @override
  Future<Map<String, String>> get headers async => <String, String>{};

  @override
  Future<Map<String, String>> get trailers async => <String, String>{};
}

class RecordingTransport implements FirestoreTransport {
  RecordingTransport(this.options);

  final ChannelOptionsProvider options;
  final List<Call> calls = <Call>[];

  @override
  ResponseStream<Res> startCall<
    Req extends GeneratedMessage,
    Res extends GeneratedMessage
  >(FirestoreRpc<Req, Res> rpc, Stream<Req> requests, {CallOptions? options}) {
    final Call call = Call(rpc.name);
    calls.add(call);
    final StreamController<Res> out = StreamController<Res>();
    StreamSubscription<Req>? sub;
    bool cancelled = false;
    unawaited(() async {
      final Map<String, String> metadata = <String, String>{};
      final CallOptions merged = this.options.callOptions.mergedWith(options);
      try {
        for (final MetadataProvider p in merged.metadataProviders) {
          await p(metadata, 'https://firestore.googleapis.com/');
        }
      } on Object catch (e) {
        call.who = '<failed: ${e is GrpcError ? e.codeName : e.runtimeType}>';
        if (!cancelled) {
          out.addError(e);
          unawaited(out.close());
        }
        return;
      }
      String? authorization;
      metadata.forEach((String k, String v) {
        if (k.toLowerCase() == 'authorization') {
          authorization = v;
        }
      });
      call.who = subOf(authorization);
      // As grpc 5.2 does: the requests are sent after the metadata even when the call was cancelled meanwhile.
      sub = requests.listen((Req request) {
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
          call.sent.add(request.hasAddTarget() ? 'listen' : 'unlisten');
        }
      });
    }());
    return ResponseStream<Res>(
      _Response(() {
        cancelled = true;
        unawaited(sub?.cancel());
        if (!out.isClosed) {
          unawaited(out.close());
        }
      }),
      out.stream,
    );
  }

  @override
  Future<void> shutdown() async {}
}

class Rig {
  late RecordingTransport transport;
  late FirestoreClient client;
  late FirebaseAuthCredentialsProvider credentials;
  final List<User> users = <User>[];
  final BehaviorSubject<bool> network = BehaviorSubject<bool>.seeded(true);

  Future<void> start(AuthTokenProvider auth) async {
    Datastore.transportOverride =
        (DatabaseInfo info, ChannelOptionsProvider options) =>
            transport = RecordingTransport(options);
    credentials = FirebaseAuthCredentialsProvider(auth);
    credentials.onChange.listen(users.add);
    client = await FirestoreClient.initialize(
      DatabaseInfo(
        DatabaseId.forProject('demo-uid'),
        'uid',
        'firestore.googleapis.com',
        sslEnabled: true,
      ),
      Settings(persistenceEnabled: false),
      credentials,
      null,
      network,
      TaskScheduler(''),
    );
    await flush();
  }

  Future<void> stop() async {
    await client.shutdown();
    Datastore.transportOverride = null;
    await network.close();
  }
}
