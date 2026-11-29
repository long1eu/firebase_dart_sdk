// The value rules, run as one table against both result decoders (gRPC `decodeStruct`, REST
// `decodeSuccessBody`) and both variable encoders (gRPC `encodeStruct`, the REST request body).
// The REST code is plain Dart, so the whole table runs on the VM; in a browser the checks that
// tell an `int` from a `double` are skipped, since JavaScript numbers cannot.
library;

import 'dart:convert';

import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart/flutterfire.dart'
    show nativeFromJson;
import 'package:firebase_data_connect_dart/src/proto/google/protobuf/index.dart'
    as pb;
import 'package:firebase_data_connect_dart/src/transport/grpc/struct_codec.dart';
import 'package:firebase_data_connect_dart/src/transport/rest/rest_decode.dart';
import 'package:firebase_data_connect_dart/src/transport/rest/rest_transport.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:firebase_data_connect_dart/src/value/json_values.dart';
import 'package:test/test.dart';

import 'support/fake_tokens.dart';
import 'support/fake_transport.dart';
import 'support/mock_rest.dart';

/// True when compiled to JavaScript, where `1.0 is int`.
const bool _onWeb = identical(0, 0.0);

const String? _numberTypeSkip = _onWeb
    ? 'JavaScript numbers do not tell int from double'
    : null;

const ConnectorConfig _connector = ConnectorConfig(
  location: 'us-central1',
  serviceId: 'svc',
  connector: 'conn',
);

/// 2^53 + 1 as an `int` on the VM (on the web it rounds to 2^53, still past the limit).
const int _overSafe = maxSafeInteger + 2;

/// 2^53 + 1 as the nearest double, 2^53: what a proto3 `Struct` holds.
const double _overSafeDouble = 9007199254740992.0;

/// The leading digits of 2^53 ± 1, which no error message may repeat.
const String _bigDigits = '900719925474099';

/// The data object [json] (a JSON object's text) as the REST decoder reads it in a 2xx body:
/// the data map, or null when the response is `invalid-response`.
Map<String, Object?>? _restData(String json) {
  final WireResult result = decodeSuccessBody(
    utf8.encode('{"data":$json,"errors":[]}'),
  );
  return switch (result) {
    WireResponse(:final Map<String, Object?>? data) => data,
    WireFailure(:final bool invalidResponse) =>
      invalidResponse ? null : fail('not an invalid-response failure'),
  };
}

/// The data object [struct] as the gRPC decoder reads it: the data map, or null when it throws
/// the [FormatException] that becomes `invalid-response`.
Map<String, Object?>? _grpcData(pb.Struct struct) {
  try {
    return decodeStruct(struct);
  } on FormatException {
    return null;
  }
}

/// A protobuf `Value` built by hand from a JSON value (independent of `encodeStruct`).
pb.Value _value(Object? json) {
  return switch (json) {
    null => pb.Value(nullValue: pb.NullValue.NULL_VALUE),
    bool() => pb.Value(boolValue: json),
    num() => pb.Value(numberValue: json.toDouble()),
    String() => pb.Value(stringValue: json),
    List<Object?>() => pb.Value(
      listValue: pb.ListValue(values: json.map(_value)),
    ),
    Map<String, Object?>() => pb.Value(structValue: _struct(json)),
    _ => throw ArgumentError('not JSON'),
  };
}

pb.Struct _struct(Map<String, Object?> json) {
  final pb.Struct struct = pb.Struct();
  json.forEach(
    (String key, Object? value) => struct.fields[key] = _value(value),
  );
  return struct;
}

/// A struct whose one field `x` holds the number [value].
pb.Struct _numberStruct(double value) =>
    pb.Struct()..fields['x'] = pb.Value(numberValue: value);

/// Maps nested [depth] deep (the outermost map is depth 1); with [lists], every other level is a
/// list holding the next level.
Object _nested(int depth, {bool lists = false}) {
  Object value = <String, Object?>{'leaf': 1};
  for (int level = depth - 1; level >= 1; level--) {
    value = lists && level.isEven
        ? <Object?>[value]
        : <String, Object?>{'a': value};
  }
  return value;
}

