// The production verification kit (tool/verify_production.dart) without a real project: the
// evaluation of entity metadata (fact P12) on hand-built responses, what may be printed, the
// options that must stop it before anything is sent, and the fixture it needs. The last group runs
// it against the emulator when FIREBASE_DATA_CONNECT_KIT_EMULATOR names one that serves the kit's
// fixture (tool/verify_production_data_connect/README.md says how to start it).
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:firebase_data_connect_dart/src/proto/google/protobuf/index.dart'
    as pb;
import 'package:firebase_data_connect_dart/src/proto/index.dart' as pb;
import 'package:firebase_data_connect_dart/src/transport/grpc/struct_codec.dart';
import 'package:firebase_data_connect_dart/src/transport/rest/rest_decode.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:protobuf/protobuf.dart';
import 'package:test/test.dart';

import '../../tool/verify_production.dart';
import '../../tool/verify_production/checks.dart';
import '../../tool/verify_production/entities.dart';
import '../../tool/verify_production/kit.dart';
import '../../tool/verify_production/report.dart';
import '../../tool/verify_production/wire.dart';

typedef _Json = Map<String, Object?>;

const Map<String, String> _tables = <String, String>{
  'book': 'KitBook',
  'books': 'KitBook',
  'books.author': 'KitAuthor',
  'author': 'KitAuthor',
};

/// A REST response with [data] and the entries [metadata], read by the client's decoder.
Observation _rest(_Json data, Object? metadata, {String user = 'A'}) {
  final Object? extensions = metadata == null
      ? null
      : <String, Object?>{'dataConnect': metadata};
  final WireResult parsed = decodeSuccessBody(
    utf8.encode(
      jsonEncode(<String, Object?>{'data': data, 'extensions': extensions}),
    ),
  );
  return Observation(
    query: 'Q',
    transport: 'REST',
    connector: 'c',
    user: user,
    data: data,
    extensions: extensions,
    parsed: parsed as WireResponse,
    tables: _tables,
  );
}

_Json _entry(List<Object> path, {String? id, List<Object?>? ids}) =>
    <String, Object?>{
      'path': path,
      'entityId': id ?? '',
      'entityIds': ids ?? <Object?>[],
      'action': 'LIST',
      'maxAge': null,
    };

_Json _bookList() => <String, Object?>{
  'books': <Object?>[
    <String, Object?>{
      'id': 'b1',
      'title': 'One',
      'author': <String, Object?>{'id': 'a1', 'name': 'Ann'},
    },
    <String, Object?>{'id': 'b2', 'title': 'Two', 'author': null},
  ],
};

List<Object?> _bookListMetadata() => <Object?>[
  _entry(<Object>['books'], ids: <Object?>['E-b1', 'E-b2']),
  _entry(<Object>['books', 0, 'author'], id: 'E-a1'),
];

