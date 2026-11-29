// GraphQL error extensions on both decoders (departure 12 of docs/data_connect_decisions.md), and
// `GraphqlError.errorCode`, `internal` when absent (departure 14).
library;

import 'dart:convert';

import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart/src/proto/google/protobuf/index.dart'
    as pb;
import 'package:firebase_data_connect_dart/src/proto/google/rpc/index.dart'
    as rpc;
import 'package:firebase_data_connect_dart/src/proto/index.dart' as pb;
import 'package:firebase_data_connect_dart/src/transport/grpc/struct_codec.dart';
import 'package:firebase_data_connect_dart/src/transport/rest/rest_decode.dart';
import 'package:firebase_data_connect_dart/src/transport/rest/rest_transport.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:test/test.dart';

import 'support/fake_tokens.dart';
import 'support/mock_rest.dart';

/// The emulator's answer to `CreateItem` without its required `$name` (emulator probe, REST
/// table row 40): HTTP 200 with every extension field at its default except `code`.
const String _missingVariableBody =
    '{"data":null, "errors":[{"message":"\$name (String) is missing", '
    '"locations":[], "path":null, "extensions":{"file":"", '
    '"code":"INVALID_ARGUMENT", "debugDetails":"", "resource":"", '
    '"warningLevel":"WARNING_LEVEL_UNKNOWN", "workarounds":[]}}], '
    '"extensions":null}';

/// The same error as the gRPC transport receives it: proto3 leaves the defaults out.
pb.GraphqlError _missingVariableMessage() => pb.GraphqlError(
  message: r'$name (String) is missing',
  extensions: pb.GraphqlErrorExtensions(code: rpc.Code.INVALID_ARGUMENT),
);

/// The single GraphQL error of the 2xx REST [body].
GraphqlError _restError(String body) {
  final WireResult result = decodeSuccessBody(utf8.encode(body));
  if (result is! WireResponse) {
    fail('the body was not read: $result');
  }
  return result.errors.single;
}

/// The single GraphQL error of a REST body whose error has [extensions] (raw JSON text).
GraphqlError _restErrorWith(String extensions) => _restError(
  '{"data":{},"errors":[{"message":"m","extensions":$extensions}]}',
);

/// The error [error] after the round trip through its wire bytes, as the gRPC transport reads it.
GraphqlError _grpcError(pb.GraphqlError error) =>
    decodeGraphqlError(pb.GraphqlError.fromBuffer(error.writeToBuffer()));