/// [_nested] as the outermost map, for variables and data.
Map<String, Object?> _nestedMap(int depth, {bool lists = false}) {
  final Object value = _nested(depth, lists: lists);
  return value is Map<String, Object?> ? value : <String, Object?>{'a': value};
}

/// A `DataConnect` over [transport].
DataConnect _dataConnect(FakeTransport transport) => DataConnect.test(
  newTestApp(),
  connector: _connector,
  transportFactory: transport.create,
);

Matcher _argumentErrorAt(String path) => isA<ArgumentError>()
    .having((ArgumentError e) => e.name, 'name', path)
    .having(
      (ArgumentError e) => e.toString(),
      'toString()',
      isNot(contains(_bigDigits)),
    );

void main() {
  group('results: numbers, on both decoders', () {
    test('2^53 - 1 written as a double reads as that int', () {
      expect(_grpcData(_numberStruct(9007199254740991.0)), <String, Object?>{
        'x': maxSafeInteger,
      });
      expect(_restData('{"x":9007199254740991.0}'), <String, Object?>{
        'x': maxSafeInteger,
      });
    });

    test('2^53 - 1 is an int', () {
      expect(_grpcData(_numberStruct(9007199254740991.0))!['x'], isA<int>());
      expect(_restData('{"x":9007199254740991.0}')!['x'], isA<int>());
      expect(_grpcData(_numberStruct(-9007199254740991.0)), <String, Object?>{
        'x': -maxSafeInteger,
      });
      expect(_restData('{"x":-9007199254740991.0}')!['x'], -maxSafeInteger);
    }, skip: _numberTypeSkip);

    test('2^53 + 1 (held as 2^53) stays a double', () {
      final Object? grpc = _grpcData(_numberStruct(_overSafeDouble))!['x'];
      final Object? rest = _restData('{"x":9007199254740993.0}')!['x'];
      final Object? negative = _restData('{"x":-9007199254740993.0}')!['x'];
      expect(grpc, _overSafeDouble);
      expect(rest, _overSafeDouble);
      expect(negative, -_overSafeDouble);
      expect(grpc, isA<double>());
      expect(rest, isA<double>());
      expect(negative, isA<double>());
    }, skip: _numberTypeSkip);

    test('-0.0 reads as int 0', () {
      final Object? grpc = _grpcData(_numberStruct(-0.0))!['x'];
      final Object? rest = _restData('{"x":-0.0}')!['x'];
      expect(grpc, 0);
      expect(rest, 0);
      expect(grpc, isA<int>());
      expect(rest, isA<int>());
    });

    test(
      'numbers: 3.0 on REST reads as int 3, as gRPC reads number_value 3',
      () {
        final Object? grpc = _grpcData(_numberStruct(3))!['x'];
        final Object? rest = _restData('{"x":3.0}')!['x'];
        expect(grpc, 3);
        expect(rest, 3);
        expect(grpc, isA<int>());
        expect(rest, isA<int>());
        expect(_restData('{"x":3}')!['x'], isA<int>());
      },
      skip: _numberTypeSkip,
    );

    test('a fraction stays a double', () {
      expect(_grpcData(_numberStruct(2.5)), <String, Object?>{'x': 2.5});
      expect(_restData('{"x":2.5}'), <String, Object?>{'x': 2.5});
    });

    test('integral Float through nativeFromJson<double>', () {
      final Object? grpc = _grpcData(_numberStruct(3))!['x'];
      final Object? rest = _restData('{"x":3.0}')!['x'];
      final double fromGrpc = nativeFromJson<double>(grpc);
      final double fromRest = nativeFromJson<double>(rest);
      expect(fromGrpc, 3.0);
      expect(fromRest, 3.0);
      expect(fromGrpc, isA<double>());
      expect(fromRest, isA<double>());
    });

    test('NaN is invalid-response', () {
      expect(_grpcData(_numberStruct(double.nan)), isNull);
      expect(_restData('{"x":NaN}'), isNull);
    });

    test('Infinity is invalid-response', () {
      expect(_grpcData(_numberStruct(double.infinity)), isNull);
      expect(_grpcData(_numberStruct(double.negativeInfinity)), isNull);
      // A JSON number too large for a double decodes as Infinity.
      expect(_restData('{"x":1e400}'), isNull);
      expect(_restData('{"x":-1e400}'), isNull);
      expect(_restData('{"x":Infinity}'), isNull);
    });

    test('a non-finite number nested in a list is invalid-response', () {
      expect(
        _grpcData(
          pb.Struct()
            ..fields['l'] = pb.Value(
              listValue: pb.ListValue(
                values: <pb.Value>[pb.Value(numberValue: double.nan)],
              ),
            ),
        ),
        isNull,
      );
      expect(_restData('{"l":[1,1e400]}'), isNull);
    });
  });

  group('results: shapes, on both decoders', () {
    test('unset Value reads as null, as NULL_VALUE does', () {
      final pb.Struct struct = pb.Struct()
        ..fields['unset'] = pb.Value()
        ..fields['null'] = pb.Value(nullValue: pb.NullValue.NULL_VALUE);
      expect(_grpcData(struct), <String, Object?>{'unset': null, 'null': null});
      expect(_restData('{"unset":null,"null":null}'), <String, Object?>{
        'unset': null,
        'null': null,
      });
    });

    test('every JSON kind reads the same on both decoders', () {
      const Map<String, Object?> data = <String, Object?>{
        's': 'text',
        'b': true,
        'n': null,
        'i': 7,
        'd': 0.5,
        'l': <Object?>[
          1,
          'two',
          <String, Object?>{'k': false},
        ],
        'm': <String, Object?>{'inner': <Object?>[]},
      };
      expect(_grpcData(_struct(data)), data);
      expect(_restData(jsonEncode(data)), data);
    });

    test('depth 100 reads on both decoders', () {
      final Map<String, Object?> data = _nestedMap(100);
      final Map<String, Object?> mixed = _nestedMap(100, lists: true);
      expect(_grpcData(_struct(data)), data);
      expect(_restData(jsonEncode(data)), data);
      expect(_grpcData(_struct(mixed)), mixed);
      expect(_restData(jsonEncode(mixed)), mixed);
    });

    test('depth 101 is invalid-response on both decoders', () {
      final Map<String, Object?> data = _nestedMap(101);
      final Map<String, Object?> mixed = _nestedMap(101, lists: true);
      expect(_grpcData(_struct(data)), isNull);
      expect(_restData(jsonEncode(data)), isNull);
      expect(_grpcData(_struct(mixed)), isNull);
      expect(_restData(jsonEncode(mixed)), isNull);
    });

    test('decoded maps are fresh: changing one changes no later read', () {
      final pb.Struct struct = _struct(<String, Object?>{
        'l': <Object?>[1],
      });
      final Map<String, Object?> first = decodeStruct(struct);
      (first['l']! as List<Object?>).add(2);
      expect(decodeStruct(struct), <String, Object?>{
        'l': <Object?>[1],
      });
    });
  });

  group('variables: checked before anything is sent', () {
    late FakeTransport transport;
    late DataConnect dataConnect;

    setUp(() {
      transport = FakeTransport();
      dataConnect = _dataConnect(transport);
    });

    tearDown(() => dataConnect.close());

    Future<void> expectRefused(
      Map<String, Object?> variables,
      String path,
    ) async {
      await expectLater(
        dataConnect.executeQuery('Op', variables: variables),
        throwsA(_argumentErrorAt(path)),
      );
      await expectLater(
        dataConnect.executeMutation('Op', variables: variables),
        throwsA(_argumentErrorAt(path)),
      );
      expect(transport.calls, isEmpty);
    }

    // On the web 2^53 + 1 is the double 2^53, which is allowed (see the 1e20 test).
    test('2^53 + 1 throws, naming the path and not the value', () async {
      await expectRefused(<String, Object?>{
        'items': <Object?>[
          <String, Object?>{},
          <String, Object?>{},
          <String, Object?>{},
          <String, Object?>{'count': _overSafe},
        ],
      }, 'variables.<key>[3].<key>');
    }, skip: _numberTypeSkip);

    test('-(2^53 + 1) throws', () async {
      await expectRefused(<String, Object?>{
        'n': -_overSafe,
      }, 'variables.<key>');
    }, skip: _numberTypeSkip);

    test('1e20 decoded from JSON is a finite double and is sent, on every '
        'platform', () async {
      // dart2js decodes 1e20 as an `int`; the VM and dart2wasm as a `double`.
      final Map<String, Object?> variables =
          jsonDecode('{"big": 1e20, "small": -1e20}') as Map<String, Object?>;

      await dataConnect.executeQuery('Op', variables: variables);

      final Map<String, Object?> sent = transport.calls.single.variables!;
      expect(sent['big'], 1e20);
      expect(sent['small'], -1e20);
    });

    test('2^53 - 1 and -(2^53 - 1) are sent', () async {
      await dataConnect.executeQuery(
        'Op',
        variables: <String, Object?>{
          'max': maxSafeInteger,
          'min': -maxSafeInteger,
        },
      );
      expect(transport.calls.single.variables, <String, Object?>{
        'max': maxSafeInteger,
        'min': -maxSafeInteger,
      });
    });

    test('-0.0 is sent', () async {
      await dataConnect.executeQuery(
        'Op',
        variables: <String, Object?>{'z': -0.0},
      );
      expect(transport.calls.single.variables, <String, Object?>{'z': 0});
    });

    test('NaN throws', () async {
      await expectRefused(<String, Object?>{
        'x': double.nan,
      }, 'variables.<key>');
    });

    test('Infinity throws', () async {
      await expectRefused(<String, Object?>{
        'l': <Object?>[double.infinity],
      }, 'variables.<key>[0]');
      await expectRefused(<String, Object?>{
        'x': double.negativeInfinity,
      }, 'variables.<key>');
    });

    test('non-string keys throw, naming the map', () async {
      await expectRefused(<String, Object?>{
        'm': <Object?, Object?>{1: 'one'},
      }, 'variables.<key>');
    });

    test('the error names no key: a map may be keyed by user data', () async {
      const String key = 'alice@example.com';
      final Map<String, Object?> variables = <String, Object?>{
        'byEmail': <String, Object?>{
          key: <Object?>[double.nan],
        },
      };
      await expectRefused(variables, 'variables.<key>.<key>[0]');
      for (final Future<Object?> Function() call
          in <Future<Object?> Function()>[
            () => dataConnect.executeQuery('Op', variables: variables),
            () => dataConnect.executeMutation('Op', variables: variables),
          ]) {
        await expectLater(
          call(),
          throwsA(
            isA<ArgumentError>().having(
              (ArgumentError e) => e.toString(),
              'toString()',
              allOf(isNot(contains(key)), isNot(contains('byEmail'))),
            ),
          ),
        );
      }
    });

    test('another type throws, naming the path', () async {
      await expectRefused(<String, Object?>{
        'when': DateTime.utc(2024),
      }, 'variables.<key>');
    });

    test('depth 100 is sent', () async {
      final Map<String, Object?> variables = _nestedMap(100, lists: true);
      await dataConnect.executeQuery('Op', variables: variables);
      expect(transport.calls.single.variables, variables);
    });

    test('depth 101 throws', () async {
      final Map<String, Object?> variables = _nestedMap(101);
      await expectLater(
        dataConnect.executeQuery('Op', variables: variables),
        throwsA(
          isA<ArgumentError>().having(
            (ArgumentError e) => e.name,
            'name',
            startsWith('variables.<key>.<key>'),
          ),
        ),
      );
      expect(transport.calls, isEmpty);
    });

    test('checkVariables gives a fresh map', () {
      final List<Object?> list = <Object?>[1];
      final Map<String, Object?> variables = <String, Object?>{'l': list};
      final Map<String, Object?> checked = checkVariables(variables);
      list.add(2);
      expect(checked, <String, Object?>{
        'l': <Object?>[1],
      });
    });
  });

  group('variables: the gRPC encoder', () {
    test('each JSON kind has its Value kind', () {
      final pb.Struct struct = encodeStruct(
        checkVariables(<String, Object?>{
          'null': null,
          'bool': true,
          'int': 7,
          'double': 0.5,
          'string': 's',
          'list': <Object?>[1, 'a'],
          'map': <String, Object?>{'k': false},
        }),
      );
      expect(struct.fields['null']!.whichKind(), pb.Value_Kind.nullValue);
      expect(struct.fields['null']!.nullValue, pb.NullValue.NULL_VALUE);
      expect(struct.fields['bool']!.boolValue, isTrue);
      expect(struct.fields['int']!.whichKind(), pb.Value_Kind.numberValue);
      expect(struct.fields['int']!.numberValue, 7.0);
      expect(struct.fields['double']!.numberValue, 0.5);
      expect(struct.fields['string']!.stringValue, 's');
      expect(struct.fields['list']!.listValue.values.map(_kindOf), <Object?>[
        pb.Value_Kind.numberValue,
        pb.Value_Kind.stringValue,
      ]);
      expect(struct.fields['map']!.structValue.fields['k']!.boolValue, isFalse);
    });

    test('2^53 - 1 and -0.0 are number_value as they are', () {
      final pb.Struct struct = encodeStruct(
        checkVariables(<String, Object?>{'max': maxSafeInteger, 'z': -0.0}),
      );
      expect(struct.fields['max']!.numberValue, 9007199254740991.0);
      expect(struct.fields['z']!.numberValue, 0.0);
      expect(struct.fields['z']!.numberValue.isNegative, isTrue);
    });

    test('depth 100 encodes and decodes back', () {
      final Map<String, Object?> variables = _nestedMap(100, lists: true);
      expect(decodeStruct(encodeStruct(checkVariables(variables))), variables);
    });
  });

  group('variables: the REST encoder', () {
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

    test('variables are the JSON of the checked map', () async {
      final Map<String, Object?> variables = <String, Object?>{
        'null': null,
        'bool': false,
        'max': maxSafeInteger,
        'min': -maxSafeInteger,
        'half': 0.5,
        'list': <Object?>['a', 1],
        'map': <String, Object?>{'k': 'v'},
      };
      await dataConnect.executeQuery('Op', variables: variables);
      final Object? body = client.requests.single.json;
      expect((body! as Map<String, Object?>)['variables'], variables);
    });

    test('depth 100 is sent', () async {
      final Map<String, Object?> variables = _nestedMap(100, lists: true);
      await dataConnect.executeMutation('Op', variables: variables);
      final Object? body = client.requests.single.json;
      expect((body! as Map<String, Object?>)['variables'], variables);
    });

    test('2^53 + 1 is refused before the request', () async {
      await expectLater(
        dataConnect.executeQuery(
          'Op',
          variables: <String, Object?>{'n': _overSafe},
        ),
        throwsA(_argumentErrorAt('variables.<key>')),
      );
      expect(client.requests, isEmpty);
    }, skip: _numberTypeSkip);

    test('1e20 decoded from JSON reaches the body as 1e20', () async {
      final Map<String, Object?> variables =
          jsonDecode('{"big": 1e20}') as Map<String, Object?>;

      await dataConnect.executeQuery('Op', variables: variables);

      final Object? body = client.requests.single.json;
      expect(
        ((body! as Map<String, Object?>)['variables']!
            as Map<String, Object?>)['big'],
        1e20,
      );
    });
  });
}

pb.Value_Kind _kindOf(pb.Value value) => value.whichKind();
