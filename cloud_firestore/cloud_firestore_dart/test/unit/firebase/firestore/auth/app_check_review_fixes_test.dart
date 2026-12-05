// The fixes of the review of the per-request App Check read (review of 71d2e47e1): R1 the header is checked again
// after the wait for the auth token; R2 a provider that outlived its host during the fetch is dropped; R3 close()
// releases the calls in flight at once; R4 a provider that timed out is paused for 60 s; R5 a forced refresh owed while
// there was no source is not passed to a provider installed later. Real wrapper, real FirebaseApp, real
// ChannelOptionsProvider; R4 also runs the real Firestore client in fake time over a transport that answers in memory.

import 'dart:async';

import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/auth/app_check_token_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/auth/credentials_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/auth/user.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/database_info.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/database_id.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/channel_options_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/datastore.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/firestore_transport.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/grpc_status.dart';
import 'package:cloud_firestore_dart/src/proto/google/firestore/v1/index.dart'
    as proto;
import 'package:cloud_firestore_dart/src/proto/google/protobuf/index.dart'
    as protobuf;
import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:fixnum/fixnum.dart';
import 'package:protobuf/protobuf.dart';
import 'package:test/test.dart';

const String appCheckHeader = 'x-firebase-appcheck';

class _Provider implements AppCheckTokenProvider {
  _Provider(this.token);

  final String token;
  Completer<void>? gate;
  final List<bool> calls = <bool>[];

  @override
  Future<AppCheckTokenResult> getToken({required bool forceRefresh}) async {
    calls.add(forceRefresh);
    final Completer<void>? gate = this.gate;
    if (gate != null) {
      await gate.future;
    }
    return AppCheckTokenResult(token);
  }

  @override
  Stream<AppCheckTokenResult> get onTokenChanged =>
      const Stream<AppCheckTokenResult>.empty();
}

/// An auth source whose token waits for [gate].
class _SlowAuth implements CredentialsProvider {
  final Completer<void> gate = Completer<void>();
  bool asked = false;

  @override
  Future<String?> get token async {
    asked = true;
    await gate.future;
    return 'id-token';
  }

  @override
  void invalidateToken() {}

  @override
  Stream<User> get onChange => Stream<User>.value(User.unauthenticated);
}

class _Host implements FirebaseAppHost {
  @override
  bool isCurrent = true;
}

int _apps = 0;

FirebaseApp _newApp() => FirebaseApp.withOptions(
  const FirebaseOptions(
    apiKey: 'key',
    appId: '1:1234567890:web:0123456789abcdef',
    projectId: 'review-fixes',
  ),
  dependencies: null,
  name: 'review-fixes-${_apps++}',
);

Future<Map<String, String>> _metadata(ChannelOptionsProvider options) async {
  final Map<String, String> metadata = <String, String>{};
  for (final MetadataProvider provider
      in options.callOptions.metadataProviders) {
    await provider(metadata, 'uri');
  }
  return metadata;
}

Future<void> _until(bool Function() condition) async {
  for (int i = 0; i < 1000 && !condition(); i++) {
    await Future<void>.delayed(Duration.zero);
  }
  expect(condition(), isTrue);
}

/// Answers a listen with one message (the client is then online) and keeps it open; answers an aggregation with 0.
/// Computes the metadata of each call first, as the real transports do.
class _MemoryTransport implements FirestoreTransport {
  _MemoryTransport(this._options);

  final ChannelOptionsProvider _options;
  final List<(String, Map<String, String>)> calls =
      <(String, Map<String, String>)>[];

