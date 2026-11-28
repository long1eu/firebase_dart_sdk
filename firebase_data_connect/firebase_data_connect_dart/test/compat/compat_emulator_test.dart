// `useDataConnectEmulator` in the compat library, with fake transports (no emulator): departures
// 6.1-6 (refs made before the switch use the emulator) and 6.1-10 (subscribe streams from before
// the switch end with `client-closed`).
library;

import 'dart:async';
import 'dart:convert';

import 'package:firebase_data_connect_dart/flutterfire.dart';
import 'package:firebase_data_connect_dart/src/errors.dart' as core;
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:test/test.dart';

import '../support/fake_tokens.dart';
import '../support/fake_transport.dart';

const String _productionHost = 'firebasedataconnect.googleapis.com';

Map<String, Object?> _decodeMap(String json) =>
    jsonDecode(json) as Map<String, Object?>;

/// A transport factory that gives each core client a transport of its own, so that closing the
/// client of before the switch leaves the next one usable.
final class _Transports {
  final List<FakeTransport> all = <FakeTransport>[];

  /// Every config a core client was created with, in order.
  List<TransportConfig> get configs => <TransportConfig>[
    for (final FakeTransport transport in all) ...transport.configs,
  ];

  /// What the next transport is scripted with before its first call.
  void Function(FakeTransport transport)? script;

  OperationTransport create(TransportConfig config) {
    final FakeTransport transport = FakeTransport();
    script?.call(transport);
    all.add(transport);
    return transport.create(config);
  }
}

Matcher _closedError() => isA<DataConnectError>()
    .having(
      (DataConnectError e) => e.dataConnectErrorCode,
      'dataConnectErrorCode',
      DataConnectErrorCode.other,
    )
    .having(
      (DataConnectError e) => e.cause,
      'cause',
      isA<core.DataConnectException>().having(
        (core.DataConnectException c) => c.code,
        'code',
        'client-closed',
      ),
    );

