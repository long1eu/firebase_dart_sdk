// The value encoding of requests (§5.5) and the value decoding of responses, details and stream
// events (§5.6), through the public API: what a call sends and what it returns. Runs on the VM,
// dart2js and dart2wasm; rows that differ by platform say so.
import 'dart:convert';
import 'dart:typed_data';

import 'package:cloud_functions_dart/cloud_functions_dart.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';

/// True on dart2js, where `int` and `double` are both JavaScript numbers.
const bool _jsNumbers = identical(0, 0.0);

const String _int64Type = 'type.googleapis.com/google.protobuf.Int64Value';
const String _uint64Type = 'type.googleapis.com/google.protobuf.UInt64Value';

const String _jsonTypes =
    'use JSON types (null, bool, num, String, List, Map<String, …>).';

const String _notJson =
    'Response is not valid JSON. A non-finite number such as NaN, which a Python function can '
    'send, is one cause.';

const String _invalidValue = 'Response contains an invalid value.';

const String _tooDeep = 'Response is nested more than 512 levels deep.';

FirebaseFunctions _functionsOn(FakeServer server) {
  final FirebaseFunctions functions = FirebaseFunctions.test(
    testApp(),
    httpClient: server,
  );
  addTearDown(functions.close);
  return functions;
}

HttpsCallable _callableOn(FakeServer server) =>
    _functionsOn(server).httpsCallable('f');

/// A callable whose server is never reached: for values the encoder refuses.
HttpsCallable _unreachable() => _callableOn(FakeServer());

/// The body a call with [data] sends.
Future<String> _sentBody(Object? data) async {
  final FakeServer server = FakeServer(answer: ScriptedAnswer.result(null));
  await _callableOn(server).call(data: data);
  return server.requests.single.body;
}

/// The JSON text of [data] in the body a call sends: the body without `{"data":` and `}`.
Future<String> _sentValue(Object? data) async {
  final String body = await _sentBody(data);
  expect(body, startsWith('{"data":'));
  expect(body, endsWith('}'));
  return body.substring('{"data":'.length, body.length - 1);
}

/// The result of a call answered with HTTP [status] and the JSON [body] text.
Future<Object?> _resultOf(String body, {int status = 200}) async {
  final FakeServer server = FakeServer(
    answer: ScriptedAnswer.text(body, status: status, headers: jsonHeaders),
  );
  final HttpsCallableResult result = await _callableOn(server).call();
  return result.data;
}

/// The exception of a call answered with HTTP [status] and the JSON [body] text.
Future<FirebaseFunctionsException> _errorOf(
  String body, {
  int status = 200,
}) async {
  final FakeServer server = FakeServer(
    answer: ScriptedAnswer.text(body, status: status, headers: jsonHeaders),
  );
  try {
    await _callableOn(server).call();
  } on FirebaseFunctionsException catch (error) {
    return error;
  }
  fail('the call did not fail');
}

/// The events of a stream answered with the SSE [text], as `['message' | 'result', data]`
/// lists, and the error that ended it, if any.
Future<({List<List<Object?>> events, Object? error})> _streamOf(
  String text,
) async {
  final FakeServer server = FakeServer(answer: ScriptedAnswer.sse(text));
  final List<List<Object?>> events = <List<Object?>>[];
  Object? error;
  await _callableOn(server)
      .stream()
      .handleError((Object e) => error = e)
      .forEach(
        (CallableStreamEvent event) => events.add(switch (event) {
          CallableMessage(:final Object? data) => <Object?>['message', data],
          CallableResult(:final Object? data) => <Object?>['result', data],
        }),
      );
  return (events: events, error: error);
}

Matcher _argumentError(Object? message) => isA<ArgumentError>().having(
  (ArgumentError e) => e.message,
  'message',
  message,
);

Matcher _internal(String message, {int? httpStatus = 200}) =>
    isA<FirebaseFunctionsException>()
        .having((FirebaseFunctionsException e) => e.code, 'code', 'internal')
        .having((FirebaseFunctionsException e) => e.message, 'message', message)
        .having(
          (FirebaseFunctionsException e) => e.httpStatus,
          'httpStatus',
          httpStatus,
        )
        .having((FirebaseFunctionsException e) => e.details, 'details', isNull);

/// A wrapper `{"@type": type, "value": value}` as JSON text.
String _wrapper(String type, Object? value) =>
    jsonEncode(<String, Object?>{'@type': type, 'value': value});

