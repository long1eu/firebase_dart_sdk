/// The checks, one function each. See tool/verify_production_data_connect/README.md for the table.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart'
    show apiClientHeader;
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:firebase_data_connect_dart/src/version.dart';

import 'entities.dart';
import 'kit.dart';
import 'report.dart';
import 'wire.dart';

/// One item of the report.
class Check {
  const Check(this.id, this.name, this.stages, this.run, {this.skipReason});

  /// An item the kit does not measure; [skipReason] says why.
  const Check.notBuilt(this.id, this.name, String this.skipReason)
    : stages = 'ab',
      run = null;

  final String id;
  final String name;

  /// `a`, `b` or `ab`.
  final String stages;
  final Future<CheckResult> Function(Kit kit)? run;
  final String? skipReason;
}

/// Every item, in the order they run. The P12 items after P12-A read what P12-A fetched.
const List<Check> checks = <Check>[
  Check(
    'P3',
    'the form of an error body; not-found on both transports',
    'ab',
    _errorBodies,
  ),
  Check(
    'P4',
    'calls without an API key, and the key as a header',
    'ab',
    _apiKey,
  ),
  Check('P6', 'the routing headers of gRPC', 'ab', _routingHeaders),
  Check(
    'P8',
    'x-client-version: dart/<version> is accepted',
    'ab',
    _clientVersion,
  ),
  Check('P1', 'the WebSocket path', 'ab', _socketPath),
  Check(
    'P9',
    'the client: a mutation and a query on gRPC and on REST',
    'b',
    _roundTrip,
  ),
  Check('P5', 'the form of numbers in results', 'b', _numbers),
  Check('AUTH', 'a signed-out call of an operation for users', 'b', _signedOut),
  Check(
    'ERR',
    'a GraphQL error and an unknown operation: the same codes on both transports',
    'b',
    _sameErrors,
  ),
  Check(
    'P14',
    'a mutation refused as unauthenticated did not run',
    'b',
    _refusedMutation,
  ),
  Check(
    'CORS',
    'the preflight a browser sends before a REST call',
    'ab',
    _preflight,
  ),
  Check('P12-A', 'entity metadata with clientCache', 'b', _metadataCached),
  Check('P12-B', 'entity metadata without clientCache', 'b', _metadataPlain),
  Check(
    'P12-C',
    'the client reads the metadata and matches ids to data',
    'b',
    _parser,
  ),
  Check(
    'P12-D',
    'one row, one id: across queries, orders and types',
    'b',
    _identity,
  ),
  Check(
    'P12-E',
    'two queries share a row: the older result shows the newer value',
    'b',
    _sharing,
  ),
  Check('P12-F', 'a rebuilt result equals the received one', 'b', _rebuild),
  Check(
    'P12-G',
    'two queries that select different parts of an object',
    'b',
    _parts,
  ),
  Check('P12-H', 'one alias for two scalars of a row', 'b', _alias),
  Check(
    'P12-I',
    'an empty list, null relations, objects that are not rows',
    'b',
    _empty,
  ),
  Check(
    'P12-M',
    'inline lists of one entity: another variable, another aliased sum',
    'b',
    _inlineLists,
  ),
  Check('P12-J', 'the same row: ids across users', 'b', _acrossUsers),
  Check('P12-K', 'the same row: ids across transports', 'b', _acrossTransports),
  Check('P12-L', 'the same row: ids across connectors', 'b', _acrossConnectors),
  Check('P16', 'a max age in query responses', 'b', _maxAge),
  Check(
    'P17',
    'entity metadata and action of a mutation response',
    'b',
    _mutationMetadata,
  ),
  Check(
    'P2',
    'a push after a mutation; resume, data_etag, cancelled',
    'b',
    _push,
  ),
  Check.notBuilt(
    'P10',
    'the ":" in the REST path on every compiler',
    'pinned by the unit test "rest_shape_test.dart", which also runs in Chrome; nothing to ask a server',
  ),
  Check.notBuilt(
    'P11',
    'the REST mapping is a supported interface',
    "a question for the owner and Google's documentation, not for a request",
  ),
  Check.notBuilt(
    'P15',
    'the form of a refusal caused by App Check',
    'needs App Check enforcement, which changes the project for every app; the kit never does that',
  ),
  Check.notBuilt(
    'WEB',
    'the client in Chrome',
    'the kit is a VM program: it runs the REST transport of the web build on the VM (P9, P12) and asks the preflight (CORS), but no browser',
  ),
];

const String _noConnector = 'kit-no-such-connector';

/// What the checks of both stages send: in stage A an operation of a service that does not
/// exist, in stage B a query that answers.
class _Probe {
  _Probe(this.connector, this.operation, this.variables, this.token);

  final ConnectorConfig connector;
  final String operation;
  final Map<String, Object?> variables;
  final String? token;

  static Future<_Probe> of(Kit kit) async => kit.users.isEmpty
      ? _Probe(
          ConnectorConfig(
            location: kit.cached.location,
            serviceId: 'kit-no-such-service',
            connector: _noConnector,
          ),
          'KitNoSuchOperation',
          const <String, Object?>{},
          null,
        )
      : _Probe(kit.cached, 'RunRows', <String, Object?>{
          'runId': kit.runId,
        }, await kit.a.token());

  Future<Answer> send(
    Kit kit,
    Via via, {
    Set<String> without = const <String>{},
    Map<String, String> extra = const <String, String>{},
    bool key = true,
  }) => kit.wire.run(
    via,
    connector,
    operation,
    variables,
    token: token,
    without: without,
    extra: extra,
    key: key,
  );
}

/// Whether [baseline] is what the probe expects: an answer in stage B, `not-found` in stage A.
String? _baselineProblem(Kit kit, Answer baseline) {
  final String expected = kit.users.isEmpty ? 'not-found' : 'ok';
  return baseline.code == expected
      ? null
      : '${baseline.via.label} answers ${baseline.status} to an ordinary call, not $expected'
            '${baseline.unreachable ? ' (no answer from the server)' : ''}';
}

