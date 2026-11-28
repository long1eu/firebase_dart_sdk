// The unary call (§5.4, §5.7): the exact request, the result field, and every shape of answer a
// callable server, its body parser, the emulator router or a proxy gives.
@TestOn('vm')
library;

import 'dart:convert';

import 'package:cloud_functions_dart/cloud_functions_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';

const String _notJson =
    'Response is not valid JSON. A non-finite number such as NaN, which a Python function can '
    'send, is one cause.';

const String _network =
    'The request did not reach the server, or the connection broke.';

String _noEnvelope(int status) =>
    'The server answered HTTP $status without a callable error body.';

/// The callable `f` of a new instance whose client is [server].
HttpsCallable _callableOn(FakeServer server, {FirebaseApp? app}) {
  final FirebaseFunctions functions = FirebaseFunctions(
    app ?? testApp(),
    httpClient: server,
  );
  addTearDown(functions.close);
  return functions.httpsCallable('f');
}

/// The result data of one call answered with [answer].
Future<Object?> _resultOf(ScriptedAnswer answer) async {
  final HttpsCallableResult result = await _callableOn(
    FakeServer(answer: answer),
  ).call();
  return result.data;
}

/// The exception of one call answered with [answer].
Future<FirebaseFunctionsException> _errorOf(ScriptedAnswer answer) async {
  try {
    await _callableOn(FakeServer(answer: answer)).call();
  } on FirebaseFunctionsException catch (error) {
    return error;
  }
  fail('the call did not fail');
}

/// A JSON answer with HTTP [status] and the body text [body].
ScriptedAnswer _json(String body, {int status = 200}) =>
    ScriptedAnswer.text(body, status: status, headers: jsonHeaders);

Matcher _error({
  required String code,
  required String message,
  required int? httpStatus,
  Object? details,
}) => isA<FirebaseFunctionsException>()
    .having((FirebaseFunctionsException e) => e.code, 'code', code)
    .having((FirebaseFunctionsException e) => e.message, 'message', message)
    .having(
      (FirebaseFunctionsException e) => e.httpStatus,
      'httpStatus',
      httpStatus,
    )
    .having((FirebaseFunctionsException e) => e.details, 'details', details)
    .having((FirebaseFunctionsException e) => e.cause, 'cause', isNull)
    .having(
      (FirebaseFunctionsException e) => e.plugin,
      'plugin',
      'firebase_functions',
    );

Map<String, String> _lowerKeys(Map<String, String> headers) => <String, String>{
  for (final MapEntry<String, String> entry in headers.entries)
    entry.key.toLowerCase(): entry.value,
};

/// The HTTP status of each code in P "HttpsError code to HTTP status".
const Map<String, (int, String)> _probeStatusTable = <String, (int, String)>{
  'cancelled': (499, 'CANCELLED'),
  'unknown': (500, 'UNKNOWN'),
  'invalid-argument': (400, 'INVALID_ARGUMENT'),
  'deadline-exceeded': (504, 'DEADLINE_EXCEEDED'),
  'not-found': (404, 'NOT_FOUND'),
  'already-exists': (409, 'ALREADY_EXISTS'),
  'permission-denied': (403, 'PERMISSION_DENIED'),
  'resource-exhausted': (429, 'RESOURCE_EXHAUSTED'),
  'failed-precondition': (400, 'FAILED_PRECONDITION'),
  'aborted': (409, 'ABORTED'),
  'out-of-range': (400, 'OUT_OF_RANGE'),
  'unimplemented': (501, 'UNIMPLEMENTED'),
  'internal': (500, 'INTERNAL'),
  'unavailable': (503, 'UNAVAILABLE'),
  'data-loss': (500, 'DATA_LOSS'),
  'unauthenticated': (401, 'UNAUTHENTICATED'),
};