  @override
  ResponseStream<Res> startCall<
    Req extends GeneratedMessage,
    Res extends GeneratedMessage
  >(FirestoreRpc<Req, Res> rpc, Stream<Req> requests, {CallOptions? options}) {
    final StreamController<Res> responses = StreamController<Res>();
    unawaited(() async {
      final Map<String, String> metadata = <String, String>{};
      for (final MetadataProvider provider
          in _options.callOptions.metadataProviders) {
        await provider(metadata, 'uri');
      }
      calls.add((rpc.name, metadata));
      if (rpc.name == 'Listen') {
        bool answered = false;
        await for (final Req _ in requests) {
          if (!answered) {
            answered = true;
            responses.add(
              (proto.ListenResponse()
                    ..targetChange = (proto.TargetChange()
                      ..readTime = (protobuf.Timestamp()..seconds = Int64(1))))
                  as Res,
            );
          }
        }
      } else if (rpc.name == 'RunAggregationQuery') {
        final proto.RunAggregationQueryRequest request =
            await requests.first as proto.RunAggregationQueryRequest;
        responses.add(
          (proto.RunAggregationQueryResponse()
                ..readTime = (protobuf.Timestamp()..seconds = Int64(1))
                ..result = proto.AggregationResult(
                  aggregateFields: <String, proto.Value>{
                    for (final proto.StructuredAggregationQuery_Aggregation a
                        in request.structuredAggregationQuery.aggregations)
                      a.alias: proto.Value()..integerValue = Int64.ZERO,
                  }.entries,
                ))
              as Res,
        );
      } else {
        responses.addError(const GrpcError.unimplemented('not here'));
      }
      await responses.close();
    }());
    return ResponseStream<Res>(_Response(), responses.stream);
  }

  @override
  Future<void> shutdown() async {}
}

class _Response implements Response {
  @override
  Future<void> cancel() async {}

  @override
  Future<Map<String, String>> get headers async => const <String, String>{};

  @override
  Future<Map<String, String>> get trailers async => const <String, String>{};
}

List<String> _printedIn(void Function() body) {
  final List<String> printed = <String>[];
  runZoned(
    body,
    zoneSpecification: ZoneSpecification(
      print: (Zone self, ZoneDelegate parent, Zone zone, String line) =>
          printed.add(line),
    ),
  );
  return printed;
}

