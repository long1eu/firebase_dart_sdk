// Streaming callables (§5.10): framing, events, error frames, timeouts, caps, cancellation and
// the request, against the server as the probe measured it.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';

import 'package:cloud_functions_dart/cloud_functions_dart.dart';
import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

import '../../../firebase_core/_firebase_transport_dart/test/sse_cases.dart';
import 'support/fakes.dart';

const String _invalidEvent = 'The server sent an event that is not valid JSON.';
const String _endedEarly =
    'The stream ended before the function returned a result.';
const String _tooLarge = 'Response is larger than 32 MiB.';
const String _streamTooLarge = 'The stream is larger than 1 GiB.';
const String _cancelled = 'The call was cancelled.';
const String _closed = 'This FirebaseFunctions was closed.';

/// What a stream gave: its events as `['message' | 'result', data]` lists, the errors and
/// whether it ended.
typedef _Outcome = ({List<List<Object?>> events, List<Object> errors});

List<Object?> _describe(CallableStreamEvent event) => switch (event) {
  CallableMessage(:final Object? data) => <Object?>['message', data],
  CallableResult(:final Object? data) => <Object?>['result', data],
};

List<Object?> _message(Object? data) => <Object?>['message', data];

List<Object?> _result(Object? data) => <Object?>['result', data];

/// A [FirebaseFunctions] of [app] (a new test app by default) on [server], closed after the test.
FirebaseFunctions _functionsOn(
  FakeServer server, {
  FirebaseApp? app,
  Duration timeout = const Duration(seconds: 70),
}) {
  final FirebaseFunctions functions = FirebaseFunctions.test(
    app ?? testApp(),
    httpClient: server,
    timeout: timeout,
  );
  addTearDown(functions.close);
  return functions;
}

/// Everything a stream gives until it ends.
Future<_Outcome> _collect(Stream<CallableStreamEvent> stream) async {
  final List<List<Object?>> events = <List<Object?>>[];
  final List<Object> errors = <Object>[];
  final Completer<void> done = Completer<void>();
  stream.listen(
    (CallableStreamEvent event) => events.add(_describe(event)),
    onError: (Object error) => errors.add(error),
    onDone: done.complete,
  );
  await done.future;
  return (events: events, errors: errors);
}

/// Everything a stream of `f` gives when the server answers with [answer].
Future<_Outcome> _streamOf(ScriptedAnswer answer) => _collect(
  _functionsOn(FakeServer(answer: answer)).httpsCallable('f').stream(),
);

/// The SSE [text] as one answer.
Future<_Outcome> _sseOf(String text, {int? chunkSize, List<int>? cuts}) =>
    _streamOf(ScriptedAnswer.sse(text, chunkSize: chunkSize, cuts: cuts));

/// Waits, one event-loop turn at a time, until [condition] holds.
Future<void> _until(bool Function() condition) async {
  for (int turn = 0; turn < 1000 && !condition(); turn++) {
    await Future<void>.delayed(Duration.zero);
  }
  expect(condition(), isTrue, reason: 'the condition never held');
}

Matcher _error({
  required String code,
  required String message,
  int? httpStatus = 200,
  Object? details,
}) => isA<FirebaseFunctionsException>()
    .having((FirebaseFunctionsException e) => e.code, 'code', code)
    .having((FirebaseFunctionsException e) => e.message, 'message', message)
    .having(
      (FirebaseFunctionsException e) => e.httpStatus,
      'httpStatus',
      httpStatus,
    )
    .having((FirebaseFunctionsException e) => e.details, 'details', details);

Matcher _internal(String message, {int? httpStatus = 200, Object? details}) =>
    _error(
      code: 'internal',
      message: message,
      httpStatus: httpStatus,
      details: details,
    );

/// Matches an [_Outcome] with [events] and [errors] (values or matchers).
Matcher _outcome(List<List<Object?>> events, List<Object> errors) =>
    isA<_Outcome>()
        .having((_Outcome o) => o.events, 'events', events)
        .having((_Outcome o) => o.errors, 'errors', errors);

/// Whether [sseCase] is one Functions runs: a body that ends, every item an event, every event a
/// JSON object (§5.10 rule 4). Cases about caps and arbitrary `data` text are the transport's.
bool _carriesCallableEvents(SseCase sseCase) {
  if (!sseCase.close) {
    return false;
  }
  for (final String item in sseCase.expected) {
    if (!item.startsWith('event:')) {
      return false;
    }
    try {
      if (jsonDecode(item.substring('event:'.length))
          is! Map<String, Object?>) {
        return false;
      }
    } on FormatException {
      return false;
    }
  }
  return true;
}

/// What `stream()` gives for the events of [sseCase]: rule 4 in JS's key order, then the end.
({List<List<Object?>> events, Matcher error}) _expectedOf(SseCase sseCase) {
  final List<List<Object?>> events = <List<Object?>>[];
  for (final String item in sseCase.expected) {
    final Map<String, Object?> object =
        jsonDecode(item.substring('event:'.length)) as Map<String, Object?>;
    if (object.containsKey('result')) {
      events.add(_result(object['result']));
      return (events: events, error: isEmpty);
    }
    if (object.containsKey('message')) {
      events.add(_message(object['message']));
    } else if (object.containsKey('error')) {
      return (events: events, error: hasLength(1));
    }
  }
  return (events: events, error: equals(<Matcher>[_internal(_endedEarly)]));
}

List<int> _utf8(String text) => utf8.encode(text);

