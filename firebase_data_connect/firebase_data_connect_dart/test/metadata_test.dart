// Spec 3.5, 5.4 rule 4, 5.5 rules 1 and 3, 5.6 rule 6, departures 6.1-8 and 6.2-11: the exact
// headers per platform and caller type, the API key only in the REST query, and the app id and
// API key checks.
//
// test/goldens/metadata.json maps platform → caller type → headers, with `<auth>`, `<appcheck>`,
// `<version>` (the package version), `<runtime>` (the Dart runtime of the VM) and `<grpc>` (the
// grpc version) in place of the values that vary. The golden file is read, and the gRPC server is
// run, by test/goldens/metadata_hybrid.dart on the VM, so this file runs in a browser too.
import 'dart:async';
import 'dart:convert';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart/src/transport/rest/rest_transport.dart';
import 'package:firebase_data_connect_dart/src/version.dart';
import 'package:test/test.dart';

import 'support/fake_tokens.dart';
import 'support/fake_transport.dart';
import 'support/mock_rest.dart';

const ConnectorConfig _connector = ConnectorConfig(
  location: 'us-central1',
  serviceId: 'items',
  connector: 'default',
);

const String _hybrid = '/test/goldens/metadata_hybrid.dart';

const String _connectorPath =
    '/v1/projects/demo-dc-test/locations/us-central1/services/items/connectors/default';

/// The headers `package:grpc` itself puts on every call; every other header is the package's.
const Set<String> _grpcProtocolHeaders = <String>{
  ':method',
  ':scheme',
  ':path',
  ':authority',
  'grpc-timeout',
  'grpc-accept-encoding',
  'grpc-encoding',
  'content-type',
  'te',
  'user-agent',
};

late Map<String, Object?> _golden;

Future<Map<String, Object?>> _loadGolden() async {
  final Object? text = await spawnHybridUri(
    _hybrid,
    message: 'golden',
  ).stream.first;
  return jsonDecode(text! as String) as Map<String, Object?>;
}

/// The golden headers of [platform] and [caller], with the placeholders filled in.
Map<String, String> _expected(
  String platform,
  CallerSdkType caller, {
  String grpc = '<grpc>',
}) {
  final Map<String, Object?> rows = _golden[platform]! as Map<String, Object?>;
  final Map<String, Object?> row = rows[caller.name]! as Map<String, Object?>;
  return <String, String>{
    for (final MapEntry<String, Object?> entry in row.entries)
      entry.key: (entry.value! as String)
          .replaceAll('<auth>', fakeAuthToken)
          .replaceAll('<appcheck>', fakeAppCheckToken)
          .replaceAll('<version>', packageVersion)
          .replaceAll('<runtime>', dartRuntimeVersion)
          .replaceAll('<grpc>', grpc)
          // On the VM the REST transport runs with the VM's runtime; in a browser this is no-op.
          .replaceAll('gl-dart/web ', 'gl-dart/$dartRuntimeVersion '),
  };
}

FirebaseApp _signedInApp({
  String? appId = fakeAppId,
  String? apiKey = fakeApiKey,
}) {
  final FirebaseApp app = newTestApp(appId: appId, apiKey: apiKey);
  installAuth(app, FakeAuthProvider());
  app.appCheckProvider = FakeAppCheckProvider();
  return app;
}

/// A `DataConnect` on the REST transport, on the VM as in a browser.
DataConnect _rest(
  FirebaseApp app,
  MockRestClient client, {
  CallerSdkType caller = CallerSdkType.base,
}) => DataConnect(
  app,
  connector: _connector,
  callerSdkType: caller,
  httpClient: client,
  transportFactory: RestTransport.new,
);

Map<String, String> _lowercased(Map<String, String> headers) =>
    <String, String>{
      for (final MapEntry<String, String> entry in headers.entries)
        entry.key.toLowerCase(): entry.value,
    };

/// The plaintext gRPC server of the hybrid isolate and the metadata of the calls it got.
final class _GrpcServer {
  _GrpcServer._(this._sink);

  final StreamSink<Object?> _sink;
  final Completer<void> _ready = Completer<void>();
  final List<List<List<String>>> _calls = <List<List<String>>>[];
  final List<String> paths = <String>[];
  late final int port;
  late final String grpcVersion;

  static Future<_GrpcServer> start() async {
    final channel = spawnHybridUri(_hybrid, message: 'grpc');
    final _GrpcServer server = _GrpcServer._(channel.sink);
    channel.stream.listen(server._onMessage);
    await server._ready.future;
    return server;
  }

  void _onMessage(Object? message) {
    final Map<Object?, Object?> map = message! as Map<Object?, Object?>;
    if (!_ready.isCompleted) {
      port = map['port']! as int;
      grpcVersion = map['grpcVersion']! as String;
      _ready.complete();
      return;
    }
    paths.add(map['path']! as String);
    _calls.add(<List<String>>[
      for (final Object? pair in map['metadata']! as List<Object?>)
        <String>[
          for (final Object? part in pair! as List<Object?>) part! as String,
        ],
    ]);
  }