/// [leaf] inside [depth] lists.
Object? _nestedLists(int depth, [Object? leaf = 1]) {
  Object? value = leaf;
  for (int i = 0; i < depth; i++) {
    value = <Object?>[value];
  }
  return value;
}

/// The JSON text of [leaf] inside [depth] lists.
String _nestedText(int depth, [String leaf = '1']) =>
    '${'[' * depth}$leaf${']' * depth}';

/// How many lists [value] nests: its depth.
int _depthOf(Object? value) {
  int depth = 0;
  Object? current = value;
  while (current is List<Object?>) {
    depth++;
    current = current.single;
  }
  return depth;
}

void main() {
  group('every row of §5.5', () {
    test('null', () async {
      expect(await _sentValue(null), 'null');
      expect(await _sentBody(null), '{"data":null}');
    });

    test('bool', () async {
      expect(await _sentValue(true), 'true');
      expect(await _sentValue(false), 'false');
    });

    test('String', () async {
      expect(await _sentValue('a"b\\c\n'), r'"a\"b\\c\n"');
      expect(await _sentValue('héllo 😀'), '"héllo 😀"');
      expect(await _sentValue(''), '""');
    });

    test('num that is NaN or infinite', () {
      for (final double value in <double>[
        double.nan,
        double.infinity,
        double.negativeInfinity,
      ]) {
        expect(
          () => _unreachable().call(data: value),
          throwsA(_argumentError('Cannot encode a non-finite number at data.')),
          reason: '$value',
        );
      }
    });

    test(
      'finite whole double below 1e21, or -0.0, as integer digits',
      () async {
        expect(await _sentValue(1.0), '1');
        expect(await _sentValue(-0.0), '0');
        expect(await _sentValue(-3.0), '-3');
        expect(await _sentValue(9007199254740992.0), '9007199254740992');
        expect(await _sentValue(1e20), '100000000000000000000');
      },
    );

    test('any other num through jsonEncode', () async {
      expect(await _sentValue(0), '0');
      expect(await _sentValue(42), '42');
      expect(await _sentValue(-7), '-7');
      expect(await _sentValue(2.5), '2.5');
      expect(await _sentValue(-0.125), '-0.125');
      expect(await _sentValue(1e21), '1e+21');
      expect(await _sentValue(1e-7), '1e-7');
    });

    test('List, typed data included', () async {
      expect(await _sentValue(<Object?>[]), '[]');
      expect(
        await _sentValue(<Object?>[1, 'a', null, true, 1.5]),
        '[1,"a",null,true,1.5]',
      );
      expect(
        await _sentValue(Uint8List.fromList(<int>[1, 2, 255])),
        '[1,2,255]',
      );
      expect(
        await _sentValue(Float64List.fromList(<double>[1.5, 2.0])),
        '[1.5,2]',
      );
      expect(await _sentValue(Int32List.fromList(<int>[-1, 0])), '[-1,0]');
    });

    test('Map with only String keys', () async {
      expect(await _sentValue(<String, Object?>{}), '{}');
      expect(
        await _sentValue(<String, Object?>{
          'a': 1,
          'b': <String, int>{'c': 2},
          'd': <int>[3],
        }),
        '{"a":1,"b":{"c":2},"d":[3]}',
      );
      expect(
        await _sentValue(<String, Object?>{'k"ey': 'v'}),
        r'{"k\"ey":"v"}',
      );
    });

    test('a non-String key', () {
      expect(
        () => _unreachable().call(data: <Object?, Object?>{1: 'a'}),
        throwsA(_argumentError('Map keys must be strings at data.')),
      );
      expect(
        () => _unreachable().call(
          data: <String, Object?>{
            'm': <Object?, Object?>{'ok': 1, null: 2},
          },
        ),
        throwsA(_argumentError('Map keys must be strings at data.m.')),
      );
    });

    test('anything else', () {
      final Map<String, Object> others = <String, Object>{
        'DateTime': DateTime.utc(2020),
        'BigInt': BigInt.one,
        'Set': <int>{1},
        'Iterable': Iterable<int>.generate(2),
        'Object': Object(),
        'Duration': Duration.zero,
      };
      for (final MapEntry<String, Object> other in others.entries) {
        expect(
          () => _unreachable().call(data: <String, Object?>{'x': other.value}),
          throwsA(
            _argumentError(
              'Cannot encode a ${other.value.runtimeType} at data.x; $_jsonTypes',
            ),
          ),
          reason: other.key,
        );
      }
    });

    test('nesting deeper than 512 containers', () {
      expect(
        () => _unreachable().call(data: _nestedLists(513)),
        throwsA(_argumentError('Data is nested more than 512 levels deep.')),
      );
    });
  });

  test(
    'whole doubles, fractions and exponent forms have the bytes of JSON.stringify',
    () async {
      // The same bytes on the VM, dart2js and dart2wasm.
      expect(
        await _sentValue(<double>[
          1.0,
          -0.0,
          2.5,
          9007199254740992.0,
          1e20,
          1e21,
          1e-7,
        ]),
        '[1,0,2.5,9007199254740992,100000000000000000000,1e+21,1e-7]',
      );
    },
  );

  test(
    '2^63 − 1 and −2^63 are sent as exact digits on int64 platforms',
    () async {
      final int max = int.parse('9223372036854775807');
      final int min = int.parse('-9223372036854775808');
      expect(
        await _sentValue(<int>[max, min, int.parse('9007199254740993')]),
        '[9223372036854775807,-9223372036854775808,9007199254740993]',
      );
    },
    skip: _jsNumbers ? 'int is a JavaScript number on dart2js' : false,
  );

  test('no @type in any request', () async {
    final String body = await _sentBody(<String, Object?>{
      'int': 42,
      'negative': -42,
      'big': 9007199254740992,
      'double': 2.5,
      'whole': 3.0,
      'list': <Object?>[
        1,
        2.0,
        <String, Object?>{'n': 7},
      ],
      'typed': Uint8List.fromList(<int>[1]),
    });
    expect(body, isNot(contains('@type')));
    expect(body, isNot(contains('Int64Value')));
    expect(
      body,
      '{"data":{"int":42,"negative":-42,"big":9007199254740992,"double":2.5,"whole":3,'
      '"list":[1,2,{"n":7}],"typed":[1]}}',
    );
  });

  test('NaN and infinities are refused, also double.infinity nested', () {
    // On dart2js double.infinity passes `is int`; the check comes first.
    expect(
      () => _unreachable().call(
        data: <String, Object?>{
          'a': <Object?>[1, double.infinity],
        },
      ),
      throwsA(
        _argumentError('Cannot encode a non-finite number at data.a[1].'),
      ),
    );
    expect(
      () => _unreachable().call(
        data: <Object?>[
          0,
          <String, Object?>{'n': double.nan},
        ],
      ),
      throwsA(
        _argumentError('Cannot encode a non-finite number at data[1].n.'),
      ),
    );
    expect(
      () => _unreachable().call(data: double.negativeInfinity),
      throwsA(_argumentError('Cannot encode a non-finite number at data.')),
    );
  });

  test('DateTime refused', () {
    final DateTime value = DateTime.utc(2024, 5, 6);
    expect(
      () => _unreachable().call(
        data: <String, Object?>{
          'items': <Object?>[
            0,
            1,
            2,
            <String, Object?>{'when': value},
          ],
        },
      ),
      throwsA(
        _argumentError(
          'Cannot encode a ${value.runtimeType} at data.items[3].when; $_jsonTypes',
        ),
      ),
    );
  });

  test('Set and BigInt refused with the path', () {
    final Set<String> set = <String>{'a'};
    final BigInt big = BigInt.parse('123456789012345678901234567890');
    expect(
      () => _unreachable().call(data: <Object?>[set]),
      throwsA(
        _argumentError(
          'Cannot encode a ${set.runtimeType} at data[0]; $_jsonTypes',
        ),
      ),
    );
    expect(
      () => _unreachable().call(data: <String, Object?>{'n': big}),
      throwsA(
        _argumentError(
          'Cannot encode a ${big.runtimeType} at data.n; $_jsonTypes',
        ),
      ),
    );
    expect(
      () => _unreachable().call(data: set),
      throwsA(
        _argumentError(
          'Cannot encode a ${set.runtimeType} at data; $_jsonTypes',
        ),
      ),
    );
  });

  test('a path never repeats a key that is not short plain text', () {
    final DateTime value = DateTime.utc(2024);
    final String long = 'k' * 41;
    for (final String key in <String>[
      'alice@example.com',
      long,
      'a b',
      'tab\t',
    ]) {
      expect(
        () => _unreachable().call(data: <String, Object?>{key: value}),
        throwsA(
          _argumentError(
            'Cannot encode a ${value.runtimeType} at data.<key>; $_jsonTypes',
          ),
        ),
        reason: key,
      );
    }
    expect(
      () => _unreachable().call(data: <String, Object?>{'k' * 40: value}),
      throwsA(
        _argumentError(
          'Cannot encode a ${value.runtimeType} at data.${'k' * 40}; $_jsonTypes',
        ),
      ),
    );
  });

  test('non-string key', () {
    expect(
      () => _unreachable().call(data: <Object?, Object?>{1.5: 'a'}),
      throwsA(_argumentError('Map keys must be strings at data.')),
    );
    expect(
      () => _unreachable().call(
        data: <Object?>[
          <Object?, Object?>{true: 1},
        ],
      ),
      throwsA(_argumentError('Map keys must be strings at data[0].')),
    );
  });

  test('depth 512 ok, 513 refused, when encoding', () async {
    expect(await _sentValue(_nestedLists(512)), _nestedText(512));
    Object? maps = 1;
    for (int i = 0; i < 512; i++) {
      maps = <String, Object?>{'m': maps};
    }
    expect(await _sentValue(maps), '${'{"m":' * 512}1${'}' * 512}');
    expect(
      () => _unreachable().call(data: _nestedLists(513)),
      throwsA(_argumentError('Data is nested more than 512 levels deep.')),
    );
    expect(
      () => _unreachable().call(data: <String, Object?>{'m': maps}),
      throwsA(_argumentError('Data is nested more than 512 levels deep.')),
    );
  });

  test(
    'depth 512 ok, 513 refused, when decoding: the value counts, not the envelope',
    () async {
      // A 512-level value inside {"result": …} passes; 513 is refused.
      expect(_depthOf(await _resultOf('{"result":${_nestedText(512)}}')), 512);
      expect(
        await _errorOf('{"result":${_nestedText(513)}}'),
        _internal(_tooDeep),
      );
      // In `details`, also inside the list form of the envelope (three levels around the value).
      final FirebaseFunctionsException deepest = await _errorOf(
        '[{"error":{"status":"NOT_FOUND","message":"m","details":${_nestedText(512)}}}]',
        status: 404,
      );
      expect(deepest.code, 'not-found');
      expect(_depthOf(deepest.details), 512);
      expect(
        await _errorOf(
          '[{"error":{"status":"NOT_FOUND","message":"m","details":${_nestedText(513)}}}]',
          status: 404,
        ),
        _internal(_tooDeep, httpStatus: 404),
      );
      expect(
        await _errorOf(
          '{"error":{"status":"NOT_FOUND","message":"m","details":${_nestedText(513)}}}',
          status: 404,
        ),
        _internal(_tooDeep, httpStatus: 404),
      );
      // In stream events.
      final ({List<List<Object?>> events, Object? error}) ok = await _streamOf(
        'data: {"message":${_nestedText(512)}}\n\ndata: {"result":${_nestedText(512)}}\n\n',
      );
      expect(ok.error, isNull);
      expect(
        <int>[for (final List<Object?> event in ok.events) _depthOf(event[1])],
        <int>[512, 512],
      );
      final ({List<List<Object?>> events, Object? error}) deep =
          await _streamOf('data: {"result":${_nestedText(513)}}\n\n');
      expect(deep.events, isEmpty);
      expect(deep.error, _internal(_tooDeep));
    },
  );

  test('a body nested far too deep is refused before it is decoded', () async {
    // The depth scan (exceedsJsonDepth) runs first, so the decoder never recurses this deep.
    expect(
      await _errorOf('{"result":${_nestedText(200000)}}'),
      _internal(_tooDeep),
    );
    expect(
      await _errorOf(_nestedText(200000), status: 500),
      _internal(_tooDeep, httpStatus: 500),
    );
  });

  test('cyclic list refused', () {
    final List<Object?> cycle = <Object?>[];
    cycle.add(cycle);
    expect(
      () => _unreachable().call(data: cycle),
      throwsA(_argumentError('Data is nested more than 512 levels deep.')),
    );
    final Map<String, Object?> map = <String, Object?>{};
    map['self'] = map;
    expect(
      () => _unreachable().call(data: map),
      throwsA(_argumentError('Data is nested more than 512 levels deep.')),
    );
  });

  group('decode: each wrapper in its own body', () {
    test('Int64 string value', () async {
      expect(await _resultOf('{"result":${_wrapper(_int64Type, '42')}}'), 42);
      expect(await _resultOf('{"result":${_wrapper(_int64Type, '-7')}}'), -7);
      expect(await _resultOf('{"result":${_wrapper(_int64Type, '0')}}'), 0);
      expect(
        await _resultOf(
          '{"result":${_wrapper(_int64Type, '9007199254740991')}}',
        ),
        9007199254740991,
      );
      expect(await _resultOf('{"result":${_wrapper(_uint64Type, '12')}}'), 12);
      expect(
        await _resultOf(
          '{"result":{"a":${_wrapper(_int64Type, '1')},"b":[${_wrapper(_uint64Type, '2')}]}}',
        ),
        <String, Object?>{
          'a': 1,
          'b': <Object?>[2],
        },
      );
    });

    test(
      'Int64 and UInt64 at the edges of 64 bits on int64 platforms',
      () async {
        expect(
          await _resultOf(
            '{"result":${_wrapper(_int64Type, '9223372036854775807')}}',
          ),
          int.parse('9223372036854775807'),
        );
        expect(
          await _resultOf(
            '{"result":${_wrapper(_int64Type, '-9223372036854775808')}}',
          ),
          int.parse('-9223372036854775808'),
        );
        expect(
          await _resultOf(
            '{"result":${_wrapper(_uint64Type, '9223372036854775807')}}',
          ),
          int.parse('9223372036854775807'),
        );
        expect(
          await _resultOf(
            '{"result":${_wrapper(_int64Type, '9007199254740993')}}',
          ),
          int.parse('9007199254740993'),
        );
      },
      skip: _jsNumbers ? 'int is a JavaScript number on dart2js' : false,
    );

    test('a numeric value is internal', () async {
      expect(
        await _errorOf('{"result":${_wrapper(_int64Type, 42)}}'),
        _internal(_invalidValue),
      );
      expect(
        await _errorOf('{"result":${_wrapper(_uint64Type, 42)}}'),
        _internal(_invalidValue),
      );
    });

    test('"abc", "+1", 21 digits, UInt64 2^63 are internal', () async {
      for (final String body in <String>[
        _wrapper(_int64Type, 'abc'),
        _wrapper(_int64Type, '+1'),
        _wrapper(_int64Type, '123456789012345678901'),
        _wrapper(_int64Type, ''),
        _wrapper(_int64Type, ' 1'),
        _wrapper(_int64Type, '1.0'),
        _wrapper(_int64Type, '9223372036854775808'),
        _wrapper(_int64Type, '-9223372036854775809'),
        _wrapper(_int64Type, null),
        _wrapper(_uint64Type, '9223372036854775808'),
        _wrapper(_uint64Type, '18446744073709551615'),
        _wrapper(_uint64Type, '-1'),
        '{"@type":"$_int64Type"}',
      ]) {
        expect(
          await _errorOf('{"result":$body}'),
          _internal(_invalidValue),
          reason: body,
        );
      }
    });

    test('2^53 + 1 is internal on dart2js', () async {
      for (final String body in <String>[
        _wrapper(_int64Type, '9007199254740992'),
        _wrapper(_int64Type, '-9007199254740992'),
        _wrapper(_uint64Type, '9007199254740993'),
        _wrapper(_int64Type, '9223372036854775807'),
      ]) {
        expect(
          await _errorOf('{"result":$body}'),
          _internal(_invalidValue),
          reason: body,
        );
      }
      expect(
        await _resultOf(
          '{"result":${_wrapper(_int64Type, '-9007199254740991')}}',
        ),
        -9007199254740991,
      );
    }, skip: _jsNumbers ? false : 'dart2js only');
  });

  test('unknown @type kept', () async {
    const String other = 'type.googleapis.com/google.protobuf.StringValue';
    expect(
      await _resultOf('{"result":{"@type":"$other","value":"9"}}'),
      <String, Object?>{'@type': other, 'value': '9'},
    );
    // The type URL is compared exactly.
    expect(
      await _resultOf(
        '{"result":{"@type":"google.protobuf.Int64Value","value":"9"}}',
      ),
      <String, Object?>{'@type': 'google.protobuf.Int64Value', 'value': '9'},
    );
    expect(
      await _resultOf('{"result":{"@type":7,"value":"9"}}'),
      <String, Object?>{'@type': 7, 'value': '9'},
    );
  });

  test('wrapper in details', () async {
    final FirebaseFunctionsException error = await _errorOf(
      '{"error":{"status":"NOT_FOUND","message":"m",'
      '"details":{"n":${_wrapper(_int64Type, '42')},"l":[${_wrapper(_uint64Type, '7')}]}}}',
      status: 404,
    );
    expect(error.code, 'not-found');
    expect(error.details, <String, Object?>{
      'n': 42,
      'l': <Object?>[7],
    });
    expect(
      await _errorOf(
        '{"error":{"status":"NOT_FOUND","message":"m","details":${_wrapper(_int64Type, 'x')}}}',
        status: 404,
      ),
      _internal(_invalidValue, httpStatus: 404),
    );
  });

  test('wrapper in stream events', () async {
    final ({List<List<Object?>> events, Object? error}) stream =
        await _streamOf(
          'data: {"message":${_wrapper(_int64Type, '5')}}\n\n'
          'data: {"message":{"n":${_wrapper(_uint64Type, '6')}}}\n\n'
          'data: {"result":[${_wrapper(_int64Type, '-7')}]}\n\n',
        );
    expect(stream.error, isNull);
    expect(stream.events, <List<Object?>>[
      <Object?>['message', 5],
      <Object?>[
        'message',
        <String, Object?>{'n': 6},
      ],
      <Object?>[
        'result',
        <Object?>[-7],
      ],
    ]);
    final ({List<List<Object?>> events, Object? error}) bad = await _streamOf(
      'data: {"message":1}\n\ndata: {"message":${_wrapper(_int64Type, 'abc')}}\n\n'
      'data: {"result":2}\n\n',
    );
    expect(bad.events, <List<Object?>>[
      <Object?>['message', 1],
    ]);
    expect(bad.error, _internal(_invalidValue));
    final ({List<List<Object?>> events, Object? error})
    inError = await _streamOf(
      'data: {"error":{"status":"ABORTED","message":"m","details":${_wrapper(_int64Type, '3')}}}\n\n',
    );
    expect(inError.events, isEmpty);
    expect(
      inError.error,
      isA<FirebaseFunctionsException>()
          .having((FirebaseFunctionsException e) => e.code, 'code', 'aborted')
          .having((FirebaseFunctionsException e) => e.details, 'details', 3),
    );
  });

  test(
    '[3, 3.0, -0.0] decode as int, double, double on int64 platforms',
    () async {
      final List<Object?> values =
          (await _resultOf('{"result":[3,3.0,-0.0]}'))! as List<Object?>;
      expect(values[0], isA<int>());
      expect(values[0], 3);
      expect(values[1], isA<double>());
      expect(values[1], 3.0);
      expect(values[2], isA<double>());
      expect((values[2]! as double).isNegative, isTrue);
    },
    skip: _jsNumbers ? 'int and double are one type on dart2js' : false,
  );

  test(
    '2**70 and 18446744073709551615 as raw literals decode as rounded doubles',
    () async {
      final List<Object?> values =
          (await _resultOf(
                '{"result":[1180591620717411303424,18446744073709551615]}',
              ))!
              as List<Object?>;
      expect(values[0], isA<double>());
      expect(values[0], 1180591620717411303424.0);
      expect(values[1], isA<double>());
      expect(values[1], 18446744073709551616.0);
    },
  );

  test('bare NaN and -Infinity give the "not valid JSON" message', () async {
    expect(await _errorOf('{"result":{"x":NaN}}'), _internal(_notJson));
    expect(await _errorOf('{"result":-Infinity}'), _internal(_notJson));
    expect(await _errorOf('{"result":Infinity}'), _internal(_notJson));
  });

  test('the string "NaN" inside a value decodes', () async {
    expect(
      await _resultOf('{"result":{"x":"NaN","y":["Infinity"]}}'),
      <String, Object?>{
        'x': 'NaN',
        'y': <Object?>['Infinity'],
      },
    );
  });

  test('decoded maps and lists have the types of the documentation', () async {
    final Object? value = await _resultOf(
      '{"result":{"m":{"a":[1,"b",null,true,{}]}}}',
    );
    expect(value, isA<Map<String, Object?>>());
    final Object? inner = (value! as Map<String, Object?>)['m'];
    expect(inner, isA<Map<String, Object?>>());
    final Object? list = (inner! as Map<String, Object?>)['a'];
    expect(list, isA<List<Object?>>());
    expect(list, <Object?>[1, 'b', null, true, <String, Object?>{}]);
  });
}