void main() {
  test('exact request', () async {
    // With both tokens.
    final FirebaseApp app = testApp();
    installAuth(app, FakeAuthProvider());
    app.appCheckProvider = FakeAppCheckProvider();
    final FakeServer server = FakeServer(answer: ScriptedAnswer.result('ok'));
    await _callableOn(
      server,
      app: app,
    ).call(<String, Object?>{'a': 1, 's': 'é'});

    final RecordedRequest request = server.requests.single;
    expect(request.method, 'POST');
    expect(request.url, productionUrlOfF);
    expect(_lowerKeys(request.headers), <String, String>{
      'content-type': 'application/json',
      'authorization': 'Bearer $fakeAuthToken',
      'x-firebase-appcheck': fakeAppCheckToken,
    });
    expect(request.bodyBytes, utf8.encode('{"data":{"a":1,"s":"é"}}'));
    expect(request.request.followRedirects, isFalse);
    expect(request.isAbortable, isTrue);

    // Without providers: only the content type.
    final FakeServer bare = FakeServer(answer: ScriptedAnswer.result('ok'));
    await _callableOn(bare).call();
    final RecordedRequest plain = bare.requests.single;
    expect(plain.method, 'POST');
    expect(plain.url, productionUrlOfF);
    expect(_lowerKeys(plain.headers), <String, String>{
      'content-type': 'application/json',
    });
    expect(plain.body, '{"data":null}');
    for (final String name in <String>[
      'accept',
      'x-firebase-gmpid',
      'x-goog-api-key',
      'x-goog-api-client',
      'firebase-instance-id-token',
      'user-agent',
    ]) {
      expect(request.header(name), isNull, reason: name);
      expect(plain.header(name), isNull, reason: name);
    }
  });

  test('result and data: data first', () async {
    expect(
      await _resultOf(ScriptedAnswer.json(<String, Object?>{'result': 2})),
      2,
    );
    expect(
      await _resultOf(ScriptedAnswer.json(<String, Object?>{'data': 1})),
      1,
    );
    expect(
      await _resultOf(
        ScriptedAnswer.json(<String, Object?>{'data': 1, 'result': 2}),
      ),
      1,
    );
    expect(
      await _resultOf(
        ScriptedAnswer.json(<String, Object?>{'result': 2, 'data': 1}),
      ),
      1,
    );
    // A present `data` key wins even when it holds null.
    expect(
      await _resultOf(
        ScriptedAnswer.json(<String, Object?>{'data': null, 'result': 2}),
      ),
      isNull,
    );
    expect(
      await _resultOf(
        ScriptedAnswer.json(<String, Object?>{
          'result': <String, Object?>{
            'a': <Object?>[1, 'x', null, true],
          },
        }),
      ),
      <String, Object?>{
        'a': <Object?>[1, 'x', null, true],
      },
    );
  });

  test('{"result": null}', () async {
    expect(await _resultOf(_json('{"result":null}')), isNull);
  });

  test('missing field', () async {
    expect(
      await _errorOf(_json('{}')),
      _error(
        code: 'internal',
        message: 'Response is missing data field.',
        httpStatus: 200,
      ),
    );
    expect(
      await _errorOf(_json('{"other":1}')),
      _error(
        code: 'internal',
        message: 'Response is missing data field.',
        httpStatus: 200,
      ),
    );
  });

  test('JSON that is not an object', () async {
    for (final String body in <String>[
      '[1]',
      '"result"',
      '1',
      'null',
      'true',
      '[]',
    ]) {
      expect(
        await _errorOf(_json(body)),
        _error(
          code: 'internal',
          message: 'Response is not a JSON object.',
          httpStatus: 200,
        ),
        reason: body,
      );
    }
    for (final String body in <String>['not json', '{"result":', '']) {
      expect(
        await _errorOf(_json(body)),
        _error(code: 'internal', message: _notJson, httpStatus: 200),
        reason: body,
      );
    }
  });

  test('201 with a body is handled as 2xx', () async {
    expect(await _resultOf(_json('{"result":"made"}', status: 201)), 'made');
    expect(
      await _errorOf(_json('{}', status: 201)),
      _error(
        code: 'internal',
        message: 'Response is missing data field.',
        httpStatus: 201,
      ),
    );
  });

  test('204 is internal with the "not valid JSON" message', () async {
    expect(
      await _errorOf(ScriptedAnswer.text('', status: 204)),
      _error(code: 'internal', message: _notJson, httpStatus: 204),
    );
  });

  test('envelope on 200 with status OK and no result is internal', () async {
    expect(
      await _errorOf(
        ScriptedAnswer.envelope(
          200,
          errorStatus: 'OK',
          message: 'msg for ok',
          details: 1,
        ),
      ),
      _error(
        code: 'internal',
        message: 'Response is missing data field.',
        httpStatus: 200,
      ),
    );
    // A status OK continues with the result field, on a 2xx and on any other status.
    expect(
      await _resultOf(
        _json('{"error":{"status":"OK","message":"m"},"result":7}'),
      ),
      7,
    );
    expect(
      await _resultOf(
        _json(
          '{"error":{"status":"OK","message":"m"},"result":7}',
          status: 400,
        ),
      ),
      7,
    );
    expect(
      await _errorOf(
        _json('{"error":{"status":"OK","message":"m"}}', status: 400),
      ),
      _error(
        code: 'internal',
        message: 'Response is missing data field.',
        httpStatus: 400,
      ),
    );
  });

  test('every row of P\'s status table', () async {
    for (final MapEntry<String, (int, String)> row
        in _probeStatusTable.entries) {
      final (int httpStatus, String name) = row.value;
      final Map<String, Object?> details = <String, Object?>{
        'code': row.key,
        'n': <Object?>[1, null],
      };
      expect(
        await _errorOf(
          ScriptedAnswer.envelope(
            httpStatus,
            errorStatus: name,
            message: 'msg for ${row.key}',
            details: details,
          ),
        ),
        _error(
          code: row.key,
          message: 'msg for ${row.key}',
          httpStatus: httpStatus,
          details: details,
        ),
        reason: row.key,
      );
    }
    // The body decides, never the HTTP status: 409 serves both codes.
    expect(
      await _errorOf(
        ScriptedAnswer.envelope(409, errorStatus: 'ABORTED', message: 'a'),
      ),
      _error(code: 'aborted', message: 'a', httpStatus: 409),
    );
    expect(
      await _errorOf(
        ScriptedAnswer.envelope(
          409,
          errorStatus: 'ALREADY_EXISTS',
          message: 'b',
        ),
      ),
      _error(code: 'already-exists', message: 'b', httpStatus: 409),
    );
    // An unknown code thrown by the function becomes this on the server (P row 6).
    expect(
      await _errorOf(
        ScriptedAnswer.envelope(
          500,
          errorStatus: 'INTERNAL',
          message: 'INTERNAL',
        ),
      ),
      _error(code: 'internal', message: 'INTERNAL', httpStatus: 500),
    );
    // Node keeps an explicit null `details`.
    expect(
      await _errorOf(
        _json(
          '{"error":{"status":"NOT_FOUND","message":"m","details":null}}',
          status: 404,
        ),
      ),
      _error(code: 'not-found', message: 'm', httpStatus: 404),
    );
    // An envelope on a 2xx with a status other than OK is the error too.
    expect(
      await _errorOf(
        ScriptedAnswer.envelope(
          200,
          errorStatus: 'PERMISSION_DENIED',
          message: 'no',
          details: 2,
        ),
      ),
      _error(
        code: 'permission-denied',
        message: 'no',
        httpStatus: 200,
        details: 2,
      ),
    );
  });

  test('envelope in list form with a status', () async {
    expect(
      await _errorOf(
        _json(
          '[{"error":{"status":"INVALID_ARGUMENT","message":"bad","details":{"f":1}}}]',
          status: 400,
        ),
      ),
      _error(
        code: 'invalid-argument',
        message: 'bad',
        httpStatus: 400,
        details: <String, Object?>{'f': 1},
      ),
    );
    expect(
      await _errorOf(_json('[{"error":{"status":"NOT_FOUND"}}]', status: 404)),
      _error(
        code: 'not-found',
        message: 'Backend error status: NOT_FOUND.',
        httpStatus: 404,
      ),
    );
  });

  test('Python\'s shapes', () async {
    // `details` omitted where Node sends null.
    expect(
      await _errorOf(
        _json('{"error":{"message":"msg","status":"NOT_FOUND"}}', status: 404),
      ),
      _error(code: 'not-found', message: 'msg', httpStatus: 404),
    );
    expect(
      await _errorOf(
        _json(
          '{"error":{"message":"msg for internal","status":"INTERNAL"}}',
          status: 500,
        ),
      ),
      _error(code: 'internal', message: 'msg for internal', httpStatus: 500),
    );
    // Malformed JSON: a 500 envelope (Node: 400 text/html).
    expect(
      await _errorOf(
        _json(
          '{"error":{"message":"INTERNAL","status":"INTERNAL"}}',
          status: 500,
        ),
      ),
      _error(code: 'internal', message: 'INTERNAL', httpStatus: 500),
    );
    // `Bearer garbage`: a 401 envelope.
    expect(
      await _errorOf(
        _json(
          '{"error":{"message":"Unauthenticated","status":"UNAUTHENTICATED"}}',
          status: 401,
        ),
      ),
      _error(
        code: 'unauthenticated',
        message: 'Unauthenticated',
        httpStatus: 401,
      ),
    );
    // Big integers in details stay exact on the VM.
    final FirebaseFunctionsException error = await _errorOf(
      _json(
        '{"error":{"details":{"big":9223372036854775807,"l":[1,null],"n":1},'
        '"message":"msg for not-found","status":"NOT_FOUND"}}',
        status: 404,
      ),
    );
    expect(error.details, <String, Object?>{
      'big': int.parse('9223372036854775807'),
      'l': <Object?>[1, null],
      'n': 1,
    });
  });

  test('unknown status name', () async {
    for (final String name in <String>[
      'BOGUS',
      'not_found',
      'Not_Found',
      'NOT-FOUND',
      '',
    ]) {
      expect(
        await _errorOf(
          ScriptedAnswer.envelope(
            400,
            errorStatus: name,
            message: 'm',
            details: <String, Object?>{'a': 1},
          ),
        ),
        _error(
          code: 'internal',
          message: 'Unknown backend error status.',
          httpStatus: 400,
        ),
        reason: name,
      );
    }
    expect(
      await _errorOf(
        ScriptedAnswer.envelope(200, errorStatus: 'BOGUS', message: 'm'),
      ),
      _error(
        code: 'internal',
        message: 'Unknown backend error status.',
        httpStatus: 200,
      ),
    );
  });

  test('non-string status', () async {
    expect(
      await _errorOf(
        _json('{"error":{"status":5,"message":"m"}}', status: 404),
      ),
      _error(code: 'not-found', message: 'm', httpStatus: 404),
    );
    expect(
      await _errorOf(_json('{"error":{"status":null}}', status: 503)),
      _error(
        code: 'unavailable',
        message: 'Backend error status: unavailable.',
        httpStatus: 503,
      ),
    );
    expect(
      await _errorOf(
        _json('{"error":{"message":"no status","details":[1]}}', status: 403),
      ),
      _error(
        code: 'permission-denied',
        message: 'no status',
        httpStatus: 403,
        details: <Object?>[1],
      ),
    );
    expect(
      await _errorOf(_json('{"error":{"status":["NOT_FOUND"]}}', status: 418)),
      _error(
        code: 'unknown',
        message: 'Backend error status: unknown.',
        httpStatus: 418,
      ),
    );
  });

  test('404 text/html is not-found', () async {
    expect(
      await _errorOf(
        ScriptedAnswer.text(
          'Function us-central1-nonexistent does not exist, valid functions are: us-central1-echo',
          status: 404,
          headers: htmlHeaders,
        ),
      ),
      _error(code: 'not-found', message: _noEnvelope(404), httpStatus: 404),
    );
  });

  test('400 text/html is invalid-argument', () async {
    expect(
      await _errorOf(
        ScriptedAnswer.text(
          '<!DOCTYPE html><html><body><pre>SyntaxError: Unexpected token</pre></body></html>',
          status: 400,
          headers: htmlHeaders,
        ),
      ),
      _error(
        code: 'invalid-argument',
        message: _noEnvelope(400),
        httpStatus: 400,
      ),
    );
  });

  test('JSON without an error object takes the HTTP status table', () async {
    expect(
      await _errorOf(_json('{"oops":1}', status: 500)),
      _error(code: 'internal', message: _noEnvelope(500), httpStatus: 500),
    );
    expect(
      await _errorOf(_json('{"error":"denied"}', status: 403)),
      _error(
        code: 'permission-denied',
        message: _noEnvelope(403),
        httpStatus: 403,
      ),
    );
    expect(
      await _errorOf(_json('[1,2]', status: 404)),
      _error(code: 'not-found', message: _noEnvelope(404), httpStatus: 404),
    );
    expect(
      await _errorOf(ScriptedAnswer.text('', status: 503)),
      _error(code: 'unavailable', message: _noEnvelope(503), httpStatus: 503),
    );
  });

  test('HTTP status table', () async {
    const Map<int, String> table = <int, String>{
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
      402: 'unknown',
      405: 'unknown',
      418: 'unknown',
      502: 'unknown',
      505: 'unknown',
    };
    for (final MapEntry<int, String> row in table.entries) {
      expect(
        await _errorOf(
          ScriptedAnswer.text('nope', status: row.key, headers: htmlHeaders),
        ),
        _error(
          code: row.value,
          message: _noEnvelope(row.key),
          httpStatus: row.key,
        ),
        reason: '${row.key}',
      );
    }
  });

  test('3xx is unavailable', () async {
    for (final int status in <int>[301, 302, 303, 307, 308]) {
      final FakeServer server = FakeServer(
        answer: ScriptedAnswer.text(
          '{"result":"followed"}',
          status: status,
          headers: <String, String>{
            ...jsonHeaders,
            'location': 'https://elsewhere.example/f',
          },
        ),
      );
      await expectLater(
        _callableOn(server).call(),
        throwsA(
          _error(code: 'unavailable', message: _network, httpStatus: null),
        ),
        reason: '$status',
      );
      expect(
        server.requests,
        hasLength(1),
        reason: 'no request follows the redirect',
      );
    }
    // A client that followed a redirect anyway: the response comes from another origin.
    final FakeServer followed = FakeServer(
      answer: ScriptedAnswer.chunks(
        <List<int>>[utf8.encode('{"result":"followed"}')],
        headers: jsonHeaders,
        responseUrl: Uri.parse('https://elsewhere.example/f'),
      ),
    );
    await expectLater(
      _callableOn(followed).call(),
      throwsA(_error(code: 'unavailable', message: _network, httpStatus: null)),
    );
  });

  test('error body over 1 MiB takes the status table', () async {
    final String envelope = jsonEncode(<String, Object?>{
      'error': <String, Object?>{
        'status': 'INVALID_ARGUMENT',
        'message': 'x' * (1024 * 1024),
      },
    });
    expect(utf8.encode(envelope).length, greaterThan(1024 * 1024));
    expect(
      await _errorOf(_json(envelope, status: 404)),
      _error(code: 'not-found', message: _noEnvelope(404), httpStatus: 404),
    );
    // Just under the cap, the same envelope is read.
    final String fits = jsonEncode(<String, Object?>{
      'error': <String, Object?>{
        'status': 'INVALID_ARGUMENT',
        'message': 'x' * (1024 * 1024 - 100),
      },
    });
    expect(utf8.encode(fits).length, lessThanOrEqualTo(1024 * 1024));
    final FirebaseFunctionsException error = await _errorOf(
      _json(fits, status: 404),
    );
    expect(error.code, 'invalid-argument');
    expect(error.httpStatus, 404);
  });

  test('416 is out-of-range', () async {
    expect(
      await _errorOf(
        ScriptedAnswer.text('Requested Range Not Satisfiable', status: 416),
      ),
      _error(code: 'out-of-range', message: _noEnvelope(416), httpStatus: 416),
    );
    expect(
      await _errorOf(_json('{"oops":true}', status: 416)),
      _error(code: 'out-of-range', message: _noEnvelope(416), httpStatus: 416),
    );
  });
}
