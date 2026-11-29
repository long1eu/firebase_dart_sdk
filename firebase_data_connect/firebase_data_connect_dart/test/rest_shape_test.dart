// The REST request and the reading of 2xx bodies (fact P10 of docs/data_connect_decisions.md).
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart/src/transport/rest/rest_transport.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import 'support/fake_tokens.dart';
import 'support/mock_rest.dart';

const ConnectorConfig _connector = ConnectorConfig(
  location: 'us-central1',
  serviceId: 'svc',
  connector: 'conn',
);

const String _resourceName =
    'projects/$fakeProjectId/locations/us-central1/services/svc/connectors/conn';

const String _endpoint =
    'https://firebasedataconnect.googleapis.com/v1/$_resourceName';

Matcher _code(String code) => isA<DataConnectException>()
    .having((DataConnectException e) => e.code, 'code', code)
    .having((DataConnectException e) => e.cause, 'cause', isNull);

TransportConfig _config({http.Client? httpClient}) => TransportConfig(
  host: 'firebasedataconnect.googleapis.com',
  port: 443,
  secure: true,
  connectorResourceName: _resourceName,
  location: 'us-central1',
  projectId: fakeProjectId,
  serviceId: 'svc',
  appId: fakeAppId,
  apiKey: fakeApiKey,
  callerSdkType: CallerSdkType.base,
  httpClient: httpClient,
);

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

  group('request body golden', () {
    test('a query with variables', () async {
      await dataConnect.executeQuery(
        'ListItems',
        variables: <String, Object?>{
          'limit': 10,
          'tags': <Object?>[true, null, 'x'],
        },
      );
      final RecordedRequest request = client.requests.single;
      expect(request.method, 'POST');
      expect(request.url.toString(), '$_endpoint:executeQuery?key=$fakeApiKey');
      expect(request.header('content-type'), 'application/json');
      expect(
        utf8.decode(request.body),
        '{"name":"$_resourceName","operationName":"ListItems",'
        '"variables":{"limit":10,"tags":[true,null,"x"]}}',
      );
    });

    test('a mutation without variables has no variables key', () async {
      await dataConnect.executeMutation('CreateItem');
      final RecordedRequest request = client.requests.single;
      expect(
        request.url.toString(),
        '$_endpoint:executeMutation?key=$fakeApiKey',
      );
      expect(
        utf8.decode(request.body),
        '{"name":"$_resourceName","operationName":"CreateItem"}',
      );
    });

    test('redirects are not followed', () async {
      await dataConnect.executeQuery('Op');
      expect(client.requests.single.followRedirects, isFalse);
    });
  });

  test(
    'P10 path colon: Uri(pathSegments:) keeps ":" before executeQuery',
    () async {
      await dataConnect.executeQuery('Op');
      final Uri url = client.requests.single.url;
      expect(url.pathSegments.last, 'conn:executeQuery');
      expect(url.path, endsWith('/connectors/conn:executeQuery'));
      expect(url.toString(), contains('/connectors/conn:executeQuery?'));
      expect(url.toString(), isNot(contains('%3A')));
    },
  );

  group('every malformed response of 5.5 rule 5 is invalid-response', () {
    final Map<String, List<int>> bodies = <String, List<int>>{
      'not JSON': utf8.encode('not json'),
      'an empty body': const <int>[],
      'bytes that are not UTF-8': const <int>[0x7b, 0xff, 0xfe, 0x7d],
      'trailing text after the object': utf8.encode('{"data":{}} x'),
      'a list at the top level': utf8.encode('[{"data":{}}]'),
      'a string at the top level': utf8.encode('"data"'),
      'a number at the top level': utf8.encode('42'),
      'null at the top level': utf8.encode('null'),
      'data that is a list': utf8.encode('{"data":[]}'),
      'data that is a string': utf8.encode('{"data":"x"}'),
      'data that is a number': utf8.encode('{"data":1}'),
      'data that is a boolean': utf8.encode('{"data":true}'),
      'errors that is an object': utf8.encode('{"data":{},"errors":{}}'),
      'errors that is a string': utf8.encode('{"data":{},"errors":"e"}'),
      'errors that is a number': utf8.encode('{"data":{},"errors":1}'),
      'an error that is not an object': utf8.encode('{"errors":["boom"]}'),
      'an error without a message': utf8.encode('{"errors":[{}]}'),
      'an error whose message is a number': utf8.encode(
        '{"errors":[{"message":1}]}',
      ),
      'an error whose message is null': utf8.encode(
        '{"errors":[{"message":null}]}',
      ),
      'neither data nor errors': utf8.encode('{}'),
      'null data and empty errors': utf8.encode(
        '{"data":null,"errors":[],"extensions":null}',
      ),
      'data nested 101 deep': utf8.encode(
        '{"data":${'{"a":' * 101}1${'}' * 101}}',
      ),
    };

    for (final MapEntry<String, List<int>> body in bodies.entries) {
      test(body.key, () async {
        client.bytes(200, body.value);
        await expectLater(
          dataConnect.executeQuery('Op'),
          throwsA(_code('invalid-response')),
        );
      });
    }

    test('data nested 100 deep is read', () async {
      client.bytes(200, utf8.encode('{"data":${'{"a":' * 100}1${'}' * 100}}'));
      final Map<String, Object?> data = await dataConnect.executeQuery('Op');
      expect(data, contains('a'));
    });

    test('absent data with errors is a partial error, not invalid', () async {
      client.json(200, <String, Object?>{
        'errors': <Object?>[
          <String, Object?>{'message': 'm'},
        ],
      });
      await expectLater(
        dataConnect.executeQuery('Op'),
        throwsA(
          isA<DataConnectOperationException<Object?>>()
              .having(
                (DataConnectException e) => e.code,
                'code',
                'partial-error',
              )
              .having(
                (DataConnectOperationException<Object?> e) => e.rawData,
                'rawData',
                isNull,
              ),
        ),
      );
    });
  });

  group('a bad path gives []', () {
    Future<GraphqlError> errorWith(Map<String, Object?> fields) async {
      client.json(200, <String, Object?>{
        'data': <String, Object?>{'items': <Object?>[]},
        'errors': <Object?>[
          <String, Object?>{'message': 'the error', ...fields},
        ],
      });
      try {
        await dataConnect.executeQuery('Op');
      } on DataConnectOperationException<Object?> catch (error) {
        expect(error.rawData, <String, Object?>{'items': <Object?>[]});
        return error.errors.single;
      }
      return fail('no DataConnectOperationException');
    }

    for (final (String name, Object? path) in <(String, Object?)>[
      ('a negative index', <Object?>['items', -1]),
      ('a fractional index', <Object?>['items', 1.5]),
      ('a boolean', <Object?>[true]),
      ('null in the list', <Object?>['items', null]),
      ('an object in the list', <Object?>[<String, Object?>{}]),
      ('a string instead of a list', 'items.0'),
      ('an object instead of a list', <String, Object?>{'0': 'items'}),
    ]) {
      test('$name; the error is kept', () async {
        final GraphqlError error = await errorWith(<String, Object?>{
          'path': path,
        });
        expect(error.message, 'the error');
        expect(error.path, isEmpty);
      });
    }

    test('a good path is kept, a whole-number double as an int', () async {
      final GraphqlError error = await errorWith(<String, Object?>{
        'path': <Object?>['items', 2.0, 'name', 0],
      });
      expect(error.path, const <GraphqlPathSegment>[
        GraphqlFieldSegment('items'),
        GraphqlIndexSegment(2),
        GraphqlFieldSegment('name'),
        GraphqlIndexSegment(0),
      ]);
      expect(error.path[1], isA<GraphqlIndexSegment>());
    });

    test('absent and null paths are []', () async {
      expect((await errorWith(<String, Object?>{})).path, isEmpty);
      expect((await errorWith(<String, Object?>{'path': null})).path, isEmpty);
    });

    for (final (String name, Object? locations) in <(String, Object?)>[
      (
        'a string line',
        <Object?>[
          <String, Object?>{'line': '1', 'column': 2},
        ],
      ),
      (
        'a missing column',
        <Object?>[
          <String, Object?>{'line': 1},
        ],
      ),
      (
        'a fractional column',
        <Object?>[
          <String, Object?>{'line': 1, 'column': 2.5},
        ],
      ),
      ('an entry that is not an object', <Object?>['1:2']),
      ('a number instead of a list', 3),
    ]) {
      test('locations with $name are []', () async {
        final GraphqlError error = await errorWith(<String, Object?>{
          'locations': locations,
        });
        expect(error.message, 'the error');
        expect(error.locations, isEmpty);
      });
    }

    test('good locations are kept', () async {
      final GraphqlError error = await errorWith(<String, Object?>{
        'locations': <Object?>[
          <String, Object?>{'line': 3, 'column': 4},
          <String, Object?>{'line': 5.0, 'column': 6},
        ],
      });
      expect(error.locations, const <SourceLocation>[
        SourceLocation(3, 4),
        SourceLocation(5, 6),
      ]);
    });
  });

  test('a 16 MiB + 1 body gives invalid-response', () async {
    // Valid JSON that would decode to data: only the size cap can make it invalid-response.
    final Uint8List body = Uint8List(maxResponseBytes + 1)
      ..fillRange(0, maxResponseBytes + 1, 0x61);
    final List<int> prefix = '{"data":{"x":"'.codeUnits;
    final List<int> suffix = '"}}'.codeUnits;
    body
      ..setRange(0, prefix.length, prefix)
      ..setRange(body.length - suffix.length, body.length, suffix);
    client.bytes(200, body);
    await expectLater(
      dataConnect.executeQuery('Op'),
      throwsA(_code('invalid-response')),
    );
  });

  group(
    'the transport closes the client it created and not an injected one',
    () {
      test('an injected client is not closed', () async {
        final MockRestClient injected = MockRestClient();
        final RestTransport transport = RestTransport(
          _config(httpClient: injected),
        );
        await transport.close();
        expect(injected.closeCount, 0);
      });

      test('an injected client is not closed by DataConnect.close', () async {
        await dataConnect.executeQuery('Op');
        await dataConnect.close();
        expect(client.closeCount, 0);
      });

      test('a client the transport created is closed once', () async {
        final MockRestClient created = MockRestClient();
        final RestTransport transport = http.runWithClient(
          () => RestTransport(_config()),
          () => created,
        );
        await transport.close();
        await transport.close();
        expect(created.closeCount, 1);
      });
    },
  );
}
