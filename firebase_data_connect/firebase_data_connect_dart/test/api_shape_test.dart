// The typed parts of the public API: `DataConnectExceptionCode` and `errorCode`, the sealed
// `GraphqlPathSegment`, a pure `isClosed`, and the references without a public constructor.
import 'dart:async';
import 'dart:io';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart/src/errors.dart'
    show exceptionCodeOfStatus;
import 'package:test/test.dart';

import 'support/fake_tokens.dart';
import 'support/fake_transport.dart';

const ConnectorConfig _connector = ConnectorConfig(
  location: 'us-central1',
  serviceId: 'svc',
  connector: 'conn',
);

Map<String, Object?> _sameMap(Map<String, Object?> data) => data;

void main() {
  group('DataConnectExceptionCode', () {
    test('every value has a distinct kebab-case text', () {
      final Set<String> texts = <String>{};
      for (final DataConnectExceptionCode value
          in DataConnectExceptionCode.values) {
        expect(value.code, matches(RegExp(r'^[a-z]+(-[a-z]+)*$')));
        expect(texts.add(value.code), isTrue, reason: value.code);
      }
    });

    test('the exception carries its code as FirebaseException.code', () {
      for (final DataConnectExceptionCode value
          in DataConnectExceptionCode.values) {
        final DataConnectException error = DataConnectException(value);
        expect(error.errorCode, value);
        expect(error.code, value.code);
        expect(error.plugin, 'data_connect');
      }
    });

    test('every gRPC status maps to the value of the same text', () {
      for (final RpcStatus status in RpcStatus.values) {
        final DataConnectExceptionCode code = exceptionCodeOfStatus(status);
        expect(
          code.code,
          status == RpcStatus.ok ? 'unknown' : status.firebaseCode,
          reason: status.name,
        );
      }
    });
  });

  group('errorCode of what the client throws', () {
    late FakeTransport transport;
    late DataConnect dc;

    setUp(() {
      transport = FakeTransport();
      dc = DataConnect.test(
        newTestApp(),
        connector: _connector,
        transportFactory: transport.create,
      );
    });

    tearDown(() => dc.close());

    Future<DataConnectException> thrown(Future<Object?> call) async {
      try {
        await call;
      } on DataConnectException catch (error) {
        return error;
      }
      fail('the call did not throw');
    }

    test('a service status', () async {
      transport.fail(RpcStatus.notFound);
      final DataConnectException error = await thrown(dc.executeQuery('Op'));
      expect(error.errorCode, DataConnectExceptionCode.notFound);
    });

    test('an unreadable response', () async {
      transport.fail(RpcStatus.internal, invalidResponse: true);
      final DataConnectException error = await thrown(dc.executeQuery('Op'));
      expect(error.errorCode, DataConnectExceptionCode.invalidResponse);
    });

    test('a decode that throws', () async {
      transport.respond(<String, Object?>{'a': 1});
      final DataConnectException error = await thrown(
        dc
            .query<Object?, void>(
              'Op',
              decode: (Map<String, Object?> data) => throw FormatException(),
            )
            .execute(),
      );
      expect(error.errorCode, DataConnectExceptionCode.codecFailed);
      expect(error.cause, isA<FormatException>());
    });

    test('GraphQL errors', () async {
      transport.respond(
        <String, Object?>{'a': 1},
        errors: <GraphqlError>[GraphqlError(message: 'bad')],
      );
      final DataConnectException error = await thrown(dc.executeQuery('Op'));
      expect(error, isA<DataConnectOperationException<Object?>>());
      expect(error.errorCode, DataConnectExceptionCode.partialError);
    });

    test('a closed instance', () async {
      await dc.close();
      final DataConnectException error = await thrown(dc.executeQuery('Op'));
      expect(error.errorCode, DataConnectExceptionCode.clientClosed);
    });
  });

  group('GraphqlError', () {
    test('errorCode reads a status name or a number, else internal', () {
      GraphqlError of(Object? code) => GraphqlError(
        message: 'm',
        extensions: <String, Object?>{'code': code},
      );
      expect(of('NOT_FOUND').errorCode, DataConnectExceptionCode.notFound);
      expect(of(16).errorCode, DataConnectExceptionCode.unauthenticated);
      expect(of('OK').errorCode, DataConnectExceptionCode.internal);
      expect(of(null).errorCode, DataConnectExceptionCode.internal);
      expect(
        GraphqlError(message: 'm').errorCode,
        DataConnectExceptionCode.internal,
      );
    });

    test('path segments are values and sealed', () {
      expect(const GraphqlFieldSegment('a'), const GraphqlFieldSegment('a'));
      expect(const GraphqlIndexSegment(2), const GraphqlIndexSegment(2));
      expect(
        const GraphqlFieldSegment('2'),
        isNot(const GraphqlIndexSegment(2)),
      );
      expect(
        const GraphqlFieldSegment('a').hashCode,
        const GraphqlFieldSegment('a').hashCode,
      );
      final GraphqlError error = GraphqlError(
        message: 'm',
        path: const <GraphqlPathSegment>[
          GraphqlFieldSegment('items'),
          GraphqlIndexSegment(3),
        ],
      );
      expect(error.path.join('.'), 'items.3');
      // An exhaustive switch compiles without a default branch.
      final List<String> kinds = <String>[
        for (final GraphqlPathSegment segment in error.path)
          switch (segment) {
            GraphqlFieldSegment(:final String name) => 'field $name',
            GraphqlIndexSegment(:final int index) => 'index $index',
          },
      ];
      expect(kinds, <String>['field items', 'index 3']);
    });

    test('the path is its own unmodifiable copy', () {
      final List<GraphqlPathSegment> source = <GraphqlPathSegment>[
        const GraphqlFieldSegment('a'),
      ];
      final GraphqlError error = GraphqlError(message: 'm', path: source);
      source.add(const GraphqlIndexSegment(1));
      expect(error.path, hasLength(1));
      expect(
        () => error.path.add(const GraphqlIndexSegment(2)),
        throwsUnsupportedError,
      );
    });
  });

  group('isClosed', () {
    test('is false, then true after close()', () async {
      final DataConnect dc = DataConnect.test(
        newTestApp(),
        connector: _connector,
        transportFactory: FakeTransport().create,
      );
      expect(dc.isClosed, isFalse);
      await dc.close();
      expect(dc.isClosed, isTrue);
      await dc.close();
      expect(dc.isClosed, isTrue);
    });

    test(
      'is true as soon as the app is deleted, and reading it closes nothing yet',
      () async {
        final FakeTransport transport = FakeTransport();
        final DataConnect dc = DataConnect.test(
          newTestApp(),
          connector: _connector,
          transportFactory: transport.create,
        );
        await dc.executeQuery('Op');

        // The app is deleted; `onDeleteApp` has not been delivered yet.
        unawaited(dc.app.delete());
        expect(dc.isClosed, isTrue);
        expect(dc.isClosed, isTrue);
        expect(transport.closeCount, 0, reason: 'a getter must not close');

        await pumpEventQueue();
        expect(transport.closeCount, 1, reason: 'the event closes it once');
      },
    );
  });

  group('references', () {
    test('QueryRef and MutationRef have no public constructor', () {
      final String source = File('lib/src/api/refs.dart').readAsStringSync();
      expect(source, isNot(contains('QueryRef.internal')));
      expect(source, isNot(contains('MutationRef.internal')));
      expect(source, contains('QueryRef._('));
      expect(source, contains('MutationRef._('));
    }, testOn: 'vm'); // Reads a source file.

    test('DataConnect.query and mutation make them', () async {
      final DataConnect dc = DataConnect.test(
        newTestApp(),
        connector: _connector,
        transportFactory: FakeTransport().create,
      );
      addTearDown(dc.close);
      final QueryRef<Map<String, Object?>, void> query = dc
          .query<Map<String, Object?>, void>('Q', decode: _sameMap);
      final MutationRef<Map<String, Object?>, void> mutation = dc
          .mutation<Map<String, Object?>, void>('M', decode: _sameMap);
      expect(query.dataConnect, same(dc));
      expect(mutation.operationName, 'M');
      expect(
        () => dc.query<Map<String, Object?>, void>('', decode: _sameMap),
        throwsArgumentError,
      );
    });
  });
}