void main() {
  group(
    'R1. the header is checked again after the wait for the auth token',
    () {
      for (final String change in <String>[
        'slot emptied',
        'slot replaced',
        'host gone',
        'app deleted and closed',
      ]) {
        test(change, () async {
          final FirebaseApp app = _newApp();
          addTearDown(() async {
            try {
              await app.delete();
            } on StateError {
              // Deleted by the test.
            }
          });
          final _Host host = _Host();
          final _Provider provider = _Provider('app-check');
          app.installAppCheckProvider(provider, host: host);
          final _SlowAuth auth = _SlowAuth();
          final FirebaseAppCheckTokenProvider wrapper =
              FirebaseAppCheckTokenProvider(null, app: app);
          final ChannelOptionsProvider options = ChannelOptionsProvider(
            databaseId: DatabaseId.forDatabase('p', 'd'),
            credentialsProvider: auth,
            appCheckProvider: wrapper,
          );
          final Future<Map<String, String>> sent = _metadata(options);
          await _until(() => auth.asked && provider.calls.isNotEmpty);
          // Let the App Check fetch finish while the auth token still waits.
          await pumpEventQueue();
          switch (change) {
            case 'slot emptied':
              app.appCheckProvider = null;
            case 'slot replaced':
              app.appCheckProvider = _Provider('other');
            case 'host gone':
              host.isCurrent = false;
            default:
              await app.delete();
              await wrapper.close();
          }
          auth.gate.complete();
          final Map<String, String> metadata = await sent;
          expect(metadata['Authorization'], 'Bearer id-token');
          expect(metadata.containsKey(appCheckHeader), isFalse);
        });
      }

      test('an unchanged source still sends the token', () async {
        final FirebaseApp app = _newApp();
        addTearDown(app.delete);
        app.appCheckProvider = _Provider('app-check');
        final _SlowAuth auth = _SlowAuth();
        final ChannelOptionsProvider options = ChannelOptionsProvider(
          databaseId: DatabaseId.forDatabase('p', 'd'),
          credentialsProvider: auth,
          appCheckProvider: FirebaseAppCheckTokenProvider(null, app: app),
        );
        final Future<Map<String, String>> sent = _metadata(options);
        await pumpEventQueue();
        auth.gate.complete();
        expect((await sent)[appCheckHeader], 'app-check');
      });
    },
  );

  test('R2. a provider whose host goes away during the fetch: its token is '
      'dropped', () async {
    final FirebaseApp app = _newApp();
    addTearDown(app.delete);
    final _Host host = _Host();
    final _Provider provider = _Provider('app-check')..gate = Completer<void>();
    app.installAppCheckProvider(provider, host: host);
    final FirebaseAppCheckTokenProvider wrapper = FirebaseAppCheckTokenProvider(
      null,
      app: app,
    );
    final Future<String?> token = wrapper.token;
    await _until(() => provider.calls.isNotEmpty);
    host.isCurrent = false;
    provider.gate!.complete();
    expect(await token, isNull);
  });

  test(
    'R3. close() answers the calls in flight at once and leaves no timer',
    () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = _newApp();
        final _Provider provider = _Provider('late')..gate = Completer<void>();
        app.appCheckProvider = provider;
        final FirebaseAppCheckTokenProvider wrapper =
            FirebaseAppCheckTokenProvider(null, app: app);
        String? answer = 'pending';
        unawaited(wrapper.token.then((String? t) => answer = t));
        async.flushMicrotasks();
        expect(provider.calls, hasLength(1));
        unawaited(wrapper.close());
        async.flushMicrotasks();
        expect(answer, isNull);
        expect(async.pendingTimers, isEmpty);
        provider.gate!.complete();
        async.flushMicrotasks();
        expect(answer, isNull);
        unawaited(app.delete());
        async.flushMicrotasks();
      });
    },
  );

  group('R4. a provider that timed out is paused for 60 s', () {
    test('no call and no wait during the pause, one warning, asked again '
        'after it', () {
      final List<String> printed = _printedIn(() {
        fakeAsync((FakeAsync async) {
          final FirebaseApp app = _newApp();
          final _Provider provider = _Provider('late')
            ..gate = Completer<void>();
          app.appCheckProvider = provider;
          final FirebaseAppCheckTokenProvider wrapper =
              FirebaseAppCheckTokenProvider(null, app: app);
          final List<String?> answers = <String?>[];
          unawaited(wrapper.token.then(answers.add));
          async.elapse(FirebaseAppCheckTokenProvider.providerWait);
          expect(answers, <String?>[null]);
          expect(provider.calls, hasLength(1));

          // During the pause: answered at once, the provider is not called.
          for (int i = 0; i < 5; i++) {
            unawaited(wrapper.token.then(answers.add));
            async.flushMicrotasks();
          }
          expect(answers, hasLength(6));
          expect(answers, everyElement(isNull));
          expect(provider.calls, hasLength(1));

          // After the pause it is asked again.
          async.elapse(
            FirebaseAppCheckTokenProvider.stuckProviderPause -
                const Duration(seconds: 1),
          );
          unawaited(wrapper.token.then(answers.add));
          async.flushMicrotasks();
          expect(provider.calls, hasLength(1));
          async.elapse(const Duration(seconds: 1));
          unawaited(wrapper.token.then(answers.add));
          async.flushMicrotasks();
          expect(provider.calls, hasLength(2));
          // An answer ends the pause: the late answer is dropped, the next request gets a token.
          provider.gate!.complete();
          async.flushMicrotasks();
          expect(answers.last, 'late');
          unawaited(wrapper.close());
          unawaited(app.delete());
          async.flushMicrotasks();
        });
      });
      expect(
        printed.where((String l) => l.contains('did not answer')),
        hasLength(1),
      );
    });

    test('a late answer ends the pause', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = _newApp();
        final _Provider provider = _Provider('late')..gate = Completer<void>();
        app.appCheckProvider = provider;
        final FirebaseAppCheckTokenProvider wrapper =
            FirebaseAppCheckTokenProvider(null, app: app);
        String? first = 'pending';
        unawaited(wrapper.token.then((String? t) => first = t));
        async.elapse(FirebaseAppCheckTokenProvider.providerWait);
        expect(first, isNull);
        provider
          ..gate!.complete()
          ..gate = null;
        async.flushMicrotasks();
        String? second;
        unawaited(wrapper.token.then((String? t) => second = t));
        async.flushMicrotasks();
        expect(second, 'late');
        expect(provider.calls, hasLength(2));
        unawaited(wrapper.close());
        unawaited(app.delete());
        async.flushMicrotasks();
      });
    });

    test('a listener opened after the timeout is not reported offline because '
        'of the provider', () {
      final List<_MemoryTransport> transports = <_MemoryTransport>[];
      Datastore.transportOverride =
          (DatabaseInfo info, ChannelOptionsProvider options) {
            final _MemoryTransport transport = _MemoryTransport(options);
            transports.add(transport);
            return transport;
          };
      addTearDown(() => Datastore.transportOverride = null);
      final List<String> printed = _printedIn(() {
        fakeAsync((FakeAsync async) {
          final FirebaseApp app = _newApp();
          final _Provider provider = _Provider('late')
            ..gate = Completer<void>();
          app.appCheckProvider = provider;
          final FirebaseFirestore db = FirebaseFirestore.instanceFor(
            app: app,
            settings: Settings()
                .withEmulator('127.0.0.1', 8080)
                .copyWith(cacheSettings: const MemoryCacheSettings()),
          );
          // A first request times out on the provider.
          bool counted = false;
          unawaited(
            db.collection('c').count().get().then((_) => counted = true),
          );
          async.elapse(const Duration(seconds: 11));
          expect(counted, isTrue);
          expect(provider.calls, hasLength(1));

          // A listener now: its stream opens at once, without waiting for the stuck provider.
          final List<SnapshotMetadata> seen = <SnapshotMetadata>[];
          final StreamSubscription<DocumentSnapshot<Map<String, Object?>>> sub =
              db
                  .doc('c/d')
                  .snapshots(includeMetadataChanges: true)
                  .listen(
                    (DocumentSnapshot<Map<String, Object?>> s) =>
                        seen.add(s.metadata),
                  );
          async.elapse(const Duration(seconds: 15));
          final List<(String, Map<String, String>)> listens = transports
              .single
              .calls
              .where(((String, Map<String, String>) c) => c.$1 == 'Listen')
              .toList();
          expect(listens, hasLength(1));
          expect(listens.single.$2.containsKey(appCheckHeader), isFalse);
          expect(provider.calls, hasLength(1));
          unawaited(sub.cancel());
          unawaited(db.terminate());
          async.elapse(const Duration(seconds: 1));
          unawaited(app.delete());
          async.flushMicrotasks();
        });
      });
      expect(
        printed.where(
          (String l) =>
              l.contains("Backend didn't respond") ||
              l.contains('Could not reach Cloud Firestore backend'),
        ),
        isEmpty,
        reason: printed.join('\n'),
      );
    });
  });

  test('R5. a forced refresh owed while there was no source is not passed to a '
      'provider installed later', () async {
    final FirebaseApp app = _newApp();
    addTearDown(app.delete);
    final FirebaseAppCheckTokenProvider wrapper = FirebaseAppCheckTokenProvider(
      null,
      app: app,
    );
    wrapper.invalidateToken();
    expect(await wrapper.token, isNull);
    final _Provider provider = _Provider('later');
    app.appCheckProvider = provider;
    expect(await wrapper.token, 'later');
    expect(provider.calls, <bool>[false]);
  });
}