/// Sends the probe unchanged and with each of [variants], and says which answers differ.
Future<CheckResult> _compare(
  Kit kit,
  List<(String, Via, Future<Answer> Function(_Probe probe))> variants, {
  required String Function(List<String> differing) meaning,
}) async {
  final _Probe probe = await _Probe.of(kit);
  final Map<Via, Answer> baselines = <Via, Answer>{};
  for (final Via via
      in variants
          .map(((String, Via, Future<Answer> Function(_Probe)) v) => v.$2)
          .toSet()) {
    final Answer baseline = baselines[via] = await probe.send(kit, via);
    kit.note(
      '${via.label}, unchanged: ${baseline.status}${_message(kit, baseline)}',
    );
  }
  final List<String> differing = <String>[];
  for (final (String name, Via via, Future<Answer> Function(_Probe) send)
      in variants) {
    final Answer answer = await send(probe);
    kit.note('${via.label}, $name: ${answer.status}${_message(kit, answer)}');
    if (answer.code != baselines[via]!.code) {
      differing.add('$name on ${via.label} (${answer.status})');
    }
  }
  for (final Answer baseline in baselines.values) {
    final String? problem = _baselineProblem(kit, baseline);
    if (problem != null) {
      return CheckResult(Status.inconclusive, '$problem; see the lines above.');
    }
  }
  return CheckResult(Status.pass, meaning(differing));
}

String _message(Kit kit, Answer answer) {
  final WireResult result = answer.result;
  final String? message = result is WireFailure
      ? result.serverMessage
      : answer.errors.firstOrNull?.message;
  return message == null ? '' : ', "${kit.redactor.text(message)}"';
}

Future<CheckResult> _errorBodies(Kit kit) async {
  final _Probe probe = await _Probe.of(kit);
  final List<String> codes = <String>[];
  for (final Via via in Via.values) {
    final Answer answer = await kit.wire.run(
      via,
      probe.connector,
      'KitNoSuchOperation',
      const <String, Object?>{},
      token: probe.token,
    );
    codes.add(answer.code);
    kit.note('${via.label}: ${answer.status}${_message(kit, answer)}');
    final String? body = answer.body;
    if (body != null) {
      kit.note('REST body: ${kit.redactor.errorBody(body)}');
    }
    if (answer.unreachable) {
      return CheckResult(
        Status.inconclusive,
        '${via.label}: no answer from the server.',
      );
    }
  }
  final bool same = codes.toSet().length == 1;
  return CheckResult(
    same && codes.first == 'not-found'
        ? Status.pass
        : same
        ? Status.inconclusive
        : Status.fail,
    'gRPC gives ${codes[0]}, REST gives ${codes[1]} (expected not-found on both).',
  );
}

Future<CheckResult> _apiKey(Kit kit) => _compare(
  kit,
  <(String, Via, Future<Answer> Function(_Probe))>[
    (
      'without ?key=',
      Via.rest,
      (_Probe p) => p.send(kit, Via.rest, key: false),
    ),
    (
      'X-Goog-Api-Key instead of ?key=',
      Via.rest,
      (_Probe p) => p.send(
        kit,
        Via.rest,
        key: false,
        extra: <String, String>{'x-goog-api-key': kit.settings.endpoint.apiKey},
      ),
    ),
    (
      'with x-goog-api-key',
      Via.grpc,
      (_Probe p) => p.send(
        kit,
        Via.grpc,
        extra: <String, String>{'x-goog-api-key': kit.settings.endpoint.apiKey},
      ),
    ),
  ],
  meaning: (List<String> differing) => differing.isEmpty
      ? 'Measured: the key makes no difference; gRPC works without one, as the client calls it.'
      : 'Measured: gRPC works without a key, as the client calls it; another answer for ${differing.join(', ')}.',
);

Future<CheckResult> _routingHeaders(Kit kit) {
  (String, Via, Future<Answer> Function(_Probe)) without(Set<String> names) => (
    'without ${names.join(' and ')}',
    Via.grpc,
    (_Probe p) => p.send(kit, Via.grpc, without: names),
  );
  return _compare(
    kit,
    <(String, Via, Future<Answer> Function(_Probe))>[
      without(<String>{'x-goog-request-params'}),
      without(<String>{'x-firebase-sqlconnect-affinity'}),
      without(<String>{
        'x-goog-request-params',
        'x-firebase-sqlconnect-affinity',
      }),
    ],
    meaning: (List<String> differing) => differing.isEmpty
        ? 'Measured: neither header is required.'
        : 'Measured: another answer ${differing.join(', ')}.',
  );
}

Future<CheckResult> _clientVersion(Kit kit) => _compare(
  kit,
  <(String, Via, Future<Answer> Function(_Probe))>[
    for (final Via via in Via.values)
      (
        'without x-client-version',
        via,
        (_Probe p) =>
            p.send(kit, via, without: const <String>{'x-client-version'}),
      ),
  ],
  meaning: (List<String> differing) =>
      'dart/$packageVersion is accepted on both transports'
      '${differing.isEmpty ? ', and the header is not required' : '; another answer ${differing.join(', ')}'}.',
);

Map<String, String> _frameHeaders(Kit kit, String? token) => <String, String>{
  'X-Firebase-Auth-Token': ?token,
  'x-firebase-gmpid': kit.settings.endpoint.appId,
  'X-Client-Version': 'dart/$packageVersion',
  'X-Goog-Api-Client': apiClientHeader(sdkVersion: packageVersion),
};

/// Opens [url] and sends one subscription; the first frame, or a frame that says why there is
/// none.
Future<Frame> _firstSocketFrame(Kit kit, _Probe probe, Uri url) async {
  final StreamLink link;
  try {
    link = await kit.wire.openSocket(url);
  } on WebSocketException {
    // Its message is the URL, which names what was asked for on every path.
    return const Frame(failure: 'no upgrade');
  } on Exception catch (e) {
    return Frame(failure: 'no upgrade (${e.runtimeType})');
  }
  try {
    link.send(
      Ask.subscribe,
      requestId: 'r1',
      name: probe.connector.resourceName(kit.settings.endpoint.projectId),
      headers: _frameHeaders(kit, probe.token),
      operation: probe.operation,
      variables: probe.variables,
    );
    return await link.next(const Duration(seconds: 10)) ??
        const Frame(failure: 'upgraded, then nothing for 10 s');
  } finally {
    await link.close();
  }
}

/// Whether [frame], the first answer on a WebSocket path, came from Data Connect. When the
/// operation is [served] (stage B) only data counts. In stage A nothing can be served: a response
/// counts, and so does an error that names what was asked for, where a wrong path gives a bare
/// "Not Found" (the emulator) or no upgrade (production).
bool reachedDataConnect(Frame frame, {required bool served}) {
  if (served) {
    return frame.data != null;
  }
  final String message = frame.failureMessage ?? '';
  return frame.failure == null ||
      message.contains('kit-no-such') ||
      message.contains('KitNoSuch');
}