/// JSON twins of the shared framing cases (`sse_cases.dart`), whose data is plain letters: the
/// same framing, with events that carry callable objects, so each case gives messages and a
/// result through `stream()`. Same shape and runner as the shared cases.
///
/// The shared case "one leading space removed and a second kept" has no twin: in JSON the second
/// space can only sit before the value, where `jsonDecode` ignores it, so no twin could fail for
/// that rule. The transport's own case pins it. The multi-line twins show that line ends split
/// events; the line feed that joins data lines is pinned by "data lines are joined with a line
/// feed" below, where the join falls inside a JSON string.
final List<SseCase> _functionsFramingCases = <SseCase>[
  (
    name: 'JSON: LF line ends',
    chunks: <List<int>>[_utf8('data: {"message":1}\n\ndata: {"result":2}\n\n')],
    close: true,
    expected: <String>['event:{"message":1}', 'event:{"result":2}'],
  ),
  (
    name: 'JSON: CR line ends',
    chunks: <List<int>>[_utf8('data: {"message":1}\r\rdata: {"result":2}\r\r')],
    close: true,
    expected: <String>['event:{"message":1}', 'event:{"result":2}'],
  ),
  (
    name: 'JSON: CR LF line ends with multi-line data',
    chunks: <List<int>>[
      _utf8('data: {"message":\r\ndata: 1}\r\n\r\ndata: {"result":2}\r\n\r\n'),
    ],
    close: true,
    expected: <String>['event:{"message":\n1}', 'event:{"result":2}'],
  ),
  (
    name: 'JSON: CR and LF split across chunks are one line end',
    chunks: <List<int>>[
      _utf8('data: {"message":\r'),
      _utf8('\ndata: 1}\r'),
      _utf8('\n\r\ndata: {"result":2}\n\n'),
    ],
    close: true,
    expected: <String>['event:{"message":\n1}', 'event:{"result":2}'],
  ),
  (
    name: 'JSON: a multi-byte character split across chunks',
    chunks: <List<int>>[
      for (final int byte in _utf8(
        'data: {"message":"é€😀"}\n\ndata: {"result":"ü"}\n\n',
      ))
        <int>[byte],
    ],
    close: true,
    expected: <String>['event:{"message":"é€😀"}', 'event:{"result":"ü"}'],
  ),
  (
    name: 'JSON: a byte-order mark',
    chunks: <List<int>>[
      <int>[0xef, 0xbb, 0xbf, ..._utf8('data: {"result":1}\n\n')],
    ],
    close: true,
    expected: <String>['event:{"result":1}'],
  ),
  (
    name: 'JSON: a byte-order mark split across chunks',
    chunks: <List<int>>[
      <int>[0xef],
      <int>[0xbb, 0xbf],
      _utf8('data: {"result":1}\n\n'),
    ],
    close: true,
    expected: <String>['event:{"result":1}'],
  ),
  (
    name: 'JSON: comments',
    chunks: <List<int>>[
      _utf8(
        ': hello\ndata: {"message":1}\n: between\n\n:\n\ndata: {"result":2}\n\n',
      ),
    ],
    close: true,
    expected: <String>['event:{"message":1}', 'event:{"result":2}'],
  ),
  (
    name: 'JSON: no space after the colon',
    chunks: <List<int>>[_utf8('data:{"message":1}\n\ndata:{"result":2}\n\n')],
    close: true,
    expected: <String>['event:{"message":1}', 'event:{"result":2}'],
  ),
  (
    name: 'JSON: event, id, retry and unknown fields ignored',
    chunks: <List<int>>[
      _utf8(
        'event: e\nid: 1\nretry: 10\ndata: {"message":1}\nfoo: bar\n\n'
        'event: result\ndata: {"result":2}\n\n',
      ),
    ],
    close: true,
    expected: <String>['event:{"message":1}', 'event:{"result":2}'],
  ),
  (
    name: 'JSON: field names are exact',
    chunks: <List<int>>[
      _utf8(
        'Data: {"result":9}\ndata : {"result":8}\ndatax: x\ndata: {"result":1}\n\n',
      ),
    ],
    close: true,
    expected: <String>['event:{"result":1}'],
  ),
  (
    name: 'JSON: mixed line ends in one event',
    chunks: <List<int>>[
      _utf8(
        'data: {"message":\rdata: [1,\ndata: 2\r\ndata: ]}\n\ndata: {"result":0}\n\n',
      ),
    ],
    close: true,
    expected: <String>['event:{"message":\n[1,\n2\n]}', 'event:{"result":0}'],
  ),
  (
    name: 'JSON: empty events between',
    chunks: <List<int>>[
      _utf8(
        '\n\n\r\n\rid: 1\nevent: e\n\ndata: {"message":1}\n\n\n\ndata: {"result":2}\n\n',
      ),
    ],
    close: true,
    expected: <String>['event:{"message":1}', 'event:{"result":2}'],
  ),
  (
    name: 'JSON: a CR at the end of a chunk followed by text',
    chunks: <List<int>>[
      _utf8('data: {"message":\r'),
      _utf8('data: 1}\r\r'),
      _utf8('data: {"result":2}\n\n'),
    ],
    close: true,
    expected: <String>['event:{"message":\n1}', 'event:{"result":2}'],
  ),
  (
    name: 'JSON: the edges of valid UTF-8 in a value',
    chunks: <List<int>>[
      _utf8(
        'data: {"result":"\u{80}\u{800}\u{d7ff}\u{e000}\u{10000}\u{10ffff}"}\n\n',
      ),
    ],
    close: true,
    expected: <String>[
      'event:{"result":"\u{80}\u{800}\u{d7ff}\u{e000}\u{10000}\u{10ffff}"}',
    ],
  ),
];

