// Non-2xx answers of the REST transport (departure 5 of docs/data_connect_decisions.md): (a) a Google error body
// with a known `error.status`, then (b) a grpc-gateway body with a whole-number `code` from 1 to 16
// and no `error` key, then (c) the HTTP status by SHARED's table.
library;

import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart/src/transport/rest/rest_transport.dart';
import 'package:test/test.dart';

import 'support/fake_tokens.dart';
import 'support/mock_rest.dart';

const ConnectorConfig _connector = ConnectorConfig(
  location: 'us-central1',
  serviceId: 'svc',
  connector: 'conn',
);

/// SHARED's HTTP status table (`RpcStatus.fromHttpStatus`): every listed row, and two statuses
/// it does not list.
const Map<int, String> _httpTable = <int, String>{
  400: 'invalid-argument',
  401: 'unauthenticated',
  403: 'permission-denied',
  404: 'not-found',
  409: 'aborted',
  416: 'out-of-range',
  429: 'resource-exhausted',
  499: 'cancelled',
  500: 'internal',
  501: 'unimplemented',
  503: 'unavailable',
  504: 'deadline-exceeded',
  418: 'unknown',
  502: 'unknown',
};

Matcher _failure(String code, {Object? serverMessage = anything}) =>
    isA<DataConnectException>()
        .having((DataConnectException e) => e.code, 'code', code)
        .having(
          (DataConnectException e) => e.serverMessage,
          'serverMessage',
          serverMessage,
        )
        .having((DataConnectException e) => e.cause, 'cause', isNull)
        .having((DataConnectException e) => e.plugin, 'plugin', 'data_connect');

void main() {
  late MockRestClient client;
  late DataConnect dataConnect;

  setUp(() {
    client = MockRestClient();
    dataConnect = DataConnect.test(
      newTestApp(),
      connector: _connector,
      httpClient: client,
      transportFactory: RestTransport.new,
    );
  });

  tearDown(() => dataConnect.close());

  Future<void> expectQueryFails(Matcher matcher) async {
    await expectLater(dataConnect.executeQuery('Op'), throwsA(matcher));
    expect(client.requests, hasLength(1));
  }

  group('order', () {
    test(
      '(a) a known error.status wins over the gateway code and the HTTP status',
      () async {
        client.json(500, <String, Object?>{
          'error': <String, Object?>{
            'code': 500,
            'status': 'PERMISSION_DENIED',
            'message': 'denied by rules',
          },
          'code': 5,
        });
        await expectQueryFails(
          _failure('permission-denied', serverMessage: 'denied by rules'),
        );
      },
    );

    test('(a) the error body in a one-element list', () async {
      client.json(500, <Object?>[
        <String, Object?>{
          'error': <String, Object?>{'status': 'NOT_FOUND', 'message': 'gone'},
        },
      ]);
      await expectQueryFails(_failure('not-found', serverMessage: 'gone'));
    });

    test(
      '(a) skipped for an unknown status name; the error key also skips (b)',
      () async {
        client.json(503, <String, Object?>{
          'error': <String, Object?>{
            'status': 'not_found',
            'message': 'lowercase status',
          },
          'code': 5,
        });
        await expectQueryFails(
          _failure('unavailable', serverMessage: 'lowercase status'),
        );
      },
    );

    test('(b) a grpc-gateway body gives its code', () async {
      client.json(500, <String, Object?>{
        'code': 5,
        'message': 'no such operation',
        'details': <Object?>[],
      });
      await expectQueryFails(
        _failure('not-found', serverMessage: 'no such operation'),
      );
    });

    test('(b) a whole-number code written as a double', () async {
      client.json(500, <String, Object?>{'code': 7.0, 'message': 'm'});
      await expectQueryFails(_failure('permission-denied', serverMessage: 'm'));
    });

    test('(b) the gateway message loses its control characters', () async {
      client.json(400, <String, Object?>{
        'code': 3,
        'message': 'bad\u0007 input\n',
      });
      await expectQueryFails(
        _failure('invalid-argument', serverMessage: 'bad input'),
      );
    });

    test('(b) codes 1 and 16 are its bounds', () async {
      client
        ..json(500, <String, Object?>{'code': 1})
        ..json(500, <String, Object?>{'code': 16});
      await expectLater(
        dataConnect.executeQuery('Op'),
        throwsA(_failure('cancelled')),
      );
      await expectLater(
        dataConnect.executeQuery('Op'),
        throwsA(_failure('unauthenticated')),
      );
    });

    for (final (String name, Object? code) in <(String, Object?)>[
      ('0', 0),
      ('17', 17),
      ('a fraction', 5.5),
      ('a string', '5'),
      ('null', null),
    ]) {
      test('(c) when the gateway code is $name', () async {
        client.json(409, <String, Object?>{'code': code, 'message': 'm'});
        await expectQueryFails(_failure('aborted', serverMessage: 'm'));
      });
    }

    test(
      '(c) when an error key that is not an object stands beside the code',
      () async {
        client.json(409, <String, Object?>{'code': 5, 'error': 'text'});
        await expectQueryFails(_failure('aborted'));
      },
    );

    test('(c) for a body that is not JSON', () async {
      client.text(403, 'Forbidden');
      await expectQueryFails(
        _failure('permission-denied', serverMessage: null),
      );
    });

    test('(c) for an empty body', () async {
      client.bytes(404, const <int>[]);
      await expectQueryFails(_failure('not-found', serverMessage: null));
    });
  });

  group("every row of SHARED's table", () {
    for (final MapEntry<int, String> row in _httpTable.entries) {
      test('HTTP ${row.key} is ${row.value}', () async {
        client.bytes(row.key, const <int>[]);
        await expectQueryFails(_failure(row.value, serverMessage: null));
      });
    }
  });

  test('a truncated error body keeps the status', () async {
    // Over the 16 KiB error cap: the body is cut, no longer JSON, and the HTTP status decides.
    final String message = 'x' * (20 * 1024);
    client.text(503, '{"error":{"status":"NOT_FOUND","message":"$message"}}');
    await expectQueryFails(_failure('unavailable', serverMessage: null));
  });

  test('a mutation maps its error body the same way', () async {
    client.json(500, <String, Object?>{
      'error': <String, Object?>{'status': 'ALREADY_EXISTS', 'message': 'dup'},
    });
    await expectLater(
      dataConnect.executeMutation('Op'),
      throwsA(_failure('already-exists', serverMessage: 'dup')),
    );
  });
}
