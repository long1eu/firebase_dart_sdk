// Test 10 of the App Check design (design_firestore_app_check_2026-12-05, section 3.5): with `sslEnabled: false` to a
// host that is not this machine, the first request that carries a token logs one warning with fixed text (no host,
// no token), for the whole life of the instance. None for a loopback host, and none when no token is sent.
//
// The real Firestore and Lite clients run over a transport that computes the metadata of each call as a real
// transport does (the real ChannelOptionsProvider and FirestoreCallCredentials), so no connection to 10.0.2.2 is made.

import 'dart:async';

import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
import 'package:cloud_firestore_dart/lite.dart' as lite;
import 'package:cloud_firestore_dart/src/firebase/firestore/core/database_info.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/lite/firestore.dart'
    show liteTransportOverride;
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/clear_text_token_warning.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/channel_options_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/datastore.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/firestore_transport.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/grpc_status.dart';
import 'package:cloud_firestore_dart/src/proto/google/firestore/v1/index.dart'
    as proto;
import 'package:cloud_firestore_dart/src/proto/google/protobuf/index.dart'
    as protobuf;
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:fixnum/fixnum.dart';
import 'package:protobuf/protobuf.dart';
import 'package:test/test.dart';

import '../lite/fake_lite_transport.dart';

const String appCheckToken = 'app-check-token-in-clear-text';

/// Computes the metadata of each call, as the gRPC and web transports do, then answers like [FakeLiteTransport].
class _HeaderTransport implements FirestoreTransport {
  _HeaderTransport(DatabaseInfo databaseInfo, this._options)
    : _inner = FakeLiteTransport(databaseInfo, _options) {
    _inner.handlers['RunAggregationQuery'] = (GeneratedMessage request) =>
        <GeneratedMessage>[
          proto.RunAggregationQueryResponse()
            ..readTime = (protobuf.Timestamp()..seconds = Int64(1))
            ..result = proto.AggregationResult(
              aggregateFields: <String, proto.Value>{
                for (final proto.StructuredAggregationQuery_Aggregation a
                    in (request as proto.RunAggregationQueryRequest)
                        .structuredAggregationQuery
                        .aggregations)
                  a.alias: proto.Value()..integerValue = Int64.ZERO,
              }.entries,
            ),
        ];
  }

  final ChannelOptionsProvider _options;
  final FakeLiteTransport _inner;
  final List<Map<String, String>> sent = <Map<String, String>>[];

  @override
  ResponseStream<Res> startCall<
    Req extends GeneratedMessage,
    Res extends GeneratedMessage
  >(FirestoreRpc<Req, Res> rpc, Stream<Req> requests, {CallOptions? options}) {
    final StreamController<Res> responses = StreamController<Res>();
    unawaited(() async {
      final Map<String, String> metadata = <String, String>{};
      try {
        for (final MetadataProvider provider
            in _options.callOptions.metadataProviders) {
          await provider(metadata, 'https://example.test');
        }
        sent.add(metadata);
        await responses.addStream(_inner.startCall(rpc, requests));
      } catch (e, s) {
        responses.addError(e, s);
      }
      await responses.close();
    }());
    return ResponseStream<Res>(_Response(), responses.stream);
  }

  @override
  Future<void> shutdown() => _inner.shutdown();
}

class _Response implements Response {
  @override
  Future<void> cancel() async {}

  @override
  Future<Map<String, String>> get headers async => const <String, String>{};

  @override
  Future<Map<String, String>> get trailers async => const <String, String>{};
}

class _Provider implements AppCheckTokenProvider {
  @override
  Future<AppCheckTokenResult> getToken({required bool forceRefresh}) async =>
      const AppCheckTokenResult(appCheckToken);

  @override
  Stream<AppCheckTokenResult> get onTokenChanged =>
      const Stream<AppCheckTokenResult>.empty();
}

int _apps = 0;

Future<List<String>> _printed(Future<void> Function() body) async {
  final List<String> printed = <String>[];
  await runZoned(
    body,
    zoneSpecification: ZoneSpecification(
      print: (Zone self, ZoneDelegate parent, Zone zone, String line) =>
          printed.add(line),
    ),
  );
  return printed;
}