Future<CheckResult> _socketPath(Kit kit) async {
  final _Probe probe = await _Probe.of(kit);
  final List<String> working = <String>[];
  for (final MapEntry<String, Uri> form
      in kit.wire.socketUrls(probe.connector).entries) {
    final Frame frame = await _firstSocketFrame(kit, probe, form.value);
    final String message = kit.redactor.text(frame.failureMessage ?? '');
    kit.note(
      '${form.key}: ${frame.failure ?? 'a response'}${message.isEmpty ? '' : ', "$message"'}'
      '${frame.failure == null && frame.data == null ? ' without data' : ''}',
    );
    if (reachedDataConnect(frame, served: kit.users.isNotEmpty)) {
      working.add(form.key);
    }
  }
  return working.isEmpty
      ? const CheckResult(
          Status.inconclusive,
          'No path form reached Data Connect; see the lines above.',
        )
      : CheckResult(
          Status.pass,
          'Measured: reached with the ${working.join(' and the ')}.',
        );
}

// ---------------------------------------------------------------------------------------------
// Stage B.

Future<CheckResult> _roundTrip(Kit kit) async {
  final List<String> bad = <String>[];
  for (final Via via in Via.values) {
    final KitClient client = kit.client(via);
    final String id = newId();
    final String title = 'Round trip ${via.label}';
    try {
      await kit.write(
        () => client.client.executeMutation(
          'CreateBook',
          variables: kit.bookVariables(id, title),
        ),
      );
      final Map<String, Object?> data = await client.client.executeQuery(
        'BookById',
        variables: <String, Object?>{'id': id},
      );
      final Object? book = data['book'];
      if (book is! Map<String, Object?> || book['title'] != title) {
        bad.add('${via.label}: the book did not come back as it was written');
      }
      await kit.write(
        () => client.client.executeMutation(
          'DeleteBook',
          variables: <String, Object?>{'id': id},
        ),
      );
    } on DataConnectException catch (e) {
      bad.add('${via.label}: ${describe(e)}');
      kit.note('${via.label}: "${kit.redactor.text(e.serverMessage ?? '')}"');
    }
  }
  return bad.isEmpty
      ? const CheckResult(
          Status.pass,
          'A book was created, read and deleted on both transports.',
        )
      : CheckResult(Status.fail, '${bad.join('; ')}.');
}

/// The number literals of [fields] in the raw JSON [body], as they were written.
Map<String, String> numberLiterals(String body, List<String> fields) =>
    <String, String>{
      for (final String field in fields)
        field:
            RegExp(
              '"$field"\\s*:\\s*("?-?[0-9][0-9.eE+-]*"?)',
            ).firstMatch(body)?.group(1) ??
            'absent',
    };

Future<CheckResult> _numbers(Kit kit) async {
  final Answer raw = await kit.wire.run(
    Via.rest,
    kit.cached,
    'BookById',
    <String, Object?>{'id': kit.rows.alpha},
    token: await kit.a.token(),
  );
  final String? body = raw.body;
  if (!raw.ok || body == null) {
    return CheckResult(
      Status.inconclusive,
      'The raw query gave ${raw.status}.',
    );
  }
  // The kit's own constants, not data of anyone: they are printed as they came.
  final Map<String, String> literals = numberLiterals(body, const <String>[
    'pages',
    'price',
    'rating',
    'big',
  ]);
  final List<String> bad = <String>[];
  for (final Via via in Via.values) {
    final Map<String, Object?> data = await kit
        .client(via)
        .client
        .executeQuery(
          'BookById',
          variables: <String, Object?>{'id': kit.rows.alpha},
        );
    final Map<String, Object?> book = data['book']! as Map<String, Object?>;
    final Map<String, Object?> author = book['author']! as Map<String, Object?>;
    if (book['pages'] != 7 ||
        book['pages'] is! int ||
        book['price'] != 3 ||
        book['price'] is! int ||
        author['rating'] != 2.5 ||
        author['big'] != '9007199254740993') {
      bad.add(via.label);
    }
  }
  final String wire = literals.entries
      .map((MapEntry<String, String> e) => '${e.key} ${e.value}')
      .join(', ');
  return CheckResult(
    bad.isEmpty ? Status.pass : Status.fail,
    'REST writes $wire (stored: Int 7, Float 3.0, Float 2.5, Int64 9007199254740993); the client '
    '${bad.isEmpty ? 'reads the same values on both transports' : 'reads another value on ${bad.join(' and ')}'}.',
  );
}

Future<CheckResult> _signedOut(Kit kit) async {
  bool ok = true;
  final List<String> seen = <String>[];
  for (final Via via in Via.values) {
    final KitClient client = kit.client(via, signedOut: true);
    final String code = await _codeOf(
      () => client.client.executeQuery(
        'RunRows',
        variables: <String, Object?>{'runId': kit.runId},
      ),
    );
    seen.add('${via.label}: $code after ${client.requests} request(s)');
    ok = ok && code == 'unauthenticated' && client.requests == 1;
  }
  return CheckResult(ok ? Status.pass : Status.fail, '${seen.join('; ')}.');
}

/// The code of the error [action] ends with, with the code of the first GraphQL error; `ok`
/// without one.
Future<String> _codeOf(Future<Object?> Function() action) async {
  try {
    await action();
    return 'ok';
  } on DataConnectOperationException<Object?> catch (e) {
    return '${e.code}/${e.errors.first.extensions['code'] ?? 'no code'}';
  } on DataConnectException catch (e) {
    return e.code;
  }
}

Future<CheckResult> _sameErrors(Kit kit) async {
  final Map<String, List<String>> codes = <String, List<String>>{};
  for (final Via via in Via.values) {
    final DataConnect client = kit.client(via).client;
    Future<void> see(String name, Future<Object?> Function() action) async =>
        (codes[name] ??= <String>[]).add(await _codeOf(action));
    await see('a missing variable', () => client.executeQuery('RunRows'));
    await see(
      'a second row with one primary key',
      () => kit.write(
        () => client.executeMutation(
          'CreateAuthor',
          variables: kit.authorVariables(kit.rows.ann, 'Second Ann'),
        ),
      ),
    );
    await see(
      'an unknown operation',
      () => client.executeQuery('KitNoSuchOperation'),
    );
  }
  codes.forEach(
    (String name, List<String> c) =>
        kit.note('$name: gRPC ${c[0]}, REST ${c[1]}'),
  );
  final bool same = codes.values.every((List<String> c) => c[0] == c[1]);
  final bool expected =
      codes['an unknown operation']!.first == 'not-found' &&
      codes['a missing variable']!.first != 'ok' &&
      codes['a second row with one primary key']!.first.startsWith(
        'partial-error',
      );
  return CheckResult(
    same && expected ? Status.pass : Status.fail,
    same
        ? 'Both transports give the same codes${expected ? '' : ', but not the expected ones'}.'
        : 'The codes differ; see the lines above.',
  );
}