void main() {
  late _Transports transports;
  late FirebaseDataConnect dc;

  setUp(() {
    transports = _Transports();
    dc = FirebaseDataConnect.instanceFor(
      app: newTestApp(),
      connectorConfig: ConnectorConfig('us-central1', 'conn', 'svc'),
      transportFactory: transports.create,
      logger: (_) {},
      isAndroid: false,
    );
  });

  tearDown(FirebaseDataConnect.resetInstancesForTesting);

  group('departure 6.1-6: refs made before the switch use the emulator', () {
    test('a query ref executed before and after the switch', () async {
      final QueryRef<Map<String, Object?>, void> ref = dc.query(
        'ListItems',
        _decodeMap,
        emptySerializer,
        null,
      );
      await ref.execute();
      dc.useDataConnectEmulator('127.0.0.1', 9399);
      await ref.execute();

      expect(transports.configs, hasLength(2));
      final TransportConfig production = transports.configs.first;
      expect(production.host, _productionHost);
      expect(production.port, 443);
      expect(production.secure, isTrue);
      final TransportConfig emulator = transports.configs.last;
      expect(emulator.host, '127.0.0.1');
      expect(emulator.port, 9399);
      expect(emulator.secure, isFalse);
      expect(transports.all.first.calls, hasLength(1));
      expect(transports.all.last.calls, hasLength(1));
      expect(transports.all.first.isClosed, isTrue);
    });

    test('a ref made before the switch and never executed', () async {
      final MutationRef<Map<String, Object?>, void> ref = dc.mutation(
        'CreateItem',
        _decodeMap,
        emptySerializer,
        null,
      );
      dc.useDataConnectEmulator('localhost', 9399, isSecure: true);
      await ref.execute();
      final TransportConfig config = transports.configs.single;
      expect(config.host, 'localhost');
      expect(config.port, 9399);
      expect(config.secure, isTrue);
      expect(transports.all.single.calls.single.kind, OperationKind.mutation);
    });

    test('a bracketed IPv6 host', () async {
      final QueryRef<Map<String, Object?>, void> ref = dc.query(
        'ListItems',
        _decodeMap,
        emptySerializer,
        null,
      );
      dc.useDataConnectEmulator('[::1]', 9399);
      await ref.execute();
      expect(transports.configs.single.host, '::1');
      expect(transports.configs.single.port, 9399);
    });

    test('a second switch moves the same ref again', () async {
      final QueryRef<Map<String, Object?>, void> ref = dc.query(
        'ListItems',
        _decodeMap,
        emptySerializer,
        null,
      );
      dc.useDataConnectEmulator('127.0.0.1', 9399);
      await ref.execute();
      dc.useDataConnectEmulator('127.0.0.1', 9400);
      await ref.execute();
      expect(transports.configs.map((TransportConfig c) => c.port), <int>[
        9399,
        9400,
      ]);
    });

    test(
      'a call in flight on the old client ends with client-closed',
      () async {
        transports.script = (FakeTransport transport) => transport.hold();
        final QueryRef<Map<String, Object?>, void> ref = dc.query(
          'ListItems',
          _decodeMap,
          emptySerializer,
          null,
        );
        final Future<QueryResult<Map<String, Object?>, void>> inFlight = ref
            .execute();
        await pumpEventQueue();
        expect(transports.all.single.calls, hasLength(1));
        transports.script = null;
        dc.useDataConnectEmulator('127.0.0.1', 9399);
        await expectLater(inFlight, throwsA(_closedError()));
        await ref.execute();
        expect(transports.configs.last.host, '127.0.0.1');
      },
    );
  });

  group('departure 6.1-10: subscribe streams from before the switch', () {
    test('end with client-closed', () async {
      final QueryRef<Map<String, Object?>, void> ref = dc.query(
        'ListItems',
        _decodeMap,
        emptySerializer,
        null,
      );
      final List<Object?> events = <Object?>[];
      final Completer<void> done = Completer<void>();
      ref.subscribe().listen(
        (QueryResult<Map<String, Object?>, void> result) =>
            events.add(result.data),
        onError: events.add,
        onDone: done.complete,
      );
      await pumpEventQueue();
      expect(events, <Object?>[<String, Object?>{}]);

      dc.useDataConnectEmulator('127.0.0.1', 9399);
      await done.future.timeout(const Duration(seconds: 5));
      expect(events, hasLength(2));
      expect(events.last, _closedError());
    });

    test('a new subscription after the switch runs on the emulator', () async {
      final QueryRef<Map<String, Object?>, void> ref = dc.query(
        'ListItems',
        _decodeMap,
        emptySerializer,
        null,
      );
      final StreamSubscription<QueryResult<Map<String, Object?>, void>> old =
          ref.subscribe().listen((_) {}, onError: (Object _) {});
      await pumpEventQueue();
      dc.useDataConnectEmulator('127.0.0.1', 9399);
      await pumpEventQueue();

      final List<Object?> events = <Object?>[];
      final StreamSubscription<QueryResult<Map<String, Object?>, void>> fresh =
          ref.subscribe().listen(
            (QueryResult<Map<String, Object?>, void> result) =>
                events.add(result.data),
            onError: events.add,
          );
      await pumpEventQueue();
      await ref.execute();
      await pumpEventQueue();
      await fresh.cancel();
      await old.cancel();

      expect(events, <Object?>[<String, Object?>{}, <String, Object?>{}]);
      expect(transports.configs.last.host, '127.0.0.1');
      expect(transports.all.last.calls, hasLength(2));
    });

    test('the old stream does not get results of the new client', () async {
      final QueryRef<Map<String, Object?>, void> ref = dc.query(
        'ListItems',
        _decodeMap,
        emptySerializer,
        null,
      );
      final List<Object?> events = <Object?>[];
      final StreamSubscription<QueryResult<Map<String, Object?>, void>> old =
          ref.subscribe().listen(
            (QueryResult<Map<String, Object?>, void> result) =>
                events.add(result.data),
            onError: events.add,
          );
      await pumpEventQueue();
      dc.useDataConnectEmulator('127.0.0.1', 9399);
      await pumpEventQueue();
      await ref.execute();
      await pumpEventQueue();
      await old.cancel();
      expect(events, hasLength(2));
      expect(events.last, _closedError());
    });
  });
}