void main() {
  late List<_HeaderTransport> transports;

  setUp(() {
    transports = <_HeaderTransport>[];
    _HeaderTransport create(DatabaseInfo info, ChannelOptionsProvider options) {
      final _HeaderTransport transport = _HeaderTransport(info, options);
      transports.add(transport);
      return transport;
    }

    Datastore.transportOverride = create;
    liteTransportOverride = create;
    addTearDown(() {
      Datastore.transportOverride = null;
      liteTransportOverride = null;
    });
  });

  FirebaseApp newApp({bool withToken = true}) {
    final FirebaseApp app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: 'key',
        appId: '1:1234567890:web:0123456789abcdef',
        projectId: 'clear-text',
      ),
      dependencies: null,
      name: 'clear-text-${_apps++}',
    );
    if (withToken) {
      app.appCheckProvider = _Provider();
    }
    addTearDown(app.delete);
    return app;
  }

  /// [requests] requests of the full client to [host]; returns what was printed.
  Future<List<String>> full(
    String host, {
    required bool withToken,
    int requests = 5,
  }) => _printed(() async {
    final FirebaseFirestore db = FirebaseFirestore.instanceFor(
      app: newApp(withToken: withToken),
      settings: Settings()
          .withEmulator(host, 8080)
          .copyWith(cacheSettings: const MemoryCacheSettings()),
    );
    try {
      for (int i = 0; i < requests; i++) {
        await db.collection('c').count().get();
      }
    } finally {
      await db.terminate();
    }
  });

  /// [requests] requests of a Lite instance to [host]; returns what was printed.
  Future<List<String>> liteRequests(
    String host, {
    required bool withToken,
    int requests = 5,
  }) => _printed(() async {
    final lite.FirebaseFirestore db = lite.FirebaseFirestore.instanceFor(
      app: newApp(withToken: withToken),
      settings: lite.Settings().withEmulator(host, 8080),
    );
    try {
      for (int i = 0; i < requests; i++) {
        await db.doc('c/d').get();
      }
    } finally {
      await db.terminate();
    }
  });

  void expectOneFixedWarning(List<String> printed, String host) {
    final List<String> warnings = printed
        .where((String l) => l.contains('clear text'))
        .toList();
    expect(warnings, hasLength(1), reason: '$printed');
    expect(warnings.single, contains(ClearTextTokenWarning.message));
    expect(warnings.single, isNot(contains(host)));
    expect(warnings.single, isNot(contains(appCheckToken)));
  }

  test('10. full client: one warning for a remote clear-text host, also after '
      'many requests', () async {
    final List<String> printed = await full('10.0.2.2', withToken: true);
    expect(transports.single.sent, hasLength(5));
    expect(
      transports.single.sent.map(
        (Map<String, String> m) => m['x-firebase-appcheck'],
      ),
      everyElement(appCheckToken),
    );
    expectOneFixedWarning(printed, '10.0.2.2');
  });

  test('10. Lite: one warning for a remote clear-text host, also after many '
      'requests', () async {
    final List<String> printed = await liteRequests(
      '10.0.2.2',
      withToken: true,
    );
    expect(transports.single.sent, hasLength(5));
    expectOneFixedWarning(printed, '10.0.2.2');
  });

  test('10. each instance warns once', () async {
    final List<String> first = await liteRequests('10.0.2.2', withToken: true);
    final List<String> second = await liteRequests('10.0.2.2', withToken: true);
    expectOneFixedWarning(first, '10.0.2.2');
    expectOneFixedWarning(second, '10.0.2.2');
  });

  test('10. no warning for 127.0.0.1', () async {
    final List<String> fullPrinted = await full('127.0.0.1', withToken: true);
    final List<String> litePrinted = await liteRequests(
      '127.0.0.1',
      withToken: true,
    );
    expect(
      <String>[
        ...fullPrinted,
        ...litePrinted,
      ].where((String l) => l.contains('clear text')),
      isEmpty,
    );
    expect(transports.first.sent.first['x-firebase-appcheck'], appCheckToken);
  });

  test('10. no warning when no token is sent', () async {
    final List<String> fullPrinted = await full('10.0.2.2', withToken: false);
    final List<String> litePrinted = await liteRequests(
      '10.0.2.2',
      withToken: false,
    );
    expect(transports, hasLength(2));
    for (final _HeaderTransport transport in transports) {
      expect(transport.sent, isNotEmpty);
      for (final Map<String, String> m in transport.sent) {
        expect(m.containsKey('x-firebase-appcheck'), isFalse);
        expect(m.containsKey('Authorization'), isFalse);
      }
    }
    expect(
      <String>[
        ...fullPrinted,
        ...litePrinted,
      ].where((String l) => l.contains('clear text')),
      isEmpty,
    );
  });
}