Future<CheckResult> _refusedMutation(Kit kit) async {
  final String good = await kit.a.token();
  final String spoiled = spoilToken(good, emulator: kit.settings.emulator);
  final List<String> bad = <String>[];
  final List<String> unclear = <String>[];
  for (final Via via in Via.values) {
    for (final (String name, String? token) in <(String, String?)>[
      ('no token', null),
      ('a token with a wrong signature', spoiled),
    ]) {
      final String label = '$name on ${via.label}';
      final String id = newId();
      final Map<String, Object?> author = kit.authorVariables(id, 'Refused');
      final Answer refused = await kit.write(
        () => kit.wire.run(
          via,
          kit.cached,
          'CreateAuthor',
          author,
          mutation: true,
          token: token,
        ),
      );
      kit.note('$label: ${refused.status}${_message(kit, refused)}');
      if (refused.code != 'unauthenticated') {
        (refused.ok ? bad : unclear).add(
          '$label was answered ${refused.status}',
        );
        continue;
      }
      // The primary key is the witness: a mutation that ran in spite of the refusal took it.
      final Answer again = await kit.mutate('CreateAuthor', author);
      if (!again.ok) {
        (again.errors.any(
                  (GraphqlError e) => e.extensions['code'] == 'ALREADY_EXISTS',
                )
                ? bad
                : unclear)
            .add('$label: the same insert as a user then gave ${again.status}');
      }
    }
    final String id = newId();
    // The rule this fact is for (departure 1): refused, token refreshed, sent once more.
    final KitClient client = kit.client(
      via,
      provider: TokenProvider(
        kit.a.uid,
        ({required bool forceRefresh}) async => forceRefresh ? good : spoiled,
      ),
    );
    final String code = await _codeOf(
      () => kit.write(
        () => client.client.executeMutation(
          'CreateAuthor',
          variables: kit.authorVariables(id, 'Retried'),
        ),
      ),
    );
    kit.note(
      'the client on ${via.label}, a refused token and then a good one: $code after '
      '${client.requests} requests',
    );
    if (code != 'ok' || client.requests != 2) {
      bad.add(
        'the client on ${via.label} ended with $code after ${client.requests} requests',
      );
    }
  }
  if (bad.isNotEmpty) {
    return CheckResult(Status.fail, '${bad.join('; ')}.');
  }
  return unclear.isNotEmpty
      ? CheckResult(Status.inconclusive, '${unclear.join('; ')}.')
      : const CheckResult(
          Status.pass,
          'Every refused insert left its primary key free, and the client sent a refused mutation once '
          'more with the new token, on both transports.',
        );
}

Future<CheckResult> _preflight(Kit kit) async {
  final _Probe probe = await _Probe.of(kit);
  const String origin = 'http://localhost:8080';
  final (int status, Map<String, String> headers) = await kit.wire.preflight(
    probe.connector,
    origin,
  );
  final String? allowed = headers['access-control-allow-origin'];
  final Set<String> names = <String>{
    for (final String name
        in (headers['access-control-allow-headers'] ?? '').split(','))
      name.trim().toLowerCase(),
  };
  final List<String> missing = names.contains('*')
      ? const <String>[]
      : <String>[
          for (final String name in const <String>[
            'content-type',
            'x-client-version',
            'x-firebase-appcheck',
            'x-firebase-auth-token',
            'x-firebase-gmpid',
            'x-goog-api-client',
          ])
            if (!names.contains(name)) name,
        ];
  final bool originOk = allowed == origin || allowed == '*';
  final bool ok = status >= 200 && status < 300 && originOk && missing.isEmpty;
  return CheckResult(
    ok ? Status.pass : Status.fail,
    'HTTP $status, the origin is ${originOk ? '' : 'not '}allowed, '
    '${missing.isEmpty ? 'every header of the client is allowed' : 'not allowed: ${missing.join(', ')}'}.',
  );
}

// ---------------------------------------------------------------------------------------------
// P12, P16, P17.

/// A query of the fixture: its variables and the table of the object at each path.
class _Query {
  const _Query(this.name, this.variables, this.tables);

  final String name;
  final Map<String, Object?> variables;
  final Map<String, String> tables;
}

const String _book = 'KitBook';
const String _author = 'KitAuthor';

List<_Query> _queries(Kit kit) {
  final Map<String, Object?> run = <String, Object?>{'runId': kit.runId};
  final Map<String, Object?> alpha = <String, Object?>{'id': kit.rows.alpha};
  const Map<String, String> list = <String, String>{
    'books': _book,
    'books.author': _author,
  };
  return <_Query>[
    _Query('BookById', alpha, const <String, String>{
      'book': _book,
      'book.author': _author,
      'book.editor': _author,
    }),
    _Query('BookParts', alpha, const <String, String>{
      'book': _book,
      'book.author': _author,
    }),
    _Query('BooksByTitle', run, list),
    _Query('BooksByTitleDown', run, list),
    _Query('AuthorsWithBooks', run, const <String, String>{
      'authors': _author,
      'authors.books': _book,
      'authors.books.editor': _author,
    }),
    _Query(
      'Nothing',
      <String, Object?>{'runId': '${kit.runId}-none', 'id': newId()},
      const <String, String>{'books': _book, 'book': _book},
    ),
    _Query(
      'Twins',
      <String, Object?>{'id': kit.rows.twin},
      const <String, String>{'book': _book, 'author': _author},
    ),
    _Query('AliasTitle', alpha, const <String, String>{'book': _book}),
    _Query('BookCount', run, const <String, String>{}),
    // What user B may read too.
    _Query(
      'BookById',
      <String, Object?>{'id': kit.rows.beta},
      const <String, String>{'book': _book, 'book.author': _author},
    ),
  ];
}