void main() {
  group("the emulator's missing-variable error", () {
    test('REST and gRPC give the same map and code', () {
      final GraphqlError rest = _restError(_missingVariableBody);
      final GraphqlError grpc = _grpcError(_missingVariableMessage());
      expect(rest.extensions, <String, Object?>{'code': 'INVALID_ARGUMENT'});
      expect(grpc.extensions, <String, Object?>{'code': 'INVALID_ARGUMENT'});
      expect(rest.errorCode, DataConnectExceptionCode.invalidArgument);
      expect(grpc.errorCode, DataConnectExceptionCode.invalidArgument);
      expect(rest.message, grpc.message);
      expect(rest.path, grpc.path);
      expect(rest.path, isEmpty);
      expect(rest.locations, grpc.locations);
      expect(rest.locations, isEmpty);
    });

    test(
      'through DataConnect over REST it is a partial-error with null data',
      () async {
        final MockRestClient client = MockRestClient()
          ..text(200, _missingVariableBody);
        final DataConnect dataConnect = DataConnect.test(
          newTestApp(),
          connector: const ConnectorConfig(
            location: 'us-central1',
            serviceId: 'svc',
            connector: 'conn',
          ),
          httpClient: client,
          transportFactory: RestTransport.new,
        );
        addTearDown(dataConnect.close);
        await expectLater(
          dataConnect.executeMutation('CreateItem'),
          throwsA(
            isA<DataConnectOperationException<Map<String, Object?>>>()
                .having(
                  (DataConnectException e) => e.code,
                  'code',
                  'partial-error',
                )
                .having(
                  (DataConnectOperationException<Map<String, Object?>> e) =>
                      e.rawData,
                  'rawData',
                  isNull,
                )
                .having(
                  (DataConnectOperationException<Map<String, Object?>> e) =>
                      e.data,
                  'data',
                  isNull,
                )
                .having(
                  (DataConnectOperationException<Map<String, Object?>> e) =>
                      e.errors.single.errorCode,
                  'errors.single.errorCode',
                  DataConnectExceptionCode.invalidArgument,
                ),
          ),
        );
      },
    );
  });

  group('absent code → internal', () {
    test('REST: no extensions, empty, null, OK, 0 or an unknown name', () {
      expect(
        _restError('{"data":{},"errors":[{"message":"m"}]}').errorCode,
        DataConnectExceptionCode.internal,
      );
      for (final String extensions in <String>[
        'null',
        '{}',
        '"text"',
        '{"code":null}',
        '{"code":"OK"}',
        '{"code":0}',
        '{"code":"not_found"}',
        '{"code":17}',
        '{"code":2.5}',
      ]) {
        final GraphqlError error = _restErrorWith(extensions);
        expect(
          error.errorCode,
          DataConnectExceptionCode.internal,
          reason: extensions,
        );
      }
    });

    test('gRPC: no extensions, or extensions at their defaults', () {
      expect(
        _grpcError(pb.GraphqlError(message: 'm')).errorCode,
        DataConnectExceptionCode.internal,
      );
      final GraphqlError defaults = _grpcError(
        pb.GraphqlError(
          message: 'm',
          extensions: pb.GraphqlErrorExtensions(code: rpc.Code.OK),
        ),
      );
      expect(defaults.errorCode, DataConnectExceptionCode.internal);
      expect(defaults.extensions, isEmpty);
    });

    test('a present code is its kebab name on both decoders', () {
      expect(
        _restErrorWith('{"code":"NOT_FOUND"}').errorCode,
        DataConnectExceptionCode.notFound,
      );
      expect(
        _restErrorWith('{"code":5}').errorCode,
        DataConnectExceptionCode.notFound,
      );
      expect(
        _restErrorWith('{"code":16.0}').errorCode,
        DataConnectExceptionCode.unauthenticated,
      );
      expect(
        _grpcError(
          pb.GraphqlError(
            message: 'm',
            extensions: pb.GraphqlErrorExtensions(code: rpc.Code.NOT_FOUND),
          ),
        ).errorCode,
        DataConnectExceptionCode.notFound,
      );
      expect(
        _grpcError(
          pb.GraphqlError(
            message: 'm',
            extensions: pb.GraphqlErrorExtensions(
              code: rpc.Code.UNAUTHENTICATED,
            ),
          ),
        ).errorCode,
        DataConnectExceptionCode.unauthenticated,
      );
    });
  });

  group('the six known keys', () {
    test('REST drops each default, as gRPC omits it', () {
      final GraphqlError rest = _restErrorWith(
        '{"file":"","code":"OK","debugDetails":"","resource":"",'
        '"warningLevel":"WARNING_LEVEL_UNKNOWN","workarounds":[]}',
      );
      expect(rest.extensions, isEmpty);
      expect(
        _restErrorWith(
          '{"file":null,"code":null,"debugDetails":null,"resource":null,'
          '"warningLevel":0,"workarounds":null}',
        ).extensions,
        isEmpty,
      );
    });

    test('values that are not defaults give the same map on both decoders', () {
      final GraphqlError rest = _restErrorWith(
        '{"file":"connector.gql","code":"PERMISSION_DENIED",'
        '"debugDetails":"details","resource":"items",'
        '"warningLevel":"REQUIRE_ACK",'
        '"workarounds":[{"description":"d","reason":"r","replace":"x"}]}',
      );
      final GraphqlError grpc = _grpcError(
        pb.GraphqlError(
          message: 'm',
          extensions: pb.GraphqlErrorExtensions(
            file: 'connector.gql',
            code: rpc.Code.PERMISSION_DENIED,
            debugDetails: 'details',
            resource: 'items',
            warningLevel: pb.WarningLevel.REQUIRE_ACK,
            workarounds: <pb.Workaround>[
              pb.Workaround(description: 'd', reason: 'r', replace: 'x'),
            ],
          ),
        ),
      );
      const Map<String, Object?> expected = <String, Object?>{
        'file': 'connector.gql',
        'code': 'PERMISSION_DENIED',
        'debugDetails': 'details',
        'resource': 'items',
        'warningLevel': 'REQUIRE_ACK',
        'workarounds': <Object?>[
          <String, Object?>{'description': 'd', 'reason': 'r', 'replace': 'x'},
        ],
      };
      expect(rest.extensions, expected);
      expect(grpc.extensions, expected);
      expect(rest.errorCode, DataConnectExceptionCode.permissionDenied);
      expect(grpc.errorCode, DataConnectExceptionCode.permissionDenied);
    });

    test('gRPC path and locations read as REST reads them', () {
      final GraphqlError grpc = _grpcError(
        pb.GraphqlError(
          message: 'm',
          path: pb.ListValue(
            values: <pb.Value>[
              pb.Value(stringValue: 'items'),
              pb.Value(numberValue: 2),
            ],
          ),
          locations: <pb.SourceLocation>[pb.SourceLocation(line: 3, column: 4)],
        ),
      );
      final GraphqlError rest = _restError(
        '{"data":{},"errors":[{"message":"m","path":["items",2],'
        '"locations":[{"line":3,"column":4}]}]}',
      );
      expect(grpc.path, <GraphqlPathSegment>[
        const GraphqlFieldSegment('items'),
        const GraphqlIndexSegment(2),
      ]);
      expect(rest.path, grpc.path);
      expect(grpc.locations, const <SourceLocation>[SourceLocation(3, 4)]);
      expect(rest.locations, grpc.locations);
    });

    test('a bad gRPC path gives [] and keeps the error', () {
      for (final pb.Value bad in <pb.Value>[
        pb.Value(numberValue: -1),
        pb.Value(numberValue: 1.5),
        pb.Value(boolValue: true),
        pb.Value(nullValue: pb.NullValue.NULL_VALUE),
        pb.Value(structValue: pb.Struct()),
      ]) {
        final GraphqlError error = _grpcError(
          pb.GraphqlError(
            message: 'kept',
            path: pb.ListValue(
              values: <pb.Value>[
                pb.Value(stringValue: 'a'),
                bad,
              ],
            ),
          ),
        );
        expect(error.message, 'kept');
        expect(error.path, isEmpty, reason: '$bad');
      }
    });
  });

  group('unknown key, web only', () {
    test('REST keeps a key newer than the protos, with its value', () {
      final GraphqlError rest = _restErrorWith(
        '{"code":"INVALID_ARGUMENT","newKey":{"a":[1]},"other":"","none":null}',
      );
      expect(rest.extensions, <String, Object?>{
        'code': 'INVALID_ARGUMENT',
        'newKey': <String, Object?>{
          'a': <Object?>[1],
        },
        'other': '',
        'none': null,
      });
    });

    test('gRPC drops a field newer than the copied protos', () {
      // GraphqlErrorExtensions with code INVALID_ARGUMENT, then field 99 (length-delimited "x"),
      // which the copied protos do not declare.
      final List<int> extensionBytes = <int>[
        ...pb.GraphqlErrorExtensions(
          code: rpc.Code.INVALID_ARGUMENT,
        ).writeToBuffer(),
        0x9a, 0x06, 0x01, 0x78, // tag (99 << 3 | 2), length 1, 'x'
      ];
      final pb.GraphqlErrorExtensions extensions =
          pb.GraphqlErrorExtensions.fromBuffer(extensionBytes);
      expect(extensions.unknownFields.hasField(99), isTrue);
      final GraphqlError grpc = _grpcError(
        pb.GraphqlError(message: 'm', extensions: extensions),
      );
      expect(grpc.extensions, <String, Object?>{'code': 'INVALID_ARGUMENT'});
      expect(grpc.errorCode, DataConnectExceptionCode.invalidArgument);
    });
  });
}