  /// The name and value pairs of call [index], in the order they were sent.
  Future<List<List<String>>> call(int index) async {
    while (_calls.length <= index) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    return _calls[index];
  }

  Future<void> stop() => _sink.close();
}

void main() {
  setUpAll(() async {
    _golden = await _loadGolden();
  });

  group('gRPC metadata', () {
    for (final CallerSdkType caller in CallerSdkType.values) {
      test('exact headers, in order, for a ${caller.name} caller', () async {
        final _GrpcServer server = await _GrpcServer.start();
        addTearDown(server.stop);
        final DataConnect dc = DataConnect(
          _signedInApp(),
          connector: _connector,
          callerSdkType: caller,
          emulatorHost: '127.0.0.1:${server.port}',
        );
        addTearDown(dc.close);

        await dc.executeQuery('ListItems');
        await dc.executeMutation('CreateItem');
        final Map<String, String> expected = _expected(
          'vm',
          caller,
          grpc: server.grpcVersion,
        );
        for (int index = 0; index < 2; index++) {
          final List<List<String>> pairs = await server.call(index);
          final List<List<String>> own = <List<String>>[
            for (final List<String> pair in pairs)
              if (!_grpcProtocolHeaders.contains(pair[0])) pair,
          ];
          expect(own, <List<String>>[
            for (final MapEntry<String, String> entry in expected.entries)
              <String>[entry.key, entry.value],
          ]);
          expect(
            pairs.firstWhere((List<String> pair) => pair[0] == 'content-type'),
            <String>['content-type', 'application/grpc'],
          );
        }
        expect(server.paths, <String>[
          '/google.firebase.dataconnect.v1.ConnectorService/ExecuteQuery',
          '/google.firebase.dataconnect.v1.ConnectorService/ExecuteMutation',
        ]);
      }, testOn: 'vm');
    }

    test('no API key on gRPC', () async {
      final _GrpcServer server = await _GrpcServer.start();
      addTearDown(server.stop);
      final DataConnect dc = DataConnect(
        _signedInApp(),
        connector: _connector,
        emulatorHost: '127.0.0.1:${server.port}',
      );
      addTearDown(dc.close);

      await dc.executeQuery('ListItems');
      final List<List<String>> pairs = await server.call(0);
      for (final List<String> pair in pairs) {
        expect(pair[0], isNot(anyOf('x-goog-api-key', 'key', 'authorization')));
        expect(pair[1], isNot(contains(fakeApiKey)));
      }
      expect(server.paths.single, isNot(contains('key')));
    }, testOn: 'vm');

    test('a gRPC call without an API key is sent', () async {
      final _GrpcServer server = await _GrpcServer.start();
      addTearDown(server.stop);
      final DataConnect dc = DataConnect(
        _signedInApp(apiKey: null),
        connector: _connector,
        emulatorHost: '127.0.0.1:${server.port}',
      );
      addTearDown(dc.close);

      expect(await dc.executeQuery('ListItems'), <String, Object?>{});
      expect(server.paths, hasLength(1));
    }, testOn: 'vm');
  });

  group('REST headers', () {
    for (final CallerSdkType caller in CallerSdkType.values) {
      test('exact headers for a ${caller.name} caller', () async {
        final MockRestClient client = MockRestClient();
        final DataConnect dc = _rest(_signedInApp(), client, caller: caller);
        addTearDown(dc.close);

        await dc.executeQuery('ListItems');
        await dc.executeMutation('CreateItem');
        final Map<String, String> expected = _expected('web', caller);
        expect(client.requests, hasLength(2));
        for (final RecordedRequest request in client.requests) {
          expect(_lowercased(request.headers), expected);
        }
      });
    }

    test('gl-dart/web on the web', () async {
      final MockRestClient client = MockRestClient();
      // The default transport of the platform: REST in a browser.
      final DataConnect dc = DataConnect(
        _signedInApp(),
        connector: _connector,
        httpClient: client,
      );
      addTearDown(dc.close);

      await dc.executeQuery('ListItems');
      expect(
        client.requests.single.header('x-goog-api-client'),
        'gl-dart/web fire/$packageVersion',
      );
      expect(
        _lowercased(client.requests.single.headers),
        _expected('web', CallerSdkType.base),
      );
    }, testOn: 'browser');
  });

  group('?key= only on REST with a key', () {
    test('the REST URL carries the key as its only query parameter', () async {
      final MockRestClient client = MockRestClient();
      final DataConnect dc = _rest(_signedInApp(), client);
      addTearDown(dc.close);

      await dc.executeQuery('ListItems');
      await dc.executeMutation('CreateItem');
      final List<Uri> urls = <Uri>[
        for (final RecordedRequest request in client.requests) request.url,
      ];
      expect(urls.map((Uri url) => url.path), <String>[
        '$_connectorPath:executeQuery',
        '$_connectorPath:executeMutation',
      ]);
      for (final Uri url in urls) {
        expect(url.scheme, 'https');
        expect(url.host, 'firebasedataconnect.googleapis.com');
        expect(url.port, 443);
        expect(url.queryParametersAll, <String, List<String>>{
          'key': <String>[fakeApiKey],
        });
      }
      for (final RecordedRequest request in client.requests) {
        for (final String value in request.headers.values) {
          expect(value, isNot(contains(fakeApiKey)), reason: 'not in a header');
        }
      }
    });

    test(
      'REST without an API key: StateError, nothing sent, no token asked',
      () async {
        final FirebaseApp app = newTestApp(apiKey: null);
        final FakeAuthProvider auth = FakeAuthProvider();
        installAuth(app, auth);
        final MockRestClient client = MockRestClient();
        final DataConnect dc = _rest(app, client);
        addTearDown(dc.close);

        await expectLater(
          dc.executeQuery('ListItems'),
          throwsA(
            isA<StateError>().having(
              (StateError e) => e.message,
              'message',
              contains('apiKey'),
            ),
          ),
        );
        expect(client.requests, isEmpty);
        expect(auth.calls, isEmpty);
      },
    );
  });

  group('a missing app id or API key', () {
    test(
      'a missing app id is a StateError at the first call, nothing sent',
      () async {
        final FirebaseApp app = newTestApp(appId: null);
        final FakeAuthProvider auth = FakeAuthProvider();
        installAuth(app, auth);
        final FakeTransport transport = FakeTransport();
        // Not at construction.
        final DataConnect dc = DataConnect(
          app,
          connector: _connector,
          transportFactory: transport.create,
        );
        addTearDown(dc.close);

        for (final Future<Object?> Function() call
            in <Future<Object?> Function()>[
              () => dc.executeQuery('ListItems'),
              () => dc.executeMutation('CreateItem'),
            ]) {
          await expectLater(
            call(),
            throwsA(
              isA<StateError>().having(
                (StateError e) => e.message,
                'message',
                contains('appId'),
              ),
            ),
          );
        }
        expect(transport.configs, isEmpty);
        expect(transport.calls, isEmpty);
        expect(auth.calls, isEmpty);
      },
    );

    test('a missing app id on REST: nothing sent', () async {
      final MockRestClient client = MockRestClient();
      final DataConnect dc = _rest(_signedInApp(appId: null), client);
      addTearDown(dc.close);

      await expectLater(dc.executeQuery('ListItems'), throwsStateError);
      expect(client.requests, isEmpty);
    });

    test('a missing API key is no error on the VM', () async {
      final FakeTransport transport = FakeTransport();
      final DataConnect dc = DataConnect(
        _signedInApp(apiKey: null),
        connector: _connector,
        transportFactory: transport.create,
      );
      addTearDown(dc.close);

      await dc.executeQuery('ListItems');
      expect(transport.calls, hasLength(1));
      expect(transport.configs.single.apiKey, isNull);
    }, testOn: 'vm');

    test('a missing API key is a StateError at the first web call', () async {
      final FirebaseApp app = newTestApp(apiKey: null);
      final FakeAuthProvider auth = FakeAuthProvider();
      installAuth(app, auth);
      final FakeTransport transport = FakeTransport();
      final DataConnect dc = DataConnect(
        app,
        connector: _connector,
        transportFactory: transport.create,
      );
      addTearDown(dc.close);

      await expectLater(
        dc.executeQuery('ListItems'),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            contains('apiKey'),
          ),
        ),
      );
      expect(transport.configs, isEmpty);
      expect(auth.calls, isEmpty);
    }, testOn: 'browser');
  });

  group('app id or API key refused by isHeaderValue at construction', () {
    // Each value holds SENTINEL, which the error must not repeat.
    const List<String> badValues = <String>[
      '1:SENTINEL:web:x\n',
      '1:SENTINEL:web:x\r\nX-Injected: 1',
      ' 1:SENTINEL:web:x',
      '1:SENTINEL:web:x ',
      '1:SENTINEL:web:é',
      '1:SENTINEL:web:\u0000',
    ];
    for (final String option in <String>['appId', 'apiKey']) {
      for (final String value in badValues) {
        test('$option ${jsonEncode(value)} names the option only', () {
          final FakeTransport transport = FakeTransport();
          expect(
            () => DataConnect(
              newTestApp(
                appId: option == 'appId' ? value : fakeAppId,
                apiKey: option == 'apiKey' ? value : fakeApiKey,
              ),
              connector: _connector,
              transportFactory: transport.create,
            ),
            throwsA(
              isA<ArgumentError>().having(
                (ArgumentError e) => '$e ${e.message} ${e.invalidValue}',
                'text',
                allOf(contains(option), isNot(contains('SENTINEL'))),
              ),
            ),
          );
          expect(transport.configs, isEmpty);
        });
      }
    }
  });
}