/// Runs every query on both transports of [connector] and keeps and prints what came.
Future<List<String>> _observe(
  Kit kit,
  ConnectorConfig connector,
  KitUser user,
  Iterable<_Query> queries,
) async {
  final List<String> refused = <String>[];
  final String token = await user.token();
  for (final _Query query in queries) {
    String? before;
    for (final Via via in Via.values) {
      final Answer answer = await kit.wire.run(
        via,
        connector,
        query.name,
        query.variables,
        token: token,
      );
      final Map<String, Object?>? data = answer.data;
      final String where =
          '${query.name}, ${via.label}, ${connector.connector}, user ${user.name}';
      if (!answer.ok || data == null) {
        refused.add('$where: ${answer.status}');
        kit.note('$where: ${answer.status}${_message(kit, answer)}');
        continue;
      }
      final Observation seen = Observation(
        query: query.name,
        transport: via.label,
        connector: connector.connector,
        user: user.name,
        data: data,
        extensions: answer.extensions,
        parsed: answer.response!,
        tables: query.tables,
      );
      kit.observations.add(seen);
      final List<String> lines = metadataLines(kit.redactor, seen);
      final String now = lines.join('\n');
      if (now == before) {
        kit.note('$where: the same as ${Via.values.first.label}');
      } else {
        kit.note('$where:');
        lines.forEach(kit.note);
      }
      before = now;
    }
  }
  return refused;
}

/// The data and the metadata of [seen], redacted. Fields that REST sends with their default value
/// (`"entityIds": []`, `"maxAge": null`) are left out, so that the two transports compare.
List<String> metadataLines(Redactor redactor, Observation seen) {
  final Object? extensions = seen.extensions;
  final List<String> lines = <String>[
    '  data ${jsonEncode(redactor.value(_sorted(seen.data)))}',
  ];
  if (extensions == null) {
    return lines..add('  extensions: none');
  }
  if (extensions is! Map<String, Object?> ||
      extensions['dataConnect'] is! List<Object?>) {
    return lines
      ..add('  extensions: ${jsonEncode(redactor.value(extensions))}');
  }
  for (final MapEntry<String, Object?> other in extensions.entries) {
    if (other.key != 'dataConnect') {
      lines.add(
        '  extensions.${redactor.fieldName(other.key)}: ${jsonEncode(redactor.value(other.value))}',
      );
    }
  }
  for (final Object? entry in seen.entries) {
    lines.add('  ${redactor.entry(_withoutDefaults(entry))}');
  }
  return lines;
}

Object? _sorted(Object? json) => switch (json) {
  final Map<String, Object?> map => <String, Object?>{
    for (final String key in map.keys.toList()..sort()) key: _sorted(map[key]),
  },
  final List<Object?> list => list.map(_sorted).toList(),
  _ => json,
};

Object? _withoutDefaults(Object? entry) => entry is! Map<String, Object?>
    ? entry
    : <String, Object?>{
        for (final MapEntry<String, Object?> field in entry.entries)
          if (field.key == 'path' ||
              !(field.value == null ||
                  field.value == '' ||
                  field.value == 'ACTION_UNSPECIFIED' ||
                  (field.value is List<Object?> &&
                      (field.value! as List<Object?>).isEmpty)))
            field.key: field.value,
      };

Iterable<Observation> _of(
  Kit kit, {
  required ConnectorConfig connector,
  String user = 'A',
  Via? via,
}) => kit.observations.where(
  (Observation o) =>
      o.connector == connector.connector &&
      o.user == user &&
      (via == null || o.transport == via.label),
);

CheckResult _withRefusals(CheckResult result, List<String> refused) =>
    refused.isEmpty
    ? result
    : CheckResult(
        result.status == Status.pass ? Status.fail : result.status,
        '${result.summary} These queries were refused: ${refused.join('; ')}.',
      );

Future<CheckResult> _metadataCached(Kit kit) async {
  final List<String> refused = await _observe(
    kit,
    kit.cached,
    kit.a,
    _queries(kit),
  );
  return _withRefusals(
    judgePresence(_of(kit, connector: kit.cached).toList(), expected: true),
    refused,
  );
}

Future<CheckResult> _metadataPlain(Kit kit) async {
  final List<String> refused = await _observe(
    kit,
    kit.plain,
    kit.a,
    _queries(kit),
  );
  return _withRefusals(
    judgePresence(_of(kit, connector: kit.plain).toList(), expected: false),
    refused,
  );
}

/// The result of a check that needs metadata when P12-A found none; null when it found some.
CheckResult? _withoutMetadata(Kit kit) =>
    _of(kit, connector: kit.cached).any((Observation o) => o.namesEntities)
    ? null
    : const CheckResult(
        Status.skipped,
        'P12-A found no entity ids on the connector with clientCache, so there is nothing to check',
      );

Future<CheckResult> _judge(
  Kit kit,
  CheckResult Function(List<Observation> all) judge,
) async =>
    _withoutMetadata(kit) ?? judge(_of(kit, connector: kit.cached).toList());

Future<CheckResult> _parser(Kit kit) => _judge(kit, judgeParser);

Future<CheckResult> _identity(Kit kit) => _judge(kit, judgeIdentity);

const CacheSettings _cache = CacheSettings(maxAge: Duration(minutes: 10));

Future<Map<String, Object?>> _fetch(DataConnect client, _Query query) =>
    client.executeQuery(
      query.name,
      variables: query.variables,
      fetchPolicy: FetchPolicy.serverOnly,
    );

/// The cached result of [query], or null for a miss.
Future<Map<String, Object?>?> _cachedResult(
  DataConnect client,
  _Query query,
) async {
  try {
    return await client.executeQuery(
      query.name,
      variables: query.variables,
      fetchPolicy: FetchPolicy.cacheOnly,
    );
  } on DataConnectException catch (e) {
    if (e.errorCode == DataConnectExceptionCode.cacheMiss) {
      return null;
    }
    rethrow;
  }
}

Object? _titleOf(Map<String, Object?>? data) {
  final Object? book = data?['book'];
  return book is Map<String, Object?> ? book['title'] : null;
}