void main() {
  group('the framing cases of the shared list', () {
    final List<SseCase> cases = sseCases.where(_carriesCallableEvents).toList();

    test('the shared list has cases that carry callable events', () {
      expect(cases, isNotEmpty);
    });

    test('the Functions twins carry messages and a result', () {
      for (final SseCase sseCase in _functionsFramingCases) {
        expect(_carriesCallableEvents(sseCase), isTrue, reason: sseCase.name);
        expect(
          sseCase.expected.last,
          startsWith('event:{"result":'),
          reason: sseCase.name,
        );
      }
    });

    for (final SseCase sseCase in <SseCase>[
      ...cases,
      ..._functionsFramingCases,
    ]) {
      test(sseCase.name, () async {
        final _Outcome outcome = await _streamOf(
          ScriptedAnswer.chunks(sseCase.chunks, headers: sseHeaders),
        );
        final ({List<List<Object?>> events, Matcher error}) expected =
            _expectedOf(sseCase);
        expect(outcome.events, expected.events);
        expect(outcome.errors, expected.error);
      });
    }
  });

  test('data lines are joined with a line feed', () async {
    // The join falls inside a JSON string, so the joined data is invalid JSON (a raw line feed
    // in a string); a join with "" or " " would give the valid message "ab" or "a b".
    for (final ({String name, List<String> chunks}) body
        in <({String name, List<String> chunks})>[
          (name: 'LF', chunks: <String>['data: {"message":"a\ndata: b"}\n\n']),
          (name: 'CR', chunks: <String>['data: {"message":"a\rdata: b"}\r\r']),
          (
            name: 'CR LF',
            chunks: <String>['data: {"message":"a\r\ndata: b"}\r\n\r\n'],
          ),
          (
            name: 'CR and LF split across chunks',
            chunks: <String>[
              'data: {"message":"a\r',
              '\ndata: b"}\r',
              '\n\r\n',
            ],
          ),
          (
            name: 'a CR at the end of a chunk followed by text',
            chunks: <String>['data: {"message":"a\r', 'data: b"}\r\r'],
          ),
        ]) {
      final _Outcome outcome = await _streamOf(
        ScriptedAnswer.chunks(<List<int>>[
          utf8.encode('data: {"message":0}\n\n'),
          for (final String chunk in body.chunks) utf8.encode(chunk),
          utf8.encode('data: {"result":1}\n\n'),
        ], headers: sseHeaders),
      );
      expect(outcome.events, <List<Object?>>[_message(0)], reason: body.name);
      expect(outcome.errors, <Matcher>[
        _internal(_invalidEvent),
      ], reason: body.name);
    }
    // The same text on one data line is a valid message.
    expect(
      (await _sseOf('data: {"message":"ab"}\n\ndata: {"result":1}\n\n')).events,
      <List<Object?>>[_message('ab'), _result(1)],
    );
  });

  test('P\'s frames replayed: messages then result', () async {
    // `stream` (P row 23).
    expect(
      await _sseOf(
        'data: {"message":{"n":1}}\n\n'
        'data: {"message":"two"}\n\n'
        'data: {"message":3}\n\n'
        'data: {"result":{"final":true,"accepts":true}}\n\n',
      ),
      _outcome(<List<Object?>>[
        _message(<String, Object?>{'n': 1}),
        _message('two'),
        _message(3),
        _result(<String, Object?>{'final': true, 'accepts': true}),
      ], <Object>[]),
    );
    // `streamTypes` (P row 23): a null message, `data: {}` ignored.
    final _Outcome types = await _sseOf(
      'data: {"message":{"a":1,"n":null,"s":"é\\nline2","d":[1,2]}}\n\n'
      'data: {"message":null}\n\n'
      'data: {}\n\n'
      'data: {"result":{"r":[1,2]}}\n\n',
    );
    expect(types.errors, isEmpty);
    expect(types.events, <List<Object?>>[
      _message(<String, Object?>{
        'a': 1,
        'n': null,
        's': 'é\nline2',
        'd': <Object?>[1, 2],
      }),
      _message(null),
      _result(<String, Object?>{
        'r': <Object?>[1, 2],
      }),
    ]);
    // `streamHb` (P row 24): heartbeats between chunks.
    final _Outcome heartbeats = await _sseOf(
      'data: {"message":"first"}\n\n$ssePing$ssePing${ssePing}data: {"message":"late"}\n\n'
      'data: {"result":"end"}\n\n',
    );
    expect(heartbeats.errors, isEmpty);
    expect(heartbeats.events, <List<Object?>>[
      _message('first'),
      _message('late'),
      _result('end'),
    ]);
    // `streamNoChunks` and `echo`.
    expect(
      (await _sseOf('data: {"result":"just result"}\n\n')).events,
      <List<Object?>>[_result('just result')],
    );
    expect(
      (await _sseOf('data: {"result":{"v":1}}\n\n')).events,
      <List<Object?>>[
        _result(<String, Object?>{'v': 1}),
      ],
    );
  });

  test('data: {} ignored', () async {
    final _Outcome outcome = await _sseOf(
      'data: {}\n\ndata: {"other":1}\n\ndata: {"message":1}\n\ndata: {}\n\ndata: {"result":2}\n\n',
    );
    expect(outcome.errors, isEmpty);
    expect(outcome.events, <List<Object?>>[_message(1), _result(2)]);
  });

  test('data: {"message": null}', () async {
    final _Outcome outcome = await _sseOf(
      'data: {"message":null}\n\ndata: {"result":null}\n\n',
    );
    expect(outcome.errors, isEmpty);
    expect(outcome.events, <List<Object?>>[_message(null), _result(null)]);
  });

  test('key order: result, then message, then error', () async {
    expect(
      (await _sseOf(
        'data: {"message":1,"result":2,"error":{"status":"INTERNAL"}}\n\n',
      )).events,
      <List<Object?>>[_result(2)],
    );
    final _Outcome messageFirst = await _sseOf(
      'data: {"error":{"status":"INTERNAL"},"message":1}\n\ndata: {"result":3}\n\n',
    );
    expect(messageFirst.events, <List<Object?>>[_message(1), _result(3)]);
    expect(messageFirst.errors, isEmpty);
  });

  test('nothing after result', () async {
    final FakeServer server = FakeServer(
      answer: ScriptedAnswer.live(),
      honourAbort: false,
    );
    final StreamRecorder<CallableStreamEvent> recorder =
        StreamRecorder<CallableStreamEvent>(
          _functionsOn(server).httpsCallable('f').stream(),
        );
    await _until(
      () =>
          server.exchanges.isNotEmpty && server.exchanges.single.body.listened,
    );
    final FakeBody body = server.exchanges.single.body;
    body.addText(
      'data: {"message":1}\n\ndata: {"result":2}\n\ndata: {"message":3}\n\n',
    );
    await _until(() => recorder.done);
    body
      ..addText('data: {"message":4}\n\n')
      ..addText('data: {"result":5}\n\n');
    await Future<void>.delayed(Duration.zero);
    expect(recorder.events.map(_describe), <List<Object?>>[
      _message(1),
      _result(2),
    ]);
    expect(recorder.errors, isEmpty);
    // The client stopped reading by itself, and aborted the request.
    expect(body.cancelled, isTrue);
    expect(server.requests.single.aborted, isTrue);
  });

  test('every probe error frame on HTTP 200 with codes and details', () async {
    // `streamFailEarly` (P row 25).
    expect(
      await _sseOf(
        'data: {"error":{"details":{"why":"x"},"message":"early fail","status":"PERMISSION_DENIED"}}\n\n',
      ),
      _outcome(<List<Object?>>[], <Matcher>[
        _error(
          code: 'permission-denied',
          message: 'early fail',
          details: <String, Object?>{'why': 'x'},
        ),
      ]),
    );
    // `streamFailMid` (P row 26).
    final _Outcome mid = await _sseOf(
      'data: {"message":"c1"}\n\ndata: {"message":"c2"}\n\n'
      'data: {"error":{"details":{"at":2},"message":"mid fail","status":"FAILED_PRECONDITION"}}\n\n',
    );
    expect(mid.events, <List<Object?>>[_message('c1'), _message('c2')]);
    expect(mid.errors, <Matcher>[
      _error(
        code: 'failed-precondition',
        message: 'mid fail',
        details: <String, Object?>{'at': 2},
      ),
    ]);
    // `streamPlainErrorMid` and `streamBadResult` (P row 26).
    final _Outcome plain = await _sseOf(
      'data: {"message":"c1"}\n\ndata: {"error":{"message":"INTERNAL","status":"INTERNAL"}}\n\n',
    );
    expect(plain.events, <List<Object?>>[_message('c1')]);
    expect(plain.errors, <Matcher>[_internal('INTERNAL')]);
    // Errors before the handler runs (P row 27).
    expect(
      (await _sseOf(
        'data: {"error":{"message":"Bad Request","status":"INVALID_ARGUMENT"}}\n\n',
      )).errors,
      <Matcher>[_error(code: 'invalid-argument', message: 'Bad Request')],
    );
    expect(
      (await _sseOf(
        'data: {"error":{"message":"Unauthenticated","status":"UNAUTHENTICATED"}}\n\n',
      )).errors,
      <Matcher>[_error(code: 'unauthenticated', message: 'Unauthenticated')],
    );
    // Every status name, with details.
    const Map<String, String> codes = <String, String>{
      'CANCELLED': 'cancelled',
      'UNKNOWN': 'unknown',
      'INVALID_ARGUMENT': 'invalid-argument',
      'DEADLINE_EXCEEDED': 'deadline-exceeded',
      'NOT_FOUND': 'not-found',
      'ALREADY_EXISTS': 'already-exists',
      'PERMISSION_DENIED': 'permission-denied',
      'RESOURCE_EXHAUSTED': 'resource-exhausted',
      'FAILED_PRECONDITION': 'failed-precondition',
      'ABORTED': 'aborted',
      'OUT_OF_RANGE': 'out-of-range',
      'UNIMPLEMENTED': 'unimplemented',
      'INTERNAL': 'internal',
      'UNAVAILABLE': 'unavailable',
      'DATA_LOSS': 'data-loss',
      'UNAUTHENTICATED': 'unauthenticated',
    };
    for (final MapEntry<String, String> code in codes.entries) {
      expect(
        (await _sseOf(
          sseError(
            status: code.key,
            message: 'm ${code.value}',
            details: <Object?>[1],
          ),
        )).errors,
        <Matcher>[
          _error(
            code: code.value,
            message: 'm ${code.value}',
            details: <Object?>[1],
          ),
        ],
        reason: code.key,
      );
    }
  });

  test('error frame without status is internal', () async {
    expect(
      (await _sseOf('data: {"error":{"message":"m","details":1}}\n\n')).errors,
      <Matcher>[_internal('m', details: 1)],
    );
    expect((await _sseOf('data: {"error":{}}\n\n')).errors, <Matcher>[
      _internal('Backend error status: internal.'),
    ]);
    expect(
      (await _sseOf('data: {"error":{"status":404,"message":"m"}}\n\n')).errors,
      <Matcher>[_internal('m')],
    );
    expect(
      (await _sseOf(
        'data: {"error":{"status":"BOGUS","message":"m"}}\n\n',
      )).errors,
      <Matcher>[_internal('Unknown backend error status.')],
    );
  });

  test('error frame with status OK', () async {
    final _Outcome outcome = await _sseOf(
      'data: {"message":1}\n\n'
      'data: {"error":{"status":"OK","message":"msg for ok","details":{"k":[1]}}}\n\n'
      'data: {"result":2}\n\n',
    );
    expect(outcome.events, <List<Object?>>[_message(1)]);
    expect(outcome.errors, <Matcher>[
      _internal(
        'The server sent an error event with status OK.',
        details: <String, Object?>{
          'k': <Object?>[1],
        },
      ),
    ]);
  });

  test('invalid event', () async {
    for (final String data in <String>[
      'not json',
      '[1]',
      '"x"',
      'null',
      '1',
      '{"message":',
      '',
    ]) {
      final _Outcome outcome = await _sseOf(
        'data: {"message":0}\n\ndata: $data\n\ndata: {"result":1}\n\n',
      );
      // `data: ` with nothing after it dispatches an event with empty data (the SSE algorithm checks
      // for an empty buffer before it removes the trailing line feed); empty data is not JSON.
      expect(outcome.events, <List<Object?>>[_message(0)], reason: data);
      expect(outcome.errors, <Matcher>[_internal(_invalidEvent)], reason: data);
    }
  });

  test('invalid UTF-8 is internal', () async {
    final _Outcome outcome = await _streamOf(
      ScriptedAnswer.chunks(<List<int>>[
        utf8.encode('data: {"message":1}\n\n'),
        <int>[
          ...utf8.encode('data: {"message":"'),
          0xc3,
          0x28,
          ...utf8.encode('"}\n\n'),
        ],
        utf8.encode('data: {"result":2}\n\n'),
      ], headers: sseHeaders),
    );
    expect(outcome.events, <List<Object?>>[_message(1)]);
    expect(outcome.errors, <Matcher>[_internal(_invalidEvent)]);
  });

  test('body cut mid-frame ends before the result', () async {
    for (final String body in <String>[
      'data: {"message":1}\n\ndata: {"res',
      'data: {"message":1}\n\ndata: {"result":2}\n',
      'data: {"message":1}\n\n: pi',
    ]) {
      final _Outcome outcome = await _sseOf(body);
      expect(outcome.events, <List<Object?>>[_message(1)], reason: body);
      expect(outcome.errors, <Matcher>[_internal(_endedEarly)], reason: body);
    }
    // Cut inside a multi-byte character.
    final _Outcome cut = await _streamOf(
      ScriptedAnswer.chunks(<List<int>>[
        utf8.encode('data: {"message":1}\n\n'),
        <int>[...utf8.encode('data: {"result":"'), 0xe2, 0x82],
      ], headers: sseHeaders),
    );
    expect(cut.events, <List<Object?>>[_message(1)]);
    expect(cut.errors, <Matcher>[_internal(_endedEarly)]);
  });

  test('frames split across chunks and across UTF-8 bytes', () async {
    const String text =
        'data: {"message":"é€😀"}\n\n: ping\n\ndata: {"message":{"k":"ü"}}\n\n'
        'data: {"result":"done 😀"}\n\n';
    final List<List<Object?>> expected = <List<Object?>>[
      _message('é€😀'),
      _message(<String, Object?>{'k': 'ü'}),
      _result('done 😀'),
    ];
    for (final int size in <int>[1, 2, 3, 5, 7]) {
      final _Outcome outcome = await _sseOf(text, chunkSize: size);
      expect(outcome.errors, isEmpty, reason: 'chunks of $size');
      expect(outcome.events, expected, reason: 'chunks of $size');
    }
    // Cut inside the "data:" prefix, inside a 4-byte character and between the two line feeds.
    final List<int> bytes = utf8.encode(text);
    final int emoji = utf8.encode('data: {"message":"é€').length;
    final _Outcome cut = await _sseOf(
      text,
      cuts: <int>[3, emoji + 1, emoji + 3, emoji + 7],
    );
    expect(cut.errors, isEmpty);
    expect(cut.events, expected);
    expect(bytes.length, greaterThan(emoji + 7));
  });

  test('CRLF and CR line endings', () async {
    final List<List<Object?>> expected = <List<Object?>>[
      _message(1),
      _result(2),
    ];
    expect(
      await _sseOf(
        'data: {"message":1}\r\n\r\n: ping\r\n\r\ndata: {"result":2}\r\n\r\n',
      ),
      _outcome(expected, <Object>[]),
    );
    expect(
      await _sseOf('data: {"message":1}\r\r: ping\r\rdata: {"result":2}\r\r'),
      _outcome(expected, <Object>[]),
    );
    // CR and LF split across chunks are one line end.
    expect(
      await _sseOf(
        'data: {"message":1}\r\n\r\ndata: {"result":2}\r\n\r\n',
        chunkSize: 1,
      ),
      _outcome(expected, <Object>[]),
    );
  });

  test('multi-line data', () async {
    final _Outcome outcome = await _sseOf(
      'data: {"message":\ndata: [1,\ndata: 2]}\n\ndata: {"result":\r\ndata: "x"}\r\n\r\n',
    );
    expect(outcome.errors, isEmpty);
    expect(outcome.events, <List<Object?>>[
      _message(<Object?>[1, 2]),
      _result('x'),
    ]);
  });

  test(': ping restarts the idle timeout', () {
    fakeAsync((FakeAsync async) {
      final FakeTimeStream call = FakeTimeStream(
        async,
        FakeServer(answer: ScriptedAnswer.live()),
      );
      final StreamRecorder<CallableStreamEvent> recorder = call.listen();
      expect(call.body.listened, isTrue);
      for (int i = 0; i < 7; i++) {
        call.feed(ssePing, const Duration(seconds: 4));
      }
      expect(
        recorder.errors,
        isEmpty,
        reason: '28 s with a ping every 4 s under a 5 s timeout',
      );
      call.feed('data: {"result":1}\n\n');
      expect(recorder.events.map(_describe), <List<Object?>>[_result(1)]);
      expect(recorder.errors, isEmpty);
      expect(recorder.done, isTrue);
      call.dispose();
    });
  });

  test('idle timeout, heartbeat resets it', () {
    fakeAsync((FakeAsync async) {
      final FakeTimeStream call = FakeTimeStream(
        async,
        FakeServer(answer: ScriptedAnswer.live()),
      );
      final StreamRecorder<CallableStreamEvent> recorder = call.listen();
      async.elapse(const Duration(milliseconds: 4900));
      call.feed('data: {"message":1}\n\n', const Duration(milliseconds: 4900));
      call.feed(ssePing, const Duration(milliseconds: 4900));
      expect(recorder.errors, isEmpty);
      expect(recorder.events.map(_describe), <List<Object?>>[_message(1)]);
      async.elapse(const Duration(milliseconds: 200));
      expect(recorder.errors, <Matcher>[
        _error(
          code: 'deadline-exceeded',
          message: 'The stream sent nothing for 5 s.',
          httpStatus: null,
        ),
      ]);
      expect(recorder.done, isTrue);
      expect(call.server.requests.single.aborted, isTrue);
      call.dispose();
    });
  });

  test('idle timeout fires: "The stream sent nothing"', () {
    fakeAsync((FakeAsync async) {
      final FakeTimeStream call = FakeTimeStream(
        async,
        FakeServer(answer: ScriptedAnswer.live()),
        timeout: const Duration(milliseconds: 1500),
      );
      final StreamRecorder<CallableStreamEvent> recorder = call.listen();
      async.elapse(const Duration(milliseconds: 1499));
      expect(recorder.errors, isEmpty);
      async.elapse(const Duration(milliseconds: 2));
      expect(recorder.events, isEmpty);
      expect(recorder.errors, <Matcher>[
        _error(
          code: 'deadline-exceeded',
          message: 'The stream sent nothing for 2 s.',
          httpStatus: null,
        ),
      ]);
      expect(recorder.done, isTrue);
      expect(call.server.requests.single.aborted, isTrue);
      call.dispose();
    });
    fakeAsync((FakeAsync async) {
      final FakeTimeStream call = FakeTimeStream(
        async,
        FakeServer(answer: ScriptedAnswer.live()),
        timeout: const Duration(milliseconds: 800),
      );
      final StreamRecorder<CallableStreamEvent> recorder = call.listen();
      async.elapse(const Duration(seconds: 1));
      expect(recorder.errors, <Matcher>[
        _error(
          code: 'deadline-exceeded',
          message: 'The stream sent nothing for 800 ms.',
          httpStatus: null,
        ),
      ]);
      call.dispose();
    });
  });

  test('headers later than the timeout: "No response arrived"', () {
    fakeAsync((FakeAsync async) {
      final FakeTimeStream call = FakeTimeStream(
        async,
        FakeServer(answer: ScriptedAnswer.live(holdHeaders: true)),
      );
      final StreamRecorder<CallableStreamEvent> recorder = call.listen();
      expect(call.server.requests, hasLength(1));
      async.elapse(const Duration(milliseconds: 4999));
      expect(recorder.errors, isEmpty);
      async.elapse(const Duration(milliseconds: 1));
      expect(recorder.events, isEmpty);
      expect(recorder.errors, <Matcher>[
        _error(
          code: 'deadline-exceeded',
          message: 'No response arrived within 5 s.',
          httpStatus: null,
        ),
      ]);
      expect(recorder.done, isTrue);
      expect(call.server.requests.single.aborted, isTrue);
      call.dispose();
    });
  });

  test('a token wait that runs out is "No response arrived"', () {
    fakeAsync((FakeAsync async) {
      final FakeAuthProvider auth = FakeAuthProvider();
      final FakeTimeStream call = FakeTimeStream(
        async,
        FakeServer(answer: ScriptedAnswer.live()),
        auth: auth,
      );
      auth.holdCalls();
      final StreamRecorder<CallableStreamEvent> recorder = call.listen();
      async.elapse(const Duration(seconds: 6));
      expect(recorder.errors, <Matcher>[
        _error(
          code: 'deadline-exceeded',
          message: 'No response arrived within 5 s.',
          httpStatus: null,
        ),
      ]);
      expect(recorder.done, isTrue);
      expect(call.server.requests, isEmpty);
      call.dispose();
    });
  });

  test(
    'a body read whole that runs out of time: "The call did not finish"',
    () {
      for (final ScriptedAnswer answer in <ScriptedAnswer>[
        ScriptedAnswer.live(status: 404, headers: htmlHeaders),
        ScriptedAnswer.live(headers: jsonHeaders),
      ]) {
        fakeAsync((FakeAsync async) {
          final FakeTimeStream call = FakeTimeStream(
            async,
            FakeServer(answer: answer),
          );
          final StreamRecorder<CallableStreamEvent> recorder = call.listen();
          // Bytes keep arriving, so this is the total read, not a silence.
          for (int i = 0; i < 4; i++) {
            call.feed(' ', const Duration(seconds: 1));
          }
          expect(recorder.errors, isEmpty);
          call.feed(' ', const Duration(milliseconds: 1100));
          expect(recorder.events, isEmpty);
          expect(recorder.errors, <Matcher>[
            _error(
              code: 'deadline-exceeded',
              message: 'The call did not finish within 5 s.',
              httpStatus: null,
            ),
          ]);
          expect(recorder.done, isTrue);
          call.dispose();
        });
      }
    },
  );

  test('pausing the stream() subscription pauses the idle timeout', () {
    fakeAsync((FakeAsync async) {
      final FakeTimeStream call = FakeTimeStream(
        async,
        FakeServer(answer: ScriptedAnswer.live()),
      );
      final StreamRecorder<CallableStreamEvent> recorder = call.listen();
      call.feed('data: {"message":1}\n\n', const Duration(seconds: 2));
      recorder.subscription.pause();
      async.elapse(const Duration(seconds: 30));
      expect(call.body.paused, isTrue);
      expect(recorder.errors, isEmpty);
      recorder.subscription.resume();
      async.elapse(const Duration(seconds: 4));
      expect(call.body.paused, isFalse);
      expect(recorder.errors, isEmpty);
      call.feed('data: {"result":2}\n\n');
      expect(recorder.events.map(_describe), <List<Object?>>[
        _message(1),
        _result(2),
      ]);
      expect(recorder.errors, isEmpty);
      expect(recorder.done, isTrue);
      call.dispose();
    });
  });

  test('the idle timer runs again after a pause', () {
    fakeAsync((FakeAsync async) {
      final FakeTimeStream call = FakeTimeStream(
        async,
        FakeServer(answer: ScriptedAnswer.live()),
      );
      final StreamRecorder<CallableStreamEvent> recorder = call.listen();
      call.feed('data: {"message":1}\n\n', const Duration(seconds: 2));
      recorder.subscription.pause();
      async.elapse(const Duration(seconds: 30));
      expect(recorder.errors, isEmpty);
      recorder.subscription.resume();
      // A full timeout from the resume, with no bytes.
      async.elapse(const Duration(milliseconds: 4999));
      expect(recorder.errors, isEmpty);
      async.elapse(const Duration(milliseconds: 1));
      expect(recorder.events.map(_describe), <List<Object?>>[_message(1)]);
      expect(recorder.errors, <Matcher>[
        _error(
          code: 'deadline-exceeded',
          message: 'The stream sent nothing for 5 s.',
          httpStatus: null,
        ),
      ]);
      expect(recorder.done, isTrue);
      expect(call.server.requests.single.aborted, isTrue);
      call.dispose();
    });
  });

  test('long stream with pings outlives the timeout', () {
    fakeAsync((FakeAsync async) {
      final FakeTimeStream call = FakeTimeStream(
        async,
        FakeServer(answer: ScriptedAnswer.live()),
      );
      final StreamRecorder<CallableStreamEvent> recorder = call.listen();
      for (int second = 2; second <= 60; second += 2) {
        call.feed(
          second % 10 == 0 ? sseMessage(second) : ssePing,
          const Duration(seconds: 2),
        );
      }
      call.feed(sseResult('end'));
      expect(async.elapsed, greaterThanOrEqualTo(const Duration(seconds: 60)));
      expect(recorder.errors, isEmpty);
      expect(recorder.events.map(_describe), <List<Object?>>[
        _message(10),
        _message(20),
        _message(30),
        _message(40),
        _message(50),
        _message(60),
        _result('end'),
      ]);
      expect(recorder.done, isTrue);
      call.dispose();
    });
  });

  test('non-2xx with envelope', () async {
    final _Outcome outcome = await _streamOf(
      ScriptedAnswer.envelope(
        403,
        errorStatus: 'PERMISSION_DENIED',
        message: 'no',
        details: <String, Object?>{'why': 'x'},
      ),
    );
    expect(outcome.events, isEmpty);
    expect(outcome.errors, <Matcher>[
      _error(
        code: 'permission-denied',
        message: 'no',
        httpStatus: 403,
        details: <String, Object?>{'why': 'x'},
      ),
    ]);
    // The body decides, as in a unary call; a status OK continues with the result.
    expect(
      (await _streamOf(
        ScriptedAnswer.envelope(
          409,
          errorStatus: 'ALREADY_EXISTS',
          message: 'a',
        ),
      )).errors,
      <Matcher>[_error(code: 'already-exists', message: 'a', httpStatus: 409)],
    );
    expect(
      await _streamOf(
        ScriptedAnswer.text(
          '{"error":{"status":"OK"},"result":5}',
          status: 400,
          headers: jsonHeaders,
        ),
      ),
      _outcome(<List<Object?>>[_result(5)], <Object>[]),
    );
    // A non-2xx SSE body is not read as events.
    expect(
      (await _streamOf(
        ScriptedAnswer.sse('data: {"result":1}\n\n', status: 500),
      )).errors,
      <Matcher>[
        _error(
          code: 'internal',
          message:
              'The server answered HTTP 500 without a callable error body.',
          httpStatus: 500,
        ),
      ],
    );
  });

  test('non-2xx HTML becomes not-found', () async {
    final _Outcome outcome = await _streamOf(
      ScriptedAnswer.text(
        'Function us-central1-nonexistent does not exist, valid functions are: us-central1-echo',
        status: 404,
        headers: htmlHeaders,
      ),
    );
    expect(outcome.events, isEmpty);
    expect(outcome.errors, <Matcher>[
      _error(
        code: 'not-found',
        message: 'The server answered HTTP 404 without a callable error body.',
        httpStatus: 404,
      ),
    ]);
  });

  test('JSON answer to a stream request', () async {
    expect(
      await _streamOf(
        ScriptedAnswer.result(<String, Object?>{
          'final': true,
          'accepts': false,
        }),
      ),
      _outcome(<List<Object?>>[
        _result(<String, Object?>{'final': true, 'accepts': false}),
      ], <Object>[]),
    );
    // The media type decides; parameters and case do not matter.
    expect(
      await _streamOf(
        ScriptedAnswer.text(
          '{"result":1}',
          headers: <String, String>{'content-type': 'Application/JSON'},
        ),
      ),
      _outcome(<List<Object?>>[_result(1)], <Object>[]),
    );
    // Read as one body: a frame-like body with a JSON content type is not events.
    expect(
      (await _streamOf(
        ScriptedAnswer.text('data: {"result":1}\n\n', headers: jsonHeaders),
      )).errors,
      <Matcher>[
        _internal(
          'Response is not valid JSON. A non-finite number such as NaN, which a Python function '
          'can send, is one cause.',
        ),
      ],
    );
    // An envelope on a 2xx JSON answer is the error.
    expect(
      (await _streamOf(
        ScriptedAnswer.envelope(200, errorStatus: 'ABORTED', message: 'm'),
      )).errors,
      <Matcher>[_error(code: 'aborted', message: 'm')],
    );
    expect(
      (await _streamOf(ScriptedAnswer.json(<String, Object?>{}))).errors,
      <Matcher>[_internal('Response is missing data field.')],
    );
  });

  test('a body without a content type is read as events', () async {
    expect(
      await _streamOf(
        ScriptedAnswer.text('data: {"message":1}\n\ndata: {"result":2}\n\n'),
      ),
      _outcome(<List<Object?>>[_message(1), _result(2)], <Object>[]),
    );
  });

  test('ends without result', () async {
    expect(
      await _sseOf('data: {"message":1}\n\n$ssePing'),
      _outcome(<List<Object?>>[_message(1)], <Matcher>[_internal(_endedEarly)]),
    );
    expect(
      await _sseOf(''),
      _outcome(<List<Object?>>[], <Matcher>[_internal(_endedEarly)]),
    );
  });

  test('event over 32 MiB', () async {
    final FakeServer server = FakeServer(
      answer: ScriptedAnswer.generated(() sync* {
        yield utf8.encode('data: {"message":1}\n\ndata: {"message":"');
        final List<int> mebibyte = List<int>.filled(1024 * 1024, 0x78);
        for (int i = 0; i < 40; i++) {
          yield mebibyte;
        }
        yield utf8.encode('"}\n\n');
      }, headers: sseHeaders),
    );
    final _Outcome outcome = await _collect(
      _functionsOn(server).httpsCallable('f').stream(),
    );
    expect(outcome.events, <List<Object?>>[_message(1)]);
    expect(outcome.errors, <Matcher>[_internal(_tooLarge)]);
    final FakeBody body = server.exchanges.single.body;
    expect(body.bytesRead, lessThan(34 * 1024 * 1024));
    expect(server.requests.single.aborted || body.cancelled, isTrue);
  });

  test('stream over 1 GiB', () async {
    // Heartbeats only: every event stays small, the whole body grows past the cap.
    final List<int> mebibyte = utf8.encode(
      ssePing * (1024 * 1024 ~/ ssePing.length),
    );
    expect(mebibyte.length, 1024 * 1024);
    final FakeServer server = FakeServer(
      answer: ScriptedAnswer.generated(() sync* {
        yield utf8.encode('data: {"message":1}\n\n');
        yield* repeatChunk(mebibyte, count: 1100);
      }, headers: sseHeaders),
    );
    final _Outcome outcome = await _collect(
      _functionsOn(server).httpsCallable('f').stream(),
    );
    expect(outcome.events, <List<Object?>>[_message(1)]);
    expect(outcome.errors, <Matcher>[_internal(_streamTooLarge)]);
    final FakeBody body = server.exchanges.single.body;
    expect(body.bytesRead, greaterThan(1024 * 1024 * 1024));
    expect(body.bytesRead, lessThan(1026 * 1024 * 1024));
    // The request stopped: the client aborted it, which ends the body.
    expect(server.requests.single.aborted, isTrue);
    expect(body.isClosed, isTrue);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('cancel subscription aborts and emits nothing', () async {
    final FakeServer server = FakeServer(answer: ScriptedAnswer.live());
    final StreamRecorder<CallableStreamEvent> recorder =
        StreamRecorder<CallableStreamEvent>(
          _functionsOn(server).httpsCallable('f').stream(),
        );
    await _until(
      () =>
          server.exchanges.isNotEmpty && server.exchanges.single.body.listened,
    );
    final FakeBody body = server.exchanges.single.body;
    body.addText('data: {"message":1}\n\n');
    await _until(() => recorder.events.isNotEmpty);
    await recorder.subscription.cancel();
    await _until(() => server.requests.single.aborted);
    body.addText('data: {"result":2}\n\n');
    await Future<void>.delayed(Duration.zero);
    expect(recorder.events.map(_describe), <List<Object?>>[_message(1)]);
    expect(recorder.errors, isEmpty);
    expect(recorder.done, isFalse);
  });

  test('cancel during the token wait sends nothing', () async {
    final FirebaseApp app = testApp();
    final FakeAuthProvider auth = FakeAuthProvider();
    installAuth(app, auth);
    auth.holdCalls();
    final FakeServer server = FakeServer(
      answer: ScriptedAnswer.sse(sseResult(1)),
    );
    final StreamRecorder<CallableStreamEvent> recorder =
        StreamRecorder<CallableStreamEvent>(
          _functionsOn(server, app: app).httpsCallable('f').stream(),
        );
    await _until(() => auth.waiting.isNotEmpty);
    await recorder.subscription.cancel();
    auth.waiting.single.complete(GetTokenResult(fakeAuthToken));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(server.requests, isEmpty);
    expect(recorder.events, isEmpty);
    expect(recorder.errors, isEmpty);
  });

  test('abortTrigger is cancelled', () async {
    final FakeServer server = FakeServer(answer: ScriptedAnswer.live());
    final Completer<void> trigger = Completer<void>();
    final StreamRecorder<CallableStreamEvent> recorder =
        StreamRecorder<CallableStreamEvent>(
          _functionsOn(
            server,
          ).httpsCallable('f').stream(data: null, abortTrigger: trigger.future),
        );
    await _until(
      () =>
          server.exchanges.isNotEmpty && server.exchanges.single.body.listened,
    );
    server.exchanges.single.body.addText('data: {"message":1}\n\n');
    await _until(() => recorder.events.isNotEmpty);
    trigger.complete();
    await _until(() => recorder.done);
    expect(recorder.events.map(_describe), <List<Object?>>[_message(1)]);
    expect(recorder.errors, <Matcher>[
      _error(code: 'cancelled', message: _cancelled, httpStatus: null),
    ]);
    expect(server.requests.single.aborted, isTrue);

    // Before the headers, and with a trigger that completes with an error.
    final FakeServer waiting = FakeServer(
      answer: ScriptedAnswer.live(holdHeaders: true),
    );
    final Completer<void> failing = Completer<void>();
    final StreamRecorder<CallableStreamEvent> early =
        StreamRecorder<CallableStreamEvent>(
          _functionsOn(
            waiting,
          ).httpsCallable('f').stream(data: null, abortTrigger: failing.future),
        );
    await _until(() => waiting.requests.isNotEmpty);
    failing.completeError(StateError('the trigger failed'));
    await _until(() => early.done);
    expect(early.errors, <Matcher>[
      _error(code: 'cancelled', message: _cancelled, httpStatus: null),
    ]);
    expect(waiting.requests.single.aborted, isTrue);
  });

  test(
    'close() during a stream is cancelled with the close\'s message',
    () async {
      final FakeServer server = FakeServer(answer: ScriptedAnswer.live());
      final FirebaseFunctions functions = _functionsOn(server);
      final StreamRecorder<CallableStreamEvent> recorder =
          StreamRecorder<CallableStreamEvent>(
            functions.httpsCallable('f').stream(),
          );
      await _until(
        () =>
            server.exchanges.isNotEmpty &&
            server.exchanges.single.body.listened,
      );
      await functions.close();
      await _until(() => recorder.done);
      expect(recorder.errors, <Matcher>[
        _error(code: 'cancelled', message: _closed, httpStatus: null),
      ]);
      expect(server.requests.single.aborted, isTrue);
    },
  );

  test(
    'trigger completed before listen is cancelled and nothing is sent',
    () async {
      final FakeServer server = FakeServer(
        answer: ScriptedAnswer.sse(sseResult(1)),
      );
      final Future<void> trigger = Future<void>.value();
      final Stream<CallableStreamEvent> stream = _functionsOn(
        server,
      ).httpsCallable('f').stream(data: null, abortTrigger: trigger);
      await trigger;
      await Future<void>.delayed(Duration.zero);
      final _Outcome outcome = await _collect(stream);
      expect(outcome.events, isEmpty);
      expect(outcome.errors, <Matcher>[
        _error(code: 'cancelled', message: _cancelled, httpStatus: null),
      ]);
      expect(server.requests, isEmpty);
    },
  );

  test('second listen is a StateError', () async {
    final FakeServer server = FakeServer(
      answer: ScriptedAnswer.sse(sseResult(1)),
    );
    final Stream<CallableStreamEvent> stream = _functionsOn(
      server,
    ).httpsCallable('f').stream();
    final _Outcome first = await _collect(stream);
    expect(first.events, <List<Object?>>[_result(1)]);
    expect(() => stream.listen(null), throwsStateError);
    expect(server.requests, hasLength(1));
  });

  test('nothing is sent before the listen', () async {
    final FakeServer server = FakeServer(
      answer: ScriptedAnswer.sse(sseResult(1)),
    );
    final Stream<CallableStreamEvent> stream = _functionsOn(
      server,
    ).httpsCallable('f').stream(data: <String, Object?>{'x': 1});
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(server.requests, isEmpty);
    expect((await _collect(stream)).events, <List<Object?>>[_result(1)]);
    expect(server.requests, hasLength(1));
  });

  test('Accept exact', () async {
    final FirebaseApp app = testApp();
    installAuth(app, FakeAuthProvider());
    app.appCheckProvider = FakeAppCheckProvider();
    final FakeServer server = FakeServer(
      answer: ScriptedAnswer.sse(sseResult(1)),
    );
    await _collect(
      _functionsOn(
        server,
        app: app,
      ).httpsCallable('f').stream(data: <String, Object?>{'x': 1}),
    );
    final RecordedRequest request = server.requests.single;
    expect(request.method, 'POST');
    expect(request.url, productionUrlOfF);
    expect(request.header('accept'), 'text/event-stream');
    expect(
      <String, String>{
        for (final MapEntry<String, String> entry in request.headers.entries)
          entry.key.toLowerCase(): entry.value,
      },
      <String, String>{
        'content-type': 'application/json',
        'accept': 'text/event-stream',
        'authorization': 'Bearer $fakeAuthToken',
        'x-firebase-appcheck': fakeAppCheckToken,
      },
    );
    expect(request.body, '{"data":{"x":1}}');
    expect(request.request.followRedirects, isFalse);
    expect(request.isAbortable, isTrue);
  });
}
