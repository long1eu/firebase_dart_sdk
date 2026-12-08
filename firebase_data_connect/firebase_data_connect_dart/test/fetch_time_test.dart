// `fetchTime` of query and mutation results: the device clock when the response arrived.
library;

import 'dart:async';

import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:test/test.dart';

import 'support/fake_tokens.dart';
import 'support/fake_transport.dart';

const ConnectorConfig _connector = ConnectorConfig(
  location: 'us-central1',
  serviceId: 'svc',
  connector: 'conn',
);

Map<String, Object?> _sameMap(Map<String, Object?> data) => data;

typedef _Result = QueryResult<Map<String, Object?>, Map<String, Object?>>;

final DateTime _sent = DateTime.utc(2026, 11, 29, 10);
final DateTime _arrived = DateTime.utc(2026, 11, 29, 10, 0, 1, 250);

WireResponse _response(Map<String, Object?> data) =>
    WireResponse(data: data, errors: const <GraphqlError>[]);

void main() {
  late FakeTransport transport;
  late DateTime clock;
  late DataConnect dc;

  setUp(() {
    transport = FakeTransport();
    clock = _sent;
    dc = DataConnect.test(
      newTestApp(),
      connector: _connector,
      transportFactory: transport.create,
      now: () => clock,
    );
  });

  tearDown(() => dc.close());

  QueryRef<Map<String, Object?>, Map<String, Object?>> ref() =>
      dc.query<Map<String, Object?>, Map<String, Object?>>(
        'ListItems',
        decode: _sameMap,
      );

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  test('a query result carries the time its response arrived', () async {
    transport.hold();
    final Future<_Result> result = ref().execute();
    await settle();
    clock = _arrived;
    transport.held.single.complete(_response(<String, Object?>{}));
    expect((await result).fetchTime, _arrived);
  });

  test('a mutation result carries the time its response arrived', () async {
    transport.hold();
    final Future<MutationResult<Map<String, Object?>, Map<String, Object?>>>
    result = dc
        .mutation<Map<String, Object?>, Map<String, Object?>>(
          'AddItem',
          decode: _sameMap,
        )
        .execute();
    await settle();
    clock = _arrived;
    transport.held.single.complete(_response(<String, Object?>{'id': 1}));
    expect((await result).fetchTime, _arrived);
  });

  test('each request gets its own time', () async {
    final _Result first = await ref().execute();
    clock = _arrived;
    final _Result second = await ref().execute();
    expect(first.fetchTime, _sent);
    expect(second.fetchTime, _arrived);
  });

  test(
    'subscribe streams get the time of their data, also when they join late',
    () async {
      transport.respond(<String, Object?>{'n': 1});
      final List<_Result> early = <_Result>[];
      final StreamSubscription<_Result> first = ref().subscribe().listen(
        early.add,
      );
      await settle();
      clock = _arrived;
      final List<_Result> late = <_Result>[];
      final StreamSubscription<_Result> second = ref().subscribe().listen(
        late.add,
      );
      await settle();
      expect(early.single.fetchTime, _sent);
      expect(late.single.fetchTime, _sent);
      await first.cancel();
      await second.cancel();
    },
  );

  test('without a test clock it is the device clock in UTC', () async {
    final DataConnect real = DataConnect.test(
      newTestApp(),
      connector: _connector,
      transportFactory: transport.create,
    );
    addTearDown(real.close);
    // The fetch time is whole milliseconds (the precision a cached result keeps).
    final DateTime before = DateTime.fromMillisecondsSinceEpoch(
      DateTime.now().millisecondsSinceEpoch,
    );
    final QueryResult<Map<String, Object?>, Map<String, Object?>> result =
        await real
            .query<Map<String, Object?>, Map<String, Object?>>(
              'ListItems',
              decode: _sameMap,
            )
            .execute();
    final DateTime after = DateTime.now();
    expect(result.fetchTime.isUtc, isTrue);
    expect(result.fetchTime.isBefore(before), isFalse);
    expect(result.fetchTime.isAfter(after), isFalse);
    expect(result.fetchTime.microsecond, 0);
  });
}