Future<CheckResult> _sharing(Kit kit) async {
  final CheckResult? skipped = _withoutMetadata(kit);
  if (skipped != null) {
    return skipped;
  }
  final List<String> bad = <String>[];
  for (final (ConnectorConfig connector, bool shares)
      in <(ConnectorConfig, bool)>[
        (kit.cached, true),
        (
          kit.plain,
          _of(
            kit,
            connector: kit.plain,
          ).any((Observation o) => o.namesEntities),
        ),
      ]) {
    for (final Via via in Via.values) {
      final String where = '${via.label}, ${connector.connector}';
      final DataConnect client = kit
          .client(via, connector: connector, cache: _cache)
          .client;
      final _Query one = _Query('BookById', <String, Object?>{
        'id': kit.rows.alpha,
      }, const <String, String>{});
      final _Query list = _Query('BooksByTitle', <String, Object?>{
        'runId': kit.runId,
      }, const <String, String>{});
      final Object? older = _titleOf(await _fetch(client, one));
      final String newer = 'Alpha ${newId().substring(0, 8)}';
      // Renamed by a raw request: a mutation of the client itself would end the freshness of its
      // cache, which is not what this check is about.
      final Answer renamed = await kit.mutate('RenameBook', <String, Object?>{
        'id': kit.rows.alpha,
        'title': newer,
      });
      if (!renamed.ok) {
        return CheckResult(
          Status.inconclusive,
          'Renaming the book gave ${renamed.status}.',
        );
      }
      await _fetch(client, list);
      final Map<String, Object?>? cached = await _cachedResult(client, one);
      final Object? shown = _titleOf(cached);
      final String said = cached == null
          ? 'a miss'
          : shown == newer
          ? 'the newer title'
          : shown == older
          ? 'the older title'
          : 'another title';
      kit.note('$where: the cached BookById shows $said');
      if (shown != (shares ? newer : older)) {
        bad.add('$where: $said');
      }
    }
  }
  return bad.isEmpty
      ? const CheckResult(
          Status.pass,
          'With metadata the cached result of one query shows the value another query brought; without it, '
          'each result stays as it was received. On both transports.',
        )
      : CheckResult(Status.fail, '${bad.join('; ')}.');
}

/// Fetches [queries] in order with one cached client, then compares each cached result with what
/// was received. The names of those that differ.
Future<List<String>> _cachedEqualsReceived(
  Kit kit,
  Via via,
  List<_Query> queries,
) async {
  final DataConnect client = kit.client(via, cache: _cache).client;
  final List<(_Query, Map<String, Object?>)> received =
      <(_Query, Map<String, Object?>)>[];
  for (final _Query query in queries) {
    received.add((query, await _fetch(client, query)));
  }
  final List<String> bad = <String>[];
  for (final (_Query query, Map<String, Object?> data) in received) {
    final Map<String, Object?>? cached = await _cachedResult(client, query);
    if (cached == null || !sameJson(cached, data)) {
      bad.add(
        '${query.name} on ${via.label}: ${cached == null ? 'a miss' : 'another value'}',
      );
    }
  }
  return bad;
}

Future<CheckResult> _rebuild(Kit kit) async {
  final CheckResult? skipped = _withoutMetadata(kit);
  if (skipped != null) {
    return skipped;
  }
  final CheckResult each = judgeRebuild(
    _of(kit, connector: kit.cached).toList(),
  );
  final List<String> bad = <String>[
    for (final Via via in Via.values)
      ...await _cachedEqualsReceived(kit, via, _queries(kit)),
  ];
  return bad.isEmpty
      ? CheckResult(
          each.status,
          '${each.summary} In one cache, after all queries, every result still equals what was received.',
        )
      : CheckResult(
          Status.fail,
          '${each.summary} In one cache, after all queries: ${bad.join('; ')}.',
        );
}

Future<CheckResult> _parts(Kit kit) async {
  final CheckResult? skipped = _withoutMetadata(kit);
  if (skipped != null) {
    return skipped;
  }
  final List<_Query> queries = _queries(kit).take(2).toList();
  final List<String> bad = <String>[
    for (final Via via in Via.values) ...<String>[
      ...await _cachedEqualsReceived(kit, via, queries),
      ...await _cachedEqualsReceived(kit, via, queries.reversed.toList()),
    ],
  ];
  return bad.isEmpty
      ? const CheckResult(
          Status.pass,
          'BookById and BookParts select different fields of one book and one author; each cached result '
          'keeps exactly its own fields, in either order.',
        )
      : CheckResult(Status.fail, '${bad.join('; ')}.');
}

Future<CheckResult> _alias(Kit kit) async {
  final CheckResult? skipped = _withoutMetadata(kit);
  if (skipped != null) {
    return skipped;
  }
  final Map<String, Object?> id = <String, Object?>{'id': kit.rows.alpha};
  final Answer second = await kit.wire.run(
    Via.grpc,
    kit.cached,
    'AliasGenre',
    id,
    token: await kit.a.token(),
  );
  if (second.code == 'not-found') {
    return const CheckResult(
      Status.skipped,
      'AliasGenre is not deployed: the compiler refuses one alias for two scalars of a type in a '
      'connector with clientCache (dataconnect/alias_conflict.gql.txt), so the case cannot arise',
    );
  }
  final String? wrong = await _mixed(
    kit,
    Via.grpc,
    _Query('AliasTitle', id, const <String, String>{}),
    _Query('AliasGenre', id, const <String, String>{}),
  );
  return wrong == null
      ? const CheckResult(
          Status.pass,
          'The cached title is not changed by the genre under the same alias.',
        )
      : CheckResult(Status.fail, 'WRONG DATA: $wrong.');
}

/// Fetches [first] and then [second] with one cached client. Null when the cached result of
/// [first] is still what was received, or a miss; else what is wrong.
Future<String?> _mixed(
  Kit kit,
  Via via,
  _Query first,
  _Query second, {
  String? secondName,
}) async {
  final String other = secondName ?? second.name;
  final DataConnect client = kit.client(via, cache: _cache).client;
  final Map<String, Object?> one = await _fetch(client, first);
  final Map<String, Object?> two = await _fetch(client, second);
  if (sameJson(one, two)) {
    throw StateError('The two queries gave the same result.');
  }
  final Map<String, Object?>? cached = await _cachedResult(client, first);
  if (cached == null) {
    kit.note('${first.name} on ${via.label}: a miss after $other');
    return null;
  }
  return sameJson(cached, one)
      ? null
      : 'after $other, the cached ${first.name} on ${via.label} shows '
            '${sameJson(cached, two) ? 'the result of the other' : 'another value'}';
}