void main() {
  group('P12 on hand-built responses:', () {
    test('valid metadata passes every judgement', () {
      final List<Observation> all = <Observation>[
        _rest(_bookList(), _bookListMetadata()),
        _rest(
          <String, Object?>{
            'book': <String, Object?>{'id': 'x', 'title': 'Twin'},
            'author': <String, Object?>{'id': 'x', 'name': 'Twin'},
          },
          <Object?>[
            _entry(<Object>['book'], id: 'E-bx'),
            _entry(<Object>['author'], id: 'E-ax'),
          ],
        ),
      ];
      expect(judgePresence(all, expected: true).status, Status.pass);
      expect(judgeParser(all).status, Status.pass);
      expect(judgeParser(all).summary, contains('5 objects'));
      expect(judgeIdentity(all).status, Status.pass);
      expect(judgeRebuild(all).status, Status.pass);
      expect(valuesOf(all, 'action'), <String>{'LIST'});
      expect(valuesOf(all, 'maxAge'), isEmpty);
    });

    test('no metadata: missing where it is expected, inconclusive after', () {
      final List<Observation> all = <Observation>[_rest(_bookList(), null)];
      expect(judgePresence(all, expected: true).status, Status.fail);
      expect(judgePresence(all, expected: false).status, Status.pass);
      expect(judgeParser(all).status, Status.inconclusive);
      expect(judgeIdentity(all).status, Status.inconclusive);
      expect(judgeRebuild(all).status, Status.inconclusive);
    });

    test('malformed metadata, and metadata that does not fit, fail', () {
      for (final Object metadata in <Object>[
        'a text',
        <Object?>['a text'],
        <Object?>[
          _entry(<Object>['books', 1.5], id: 'E'),
        ],
        <Object?>[
          _entry(<Object>['books'], ids: <Object?>['E-b1', '']),
        ],
        // One id for two elements.
        <Object?>[
          _entry(<Object>['books'], ids: <Object?>['E-b1']),
        ],
        // An id at a null relation, and a path to nothing.
        <Object?>[
          _entry(<Object>['books', 1, 'author'], id: 'E'),
        ],
        <Object?>[
          _entry(<Object>['films'], id: 'E'),
        ],
      ]) {
        expect(
          judgeParser(<Observation>[_rest(_bookList(), metadata)]).status,
          Status.fail,
          reason: '$metadata',
        );
      }
    });

    test('a row without an id is named, and is not a pass', () {
      final CheckResult result = judgeParser(<Observation>[
        _rest(_bookList(), _bookListMetadata()..removeLast()),
      ]);
      expect(result.status, Status.inconclusive);
      expect(result.summary, contains('["books",0,"author"]'));
    });

    test('one id for rows of two tables fails and says so', () {
      final CheckResult result = judgeIdentity(<Observation>[
        _rest(
          <String, Object?>{
            'book': <String, Object?>{'id': 'x'},
            'author': <String, Object?>{'id': 'x'},
          },
          <Object?>[
            _entry(<Object>['book'], id: 'E-x'),
            _entry(<Object>['author'], id: 'E-x'),
          ],
        ),
      ]);
      expect(result.status, Status.fail);
      expect(result.summary, contains('in different tables'));
    });

    test('ids that change between two queries of one user fail', () {
      _Json book() => <String, Object?>{
        'book': <String, Object?>{'id': 'b1'},
      };
      expect(
        judgeIdentity(<Observation>[
          _rest(book(), <Object?>[
            _entry(<Object>['book'], id: 'E-1'),
          ]),
          _rest(book(), <Object?>[
            _entry(<Object>['book'], id: 'E-2'),
          ]),
        ]).status,
        Status.fail,
      );
    });

    test('ids of two users: the same, different, or nothing in common', () {
      Observation of(String user, String id, [String row = 'b1']) => _rest(
        <String, Object?>{
          'book': <String, Object?>{'id': row},
        },
        <Object?>[
          _entry(<Object>['book'], id: id),
        ],
        user: user,
      );
      CheckResult compare(Observation a, Observation b) => compareIds(
        <Observation>[a],
        <Observation>[b],
        between: 'for two users',
      );
      expect(compare(of('A', 'E-1'), of('B', 'E-1')).summary, contains('SAME'));
      final CheckResult differ = compare(of('A', 'E-1'), of('B', 'E-2'));
      expect(differ.status, Status.pass);
      expect(differ.summary, contains('DIFFER'));
      expect(
        compare(of('A', 'E-1'), of('B', 'E-1', 'b2')).status,
        Status.inconclusive,
      );
    });

    test('an entry with an id for an empty list or a null fails', () {
      final _Json data = <String, Object?>{'books': <Object?>[], 'book': null};
      final List<Object> books = <Object>['books'];
      final List<Object> book = <Object>['book'];
      final Observation fine = _rest(data, <Object?>[_entry(books)]);
      expect(
        judgeEmpty(<(Observation, List<Object>)>[
          (fine, books),
          (fine, book),
        ]).status,
        Status.pass,
      );
      final Observation odd = _rest(data, <Object?>[_entry(book, id: 'E')]);
      expect(
        judgeEmpty(<(Observation, List<Object>)>[(odd, book)]).status,
        Status.fail,
      );
    });

    test(
      'gRPC metadata becomes the JSON of REST, unknown fields are named',
      () {
        final pb.DataConnectProperties entry = pb.DataConnectProperties(
          path: pb.ListValue(
            values: <pb.Value>[
              pb.Value(stringValue: 'books'),
              pb.Value(numberValue: 0),
            ],
          ),
          entityId: 'E-1',
          action: pb.Action.GET,
        );
        entry.mergeFromBuffer(
          (CodedBufferWriter()..writeField(9, PbFieldType.O3, 1)).toBuffer(),
        );
        final Answer answer = grpcAnswer(
          encodeStruct(<String, Object?>{'books': <Object?>[]}),
          const <pb.GraphqlError>[],
          pb.GraphqlResponseExtensions(
            dataConnect: <pb.DataConnectProperties>[entry],
          ),
        );
        expect(answer.extensions, <String, Object?>{
          'dataConnect': <Object?>[
            <String, Object?>{
              'path': <Object?>['books', 0],
              'entityId': 'E-1',
              'action': 'GET',
              'unknown_field_9': true,
            },
          ],
        });
        expect(answer.response!.entityIds.single.entityId, 'E-1');
      },
    );
  });

  group('redaction:', () {
    final Redactor redactor = Redactor(key: <int>[1, 2, 3]);

    test('values become stable digests, names and shape stay', () {
      final Object? shown = redactor.value(<String, Object?>{
        'title': 'My secret title',
        'pages': 412,
        'again': 'My secret title',
        'none': null,
        'a name with spaces and data': true,
      });
      final String text = jsonEncode(shown);
      expect(text, isNot(contains('secret')));
      expect(text, isNot(contains('412')));
      expect(text, isNot(contains('spaces')));
      final _Json map = shown! as _Json;
      expect(map['title'], map['again']);
      expect(map['title'], matches(r'^s#[0-9a-f]{8}$'));
      expect(map.containsKey('none'), isTrue);
    });

    test('digests differ between runs', () {
      expect(Redactor().entityId('E-1'), isNot(Redactor().entityId('E-1')));
    });

    test(
      'a metadata entry shows its path, action and max age, not its ids',
      () {
        final String line = redactor.entry(<String, Object?>{
          'path': <Object?>['books', 0, 'author'],
          'entityId': 'opaque-entity-id',
          'entityIds': <Object?>['opaque-1', 7],
          'action': 'GET',
          'maxAge': '3600s',
          'ttl': 'some text',
        });
        expect(line, startsWith('["books",0,"author"] entityId=id#'));
        expect(line, contains('action=GET maxAge=3600s ttl="s#'));
        expect(line, isNot(contains('opaque')));
        expect(line, isNot(contains('some text')));
        expect(redactor.entry('free text'), isNot(contains('free text')));
      },
    );

    test('tokens, keys, emails and row ids leave a message', () {
      final Redactor withSecrets = Redactor()
        ..addSecret('user-uid-1', 'uid A')
        ..addSecret('odd-key', 'API key');
      final String token = emulatorToken('somebody');
      const String row = '2845074c-e052-46cd-9627-1a67b1a8ea06';
      const String key = 'AIzaSyA00000000000000000000000000000000';
      final String text = withSecrets.text(
        'a $token b $key c me@example.com d $row e user-uid-1 f odd-key g '
        '${row.replaceAll('-', '')} h Bearer abc.def\n operation "Nope" not found',
      );
      for (final String secret in <String>[
        token.split('.')[1],
        key,
        'me@example',
        row,
        row.replaceAll('-', ''),
        'user-uid-1',
        'odd-key',
        'abc.def',
      ]) {
        expect(text, isNot(contains(secret)));
      }
      expect(text, contains('operation "Nope" not found'));
      expect(text, contains('<uid A>'));
    });

    test('a secret cut by the length limit is not left in part', () {
      final Redactor withSecrets = Redactor()..addSecret('SECRETVALUE', 'x');
      final String text = withSecrets.text('${'a ' * 5}SECRETVALUE', limit: 14);
      expect(text, isNot(contains('SEC')));
    });

    test('an error body keeps its form and loses its debug details', () {
      final String shown = redactor.errorBody(
        jsonEncode(<String, Object?>{
          'code': 16,
          'message': 'unauthenticated',
          'details': <Object?>[
            <String, Object?>{'debugDetails': 'SELECT x Params: [Ann]'},
          ],
        }),
      );
      expect(shown, contains('"code":16,"message":"unauthenticated"'));
      expect(shown, contains('<22 characters>'));
      expect(shown, isNot(contains('Ann')));
      expect(redactor.errorBody('<html>x</html>'), '<html>x</html>');
    });

    test('a spoiled token is never the good one', () {
      expect(spoilToken('h.p.Abc', emulator: false), 'h.p.Bbc');
      expect(spoilToken('h.p.xbc', emulator: false), 'h.p.Abc');
      expect(spoilToken('h.p.', emulator: true), 'h.p');
      expect(() => spoilToken('opaque', emulator: false), throwsStateError);
    });
  });

  group('the stream frames:', () {
    test(
      'a request has the field numbers of connector_stream_service.proto',
      () {
        final UnknownFieldSet fields = UnknownFieldSet()
          ..mergeFromCodedBufferReader(
            CodedBufferReader(
              encodeStreamRequest(
                Ask.subscribe,
                requestId: 'r1',
                name: 'n',
                operation: 'Live',
                variables: <String, Object?>{'a': 1},
                etag: 'e',
              ),
            ),
          );
        String text(int tag) =>
            utf8.decode(fields.getField(tag)!.lengthDelimited.single);
        expect(<String>[text(1), text(2), text(8)], <String>['n', 'r1', 'e']);
        final pb.ExecuteQueryRequest body = pb.ExecuteQueryRequest.fromBuffer(
          fields.getField(3)!.lengthDelimited.single,
        );
        expect(body.operationName, 'Live');
        expect(decodeStruct(body.variables), <String, Object?>{'a': 1});
      },
    );

    test('a response is read on both links', () {
      final CodedBufferWriter writer = CodedBufferWriter()
        ..writeField(1, PbFieldType.OS, 'r1')
        ..writeField(
          2,
          PbFieldType.OY,
          encodeStruct(<String, Object?>{'a': 'b'}).writeToBuffer(),
        )
        ..writeField(4, PbFieldType.OS, 'tag')
        ..writeField(5, PbFieldType.OB, true);
      for (final Frame frame in <Frame>[
        decodeStreamResponse(writer.toBuffer()),
        decodeSocketFrame(
          '{"result":{"requestId":"r1","data":{"a":"b"},"dataEtag":"tag","cancelled":true}}',
        ),
      ]) {
        expect(frame.failure, isNull);
        expect(frame.requestId, 'r1');
        expect(frame.data, <String, Object?>{'a': 'b'});
        expect(frame.etag, 'tag');
        expect(frame.cancelled, isTrue);
      }
      expect(
        decodeSocketFrame('{"code":5,"message":"Not Found"}').failure,
        'not-found',
      );
      expect(decodeSocketFrame('no json').failure, 'unreadable');
      expect(
        decodeStreamResponse(Uint8List.fromList(<int>[255])).failure,
        'unreadable',
      );
    });
  });

  test(
    'P1 counts an answer of Data Connect, never a path without an upgrade',
    () {
      const Frame response = Frame();
      const Frame named = Frame(
        failure: 'not-found',
        failureMessage: 'service "kit-no-such-service" was not found',
      );
      const Frame bare = Frame(
        failure: 'not-found',
        failureMessage: 'Not Found',
      );
      const Frame closed = Frame(failure: 'no upgrade');
      expect(
        <bool>[
          for (final Frame frame in <Frame>[response, named, bare, closed])
            reachedDataConnect(frame, served: false),
        ],
        <bool>[true, true, false, false],
      );
      expect(
        <bool>[
          for (final Frame frame in <Frame>[
            const Frame(data: <String, Object?>{}),
            response,
            named,
            closed,
          ])
            reachedDataConnect(frame, served: true),
        ],
        <bool>[true, false, false, false],
      );
    },
  );

  test('number literals are read as they were written', () {
    expect(
      numberLiterals('{"a": 3.0, "b":-2e3, "c":"9007"}', <String>[
        'a',
        'b',
        'c',
        'd',
      ]),
      <String, String>{'a': '3.0', 'b': '-2e3', 'c': '"9007"', 'd': 'absent'},
    );
  });

  group('options:', () {
    const String key = 'FAKE-KIT-API-KEY';
    const List<String> project = <String>[
      '--project-id=demo-kit-test',
      '--app-id=1:0:web:kittest',
      '--api-key=$key',
    ];

    Future<(int, String)> run(List<String> arguments) async {
      final StringBuffer out = StringBuffer();
      final KitRun run = await runKit(
        arguments,
        out: out,
        environment: const <String, String>{},
      );
      expect(run.results, isEmpty);
      expect('$out', isNot(contains(key)));
      return (run.exitCode, '$out');
    }

    test(
      'a real project without --yes: the plan, nothing sent, exit 2',
      () async {
        for (final String stage in <String>['a', 'b']) {
          final (int code, String out) = await run(<String>[
            '--stage=$stage',
            ...project,
          ]);
          expect(code, 2);
          expect(out, contains('the REAL project'));
          expect(out, contains('Nothing was done. Pass --yes'));
        }
      },
    );

    test('missing and bad values: exit 2, before anything is sent', () async {
      for (final List<String> arguments in <List<String>>[
        project,
        <String>['--stage=c', ...project],
        <String>['--stage=b', '--yes'],
        <String>['--stage=b', '--yes', ...project, '--location=US Central'],
        <String>['--stage=b', '--yes', ...project, '--connector=kit-plain'],
        <String>['--stage=b', '--yes', ...project, 'extra'],
        <String>['--stage=b', '--push-wait=0', ...project],
        <String>['--stage=b', '--yes', '--project-id=a/b', ...project.skip(1)],
      ]) {
        expect((await run(arguments)).$1, 2, reason: '$arguments');
      }
    });

    test('an unknown option: exit 64, and its text is not repeated', () async {
      final (int code, String out) = await run(<String>[
        '--stage=a',
        '--apikey=$key',
      ]);
      expect(code, 64);
      expect(out, contains('unknown'));
    });

    test('--emulator takes this machine only, and no project', () async {
      for (final List<String> arguments in <List<String>>[
        <String>['--emulator=firebasedataconnect.googleapis.com:443'],
        <String>['--emulator=192.168.1.4:9531'],
        <String>['--emulator=127.0.0.1'],
        <String>['--emulator=127.0.0.1:9531', ...project],
      ]) {
        expect(
          (await run(<String>['--stage=b', ...arguments])).$1,
          2,
          reason: '$arguments',
        );
      }
    });

    test('--help: exit 0', () async {
      expect((await run(<String>['--help'])).$1, 0);
    });
  });

  group('the fixture and the README:', () {
    final Directory kit = Directory(
      '../../tool/verify_production_data_connect',
    );
    String read(String path) => File('${kit.path}/$path').readAsStringSync();

    test('the connectors differ in clientCache only', () {
      for (final String file in <String>[
        'queries.gql',
        'live.gql',
        'mutations.gql',
      ]) {
        expect(
          read('dataconnect/kit-plain/$file'),
          read('dataconnect/kit-cache/$file'),
        );
      }
      expect(
        read('dataconnect/kit-cache/connector.yaml'),
        contains('\n    clientCache:\n'),
      );
      expect(
        read('dataconnect/kit-plain/connector.yaml'),
        isNot(contains('\n    clientCache:')),
      );
      final String two = read('dataconnect/kit-cache-two/queries.gql');
      expect(
        read('dataconnect/kit-cache/queries.gql'),
        contains(two.substring(two.indexOf('query BookById('))),
      );
    });

    test(
      'every operation needs a signed-in user and is bound to that user',
      () {
        int count = 0;
        for (final FileSystemEntity file in Directory(
          '${kit.path}/dataconnect',
        ).listSync(recursive: true)) {
          // `.dataconnect` holds what the emulator writes for editors.
          if (file is! File ||
              !file.path.endsWith('.gql') ||
              file.path.contains('/.dataconnect/')) {
            continue;
          }
          for (final String operation in file.readAsStringSync().split(
            RegExp(r'\n(?=query |mutation )'),
          )) {
            if (!RegExp('^(query|mutation) ').hasMatch(operation)) {
              continue;
            }
            count++;
            expect(operation, contains('@auth(level: USER)'));
            expect(operation, contains('auth.uid'));
          }
        }
        expect(count, greaterThan(20));
      },
    );

    test('the README has a row for every item', () {
      final String readme = read('README.md');
      for (final Check check in checks) {
        expect(readme, contains('| ${check.id} |'), reason: check.id);
      }
    });
  });

  final String? emulator =
      Platform.environment['FIREBASE_DATA_CONNECT_KIT_EMULATOR'];
  group(
    'against the emulator:',
    tags: 'emulator',
    skip: emulator == null
        ? 'FIREBASE_DATA_CONNECT_KIT_EMULATOR is not set (an emulator with the fixture of the kit).'
        : false,
    () {
      test(
        'Ctrl-C in a check: the rows are deleted, exit 130',
        timeout: const Timeout(Duration(minutes: 2)),
        () async {
          final StreamController<Object?> interrupts =
              StreamController<Object?>();
          final _WatchingSink out = _WatchingSink(
            '[P14] a mutation',
            () => interrupts.add(null),
          );
          final KitRun run = await runKit(
            <String>['--stage=b', '--emulator=$emulator'],
            out: out,
            environment: const <String, String>{},
            interrupts: interrupts.stream,
          );
          expect(run.exitCode, 130);
          expect(run.results.keys, isNot(contains('P2')));
          expect('$out', contains('Every row of the run was deleted'));
          expect('$out', contains('Interrupted'));
          await interrupts.close();
        },
      );

      for (final (ProcessSignal signal, int code) in <(ProcessSignal, int)>[
        (ProcessSignal.sigterm, 143),
        (ProcessSignal.sighup, 129),
      ]) {
        test(
          '$signal, sent twice, to the program: the rows are deleted, exit '
          '$code',
          testOn: '!windows',
          timeout: const Timeout(Duration(minutes: 2)),
          () async {
            final Process kit = await Process.start(
              Platform.resolvedExecutable,
              <String>[
                'tool/verify_production.dart',
                '--stage=b',
                '--emulator=$emulator',
              ],
            );
            addTearDown(() => kit.kill(ProcessSignal.sigkill));
            final StringBuffer out = StringBuffer();
            bool sent = false;
            final Future<void> errors = kit.stderr
                .transform(utf8.decoder)
                .forEach(out.write);
            await kit.stdout.transform(utf8.decoder).forEach((String text) {
              out.write(text);
              if (!sent && '$out'.contains('[P14] a mutation')) {
                sent = true;
                kit.kill(signal);
                Timer(const Duration(milliseconds: 20), () => kit.kill(signal));
              }
            });
            await errors;
            expect(await kit.exitCode, code, reason: '$out');
            expect(sent, isTrue);
            expect('$out', contains('Every row of the run was deleted'));
            expect('$out', contains('Interrupted'));
          },
        );
      }

      test(
        'a fixture that is not there: exit 2, nothing left',
        () async {
          final StringBuffer out = StringBuffer();
          final KitRun run = await runKit(
            <String>[
              '--stage=b',
              '--emulator=$emulator',
              '--connector=kit-nowhere',
            ],
            out: out,
            environment: const <String, String>{},
          );
          expect(run.exitCode, 2);
          expect(run.results, isEmpty);
          expect('$out', contains('does not answer RunRows'));
          expect('$out', contains('No row was written.'));
        },
        timeout: const Timeout(Duration(minutes: 2)),
      );
    },
  );
}

/// A sink that calls [_action] once when [_marker] is written.
class _WatchingSink extends StringBuffer {
  _WatchingSink(this._marker, this._action);

  final String _marker;
  final void Function() _action;
  bool _done = false;

  @override
  void writeln([Object? obj = '']) {
    super.writeln(obj);
    if (!_done && '$obj'.contains(_marker)) {
      _done = true;
      _action();
    }
  }
}