Future<CheckResult> _inlineLists(Kit kit) async {
  final CheckResult? skipped = _withoutMetadata(kit);
  if (skipped != null) {
    return skipped;
  }
  final Map<String, Object?> id = <String, Object?>{'id': kit.rows.ann};
  _Query counted(String title) => _Query('CountTitled', <String, Object?>{
    ...id,
    'title': title,
  }, const <String, String>{});
  final List<String> bad = <String>[
    for (final Via via in Via.values) ...<String>[
      ?await _mixed(
        kit,
        via,
        counted('Gamma'),
        counted('No such title'),
        secondName: r'CountTitled with another $title',
      ),
      ?await _mixed(
        kit,
        via,
        _Query('SumPages', id, const <String, String>{}),
        _Query('SumPrice', id, const <String, String>{}),
      ),
    ],
  ];
  return bad.isEmpty
      ? const CheckResult(
          Status.pass,
          'A count with another variable, or a sum under the same alias, does not change a cached result.',
        )
      : CheckResult(Status.fail, 'WRONG DATA: ${bad.join('; ')}.');
}

Future<CheckResult> _empty(Kit kit) => _judge(kit, (List<Observation> all) {
  final List<(Observation, List<Object>)> paths =
      <(Observation, List<Object>)>[];
  void find(Observation o, Object? value, List<Object> path) {
    if (value is Map<String, Object?>) {
      value.forEach((String field, Object? child) {
        final List<Object> at = <Object>[...path, field];
        final bool relation = o.tables.containsKey(
          at.whereType<String>().join('.'),
        );
        if ((child == null && relation) ||
            (child is List<Object?> && child.isEmpty) ||
            field == 'totals') {
          paths.add((o, at));
        }
        find(o, child, at);
      });
    } else if (value is List<Object?>) {
      for (int i = 0; i < value.length; i++) {
        final List<Object> at = <Object>[...path, i];
        if (path.last == 'totals') {
          paths.add((o, at));
        }
        find(o, value[i], at);
      }
    }
  }

  for (final Observation o in all) {
    if (o.transport == Via.grpc.label) {
      find(o, o.data, <Object>[]);
    }
  }
  return judgeEmpty(paths);
});

Future<CheckResult> _acrossUsers(Kit kit) async {
  final CheckResult? skipped = _withoutMetadata(kit);
  if (skipped != null) {
    return skipped;
  }
  final List<String> refused = await _observe(
    kit,
    kit.cached,
    kit.b,
    _queries(kit).where((_Query q) => q.name == 'BookById'),
  );
  return _withRefusals(
    compareIds(
      _of(kit, connector: kit.cached),
      _of(kit, connector: kit.cached, user: 'B'),
      between: 'for two users',
    ),
    refused,
  );
}

Future<CheckResult> _acrossTransports(Kit kit) async =>
    _withoutMetadata(kit) ??
    compareIds(
      _of(kit, connector: kit.cached, via: Via.grpc),
      _of(kit, connector: kit.cached, via: Via.rest),
      between: 'on gRPC and REST',
    );

Future<CheckResult> _acrossConnectors(Kit kit) async {
  final CheckResult? skipped = _withoutMetadata(kit);
  if (skipped != null) {
    return skipped;
  }
  final List<String> refused = await _observe(
    kit,
    kit.second,
    kit.a,
    _queries(kit).where((_Query q) => q.name == 'BookById'),
  );
  final CheckResult two = compareIds(
    _of(kit, connector: kit.cached),
    _of(kit, connector: kit.second),
    between: 'in two connectors with clientCache',
  );
  if (refused.isNotEmpty) {
    return CheckResult(
      Status.inconclusive,
      '${two.summary} Refused: ${refused.join('; ')}.',
    );
  }
  return _of(kit, connector: kit.plain).any((Observation o) => o.namesEntities)
      ? CheckResult(
          two.status,
          '${two.summary} ${compareIds(
            _of(kit, connector: kit.cached),
            _of(kit, connector: kit.plain),
            between: 'with and without clientCache',
          ).summary}',
        )
      : CheckResult(
          two.status,
          '${two.summary} The connector without clientCache has no ids to compare (P12-B).',
        );
}

Future<CheckResult> _maxAge(Kit kit) async {
  if (kit.observations.isEmpty) {
    return const CheckResult(
      Status.skipped,
      'no query answered in P12-A and P12-B',
    );
  }
  final List<String> seen = <String>[
    for (final ConnectorConfig connector in <ConnectorConfig>[
      kit.cached,
      kit.plain,
    ])
      '${connector.connector}: ${_orNone(valuesOf(_of(kit, connector: connector), 'maxAge'))}',
  ];
  return CheckResult(
    Status.pass,
    'Measured: maxAge in ${seen.join('; ')}. Actions of queries: '
    '${_orNone(valuesOf(_of(kit, connector: kit.cached), 'action'))}.',
  );
}

String _orNone(Set<String> values) {
  final Iterable<String> safe = values.map(
    (String v) => RegExp(r'^[A-Za-z0-9_.]{1,40}$').hasMatch(v) ? v : '<other>',
  );
  return safe.isEmpty ? 'none' : (safe.toList()..sort()).join(', ');
}

Future<CheckResult> _mutationMetadata(Kit kit) async {
  final Set<String> actions = <String>{};
  int withIds = 0;
  int all = 0;
  final Map<String, Set<String>> queryIds = idsByRow(
    _of(kit, connector: kit.cached),
  );
  bool? sameAsQuery;
  for (final ConnectorConfig connector in <ConnectorConfig>[
    kit.cached,
    kit.plain,
  ]) {
    for (final Via via in Via.values) {
      final String id = newId();
      for (final (String operation, Map<String, Object?> variables)
          in <(String, Map<String, Object?>)>[
            ('CreateBook', kit.bookVariables(id, 'Mutated')),
            ('RenameBook', <String, Object?>{'id': id, 'title': 'Again'}),
            (
              'RenameBook',
              <String, Object?>{'id': kit.rows.beta, 'title': 'Beta'},
            ),
            ('DeleteBook', <String, Object?>{'id': id}),
          ]) {
        final Answer answer = await kit.mutate(
          operation,
          variables,
          via: via,
          connector: connector,
        );
        final String where = '$operation, ${via.label}, ${connector.connector}';
        final Map<String, Object?>? data = answer.data;
        if (!answer.ok || data == null) {
          kit.note('$where: ${answer.status}${_message(kit, answer)}');
          return CheckResult(
            Status.inconclusive,
            '$where was answered ${answer.status}.',
          );
        }
        all++;
        final Observation seen = Observation(
          query: operation,
          transport: via.label,
          connector: connector.connector,
          user: 'A',
          data: data,
          extensions: answer.extensions,
          parsed: answer.response!,
          tables: const <String, String>{'book': _book},
        );
        kit.note('$where:');
        metadataLines(kit.redactor, seen).forEach(kit.note);
        if (seen.namesEntities) {
          withIds++;
          if (connector == kit.cached) {
            actions.addAll(valuesOf(<Observation>[seen], 'action'));
          }
          for (final MapEntry<String, Set<String>> row in idsByRow(
            <Observation>[seen],
          ).entries) {
            final Set<String>? known = queryIds[row.key];
            if (known != null) {
              sameAsQuery =
                  (sameAsQuery ?? true) && known.containsAll(row.value);
            }
          }
        }
      }
    }
  }
  return CheckResult(
    Status.pass,
    'Measured: $withIds of $all mutation responses name entities; actions with clientCache: '
    '${_orNone(actions)}; '
    '${sameAsQuery == null
        ? 'no row to compare with a query'
        : sameAsQuery
        ? 'the ids are those of the queries'
        : 'the ids are NOT those of the queries'}.',
  );
}

// ---------------------------------------------------------------------------------------------
// P2.

Future<CheckResult> _push(Kit kit) async {
  final List<String> pushed = <String>[];
  final List<String> silent = <String>[];
  final _Probe probe = await _Probe.of(kit);
  for (final ConnectorConfig connector in <ConnectorConfig>[
    kit.cached,
    kit.plain,
  ]) {
    final Map<String, Future<StreamLink> Function()> links =
        <String, Future<StreamLink> Function()>{
          'gRPC stream': () async =>
              kit.wire.openGrpcStream(connector, token: probe.token),
          for (final MapEntry<String, Uri> form
              in kit.wire.socketUrls(connector).entries)
            'WebSocket, ${form.key}': () => kit.wire.openSocket(form.value),
        };
    for (final MapEntry<String, Future<StreamLink> Function()> entry
        in links.entries) {
      final String where = '${entry.key}, ${connector.connector}';
      final bool? result = await _pushOver(
        kit,
        where,
        connector,
        entry.value,
        probe.token,
      );
      if (result != null) {
        (result ? pushed : silent).add(where);
      }
    }
  }
  if (pushed.isEmpty && silent.isEmpty) {
    return const CheckResult(
      Status.inconclusive,
      'No stream gave a first result; see the lines above.',
    );
  }
  return CheckResult(
    pushed.isEmpty ? Status.inconclusive : Status.pass,
    'Measured: ${pushed.isEmpty ? 'no push within ${kit.settings.pushWait.inSeconds} s' : 'a push on ${pushed.join('; ')}'}'
    '${pushed.isEmpty || silent.isEmpty ? '' : '; none on ${silent.join('; ')}'}.',
  );
}

/// Subscribes over one stream, changes a book and waits. True when the change was pushed, null
/// when the subscription never started.
Future<bool?> _pushOver(
  Kit kit,
  String where,
  ConnectorConfig connector,
  Future<StreamLink> Function() open,
  String? token,
) async {
  final StreamLink link;
  try {
    link = await open();
  } on Exception catch (e) {
    kit.note('$where: not opened (${e.runtimeType})');
    return null;
  }
  String show(Frame? frame) => frame == null
      ? 'nothing'
      : frame.failure != null
      ? '${frame.failure}${frame.failureMessage == null ? '' : ', "${kit.redactor.text(frame.failureMessage!)}"'}'
      : 'data ${frame.data == null ? 'absent' : 'present'}, '
            'data_etag ${frame.etag.isEmpty ? 'empty' : 'of ${frame.etag.length} characters'}, '
            'cancelled ${frame.cancelled}, ${frame.errorCount} errors, '
            'extensions ${frame.extensions == null ? 'absent' : 'present'}';
  Future<String> rename() async {
    final String title = 'Beta ${newId().substring(0, 8)}';
    final Answer answer = await kit.mutate('RenameBook', <String, Object?>{
      'id': kit.rows.beta,
      'title': title,
    }, connector: connector);
    if (!answer.ok) {
      throw StateError('RenameBook was answered ${answer.status}');
    }
    return title;
  }

  /// Waits for a frame whose data holds [title]; the last frame seen, and whether it did.
  Future<(Frame?, bool)> waitFor(String title, Duration wait) async {
    final Stopwatch watch = Stopwatch()..start();
    Frame? last;
    while (watch.elapsed < wait) {
      final Frame? frame = await link.next(wait - watch.elapsed);
      if (frame == null) {
        break;
      }
      last = frame;
      if (jsonEncode(frame.data).contains(title)) {
        return (frame, true);
      }
    }
    return (last, false);
  }

  try {
    link.send(
      Ask.subscribe,
      requestId: 'r1',
      name: connector.resourceName(kit.settings.endpoint.projectId),
      headers: _frameHeaders(kit, token),
      operation: 'LiveBooks',
      variables: <String, Object?>{'runId': kit.runId},
    );
    final Frame? first = await link.next(const Duration(seconds: 10));
    kit.note('$where: first ${show(first)}');
    if (first == null || first.data == null) {
      return null;
    }
    final Stopwatch watch = Stopwatch()..start();
    final (Frame? push, bool pushed) = await waitFor(
      await rename(),
      kit.settings.pushWait,
    );
    kit.note(
      pushed
          ? '$where: pushed ${watch.elapsedMilliseconds} ms after the mutation was sent, ${show(push)}'
          : '$where: no push, last ${show(push)}',
    );
    final String etag = (push?.data == null ? first : push!).etag;
    link.send(Ask.resume, requestId: 'r1', etag: etag.isEmpty ? null : etag);
    kit.note(
      '$where: resume ${etag.isEmpty ? 'without an etag' : 'with the last etag'}: '
      '${show(await link.next(const Duration(seconds: 3)))}',
    );
    link.send(Ask.cancel, requestId: 'r1');
    kit.note(
      '$where: cancel: ${show(await link.next(const Duration(seconds: 2)))}',
    );
    if (pushed) {
      final (_, bool after) = await waitFor(
        await rename(),
        const Duration(seconds: 3),
      );
      kit.note(
        '$where: a change after cancel is ${after ? 'STILL pushed' : 'not pushed'}',
      );
    }
    return pushed;
  } finally {
    await link.close();
  }
}
