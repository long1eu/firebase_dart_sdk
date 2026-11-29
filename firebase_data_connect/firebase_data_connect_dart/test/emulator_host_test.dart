// The emulator host (the shared rule E), the one clear-text warning, the `secure` flag of
// `DataConnect.emulator`, and `DataConnect.emulatorFromEnvironment`. A TLS emulator's tokens are allowed through the origins, with no clear-text
// warning.
import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart/src/api/data_connect.dart'
    show debugDefaultLogger;
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:test/test.dart';

import 'support/fake_tokens.dart';
import 'support/fake_transport.dart';

const ConnectorConfig _connector = ConnectorConfig(
  location: 'us-central1',
  serviceId: 'items',
  connector: 'default',
);

/// A `DataConnect` whose app has the fake Auth and App Check providers, logging into [logs].
DataConnect _signedIn(
  String? emulatorHost,
  FakeTransport transport,
  List<String> logs, {
  bool emulatorSecure = false,
}) {
  final FirebaseApp app = newTestApp();
  installAuth(app, FakeAuthProvider());
  app.appCheckProvider = FakeAppCheckProvider();
  return DataConnect.test(
    app,
    connector: _connector,
    emulatorHost: emulatorHost,
    emulatorSecure: emulatorSecure,
    logger: logs.add,
    transportFactory: transport.create,
  );
}

void main() {
  group('rule E inputs', () {
    final Map<String, (String, int)> accepted = <String, (String, int)>{
      'localhost:9399': ('localhost', 9399),
      'LocalHost:9399': ('localhost', 9399),
      '127.0.0.1:9399': ('127.0.0.1', 9399),
      '10.0.2.2:9399': ('10.0.2.2', 9399),
      '[::1]:9399': ('::1', 9399),
      'emulator.internal:1': ('emulator.internal', 1),
      'emulator.internal:65535': ('emulator.internal', 65535),
    };
    accepted.forEach((String input, (String, int) target) {
      test('accepts "$input"', () async {
        final FakeTransport transport = FakeTransport();
        final DataConnect dc = _signedIn(input, transport, <String>[]);
        addTearDown(dc.close);

        await dc.executeQuery('ListItems');
        final TransportConfig config = transport.configs.single;
        expect(config.host, target.$1);
        expect(config.port, target.$2);
        expect(config.secure, isFalse);
        expect(config.origin.scheme, 'http');
        expect(transport.calls.single.authToken, fakeAuthToken);
      });
    });

    // Every refused input holds "sentinel", which the error must not repeat.
    const List<String> refused = <String>[
      '',
      'sentinel.test',
      'sentinel.test:',
      'sentinel.test:0',
      'sentinel.test:65536',
      'sentinel.test:-1',
      'sentinel.test:port',
      'http://sentinel.test:9399',
      'https://sentinel.test:9399',
      'user@sentinel.test:9399',
      'sentinel.test:9399/path',
      'sentinel.test:9399?q=1',
      ' sentinel.test:9399',
      'sentinel.test:9399 ',
      'sentinel..test:9399',
      '.sentinel.test:9399',
      'sentinel.test.:9399',
      '[sentinel]:9399',
      '[fe80::1%sentinel]:9399',
      'sentinel.googleapis.com:443',
      'firebasedataconnect.googleapis.com:443',
    ];
    for (final String input in refused) {
      test('refuses "$input" without repeating it', () {
        final FakeTransport transport = FakeTransport();
        expect(
          () => _signedIn(input, transport, <String>[]),
          throwsA(
            isA<ArgumentError>().having(
              (ArgumentError e) =>
                  '$e ${e.message} ${e.invalidValue}'.toLowerCase(),
              'text',
              allOf(
                isNot(contains('sentinel')),
                isNot(contains('firebasedataconnect')),
              ),
            ),
          ),
        );
        expect(transport.configs, isEmpty);
      });
    }

    test('without emulatorHost: production over TLS', () async {
      final FakeTransport transport = FakeTransport();
      final DataConnect dc = _signedIn(null, transport, <String>[]);
      addTearDown(dc.close);

      await dc.executeQuery('ListItems');
      final TransportConfig config = transport.configs.single;
      expect(config.host, 'firebasedataconnect.googleapis.com');
      expect(config.port, 443);
      expect(config.secure, isTrue);
    });
  });

  group('non-loopback warns once (through SHARED)', () {
    test('without a logger the warning goes to the default log', () async {
      final void Function(String message) previous = debugDefaultLogger;
      final List<String> logs = <String>[];
      debugDefaultLogger = logs.add;
      addTearDown(() => debugDefaultLogger = previous);
      final FirebaseApp app = newTestApp();
      installAuth(app, FakeAuthProvider());
      final FakeTransport transport = FakeTransport();
      final DataConnect dc = DataConnect.test(
        app,
        connector: _connector,
        emulatorHost: '10.1.2.3:9399',
        transportFactory: transport.create,
      );
      addTearDown(dc.close);

      await dc.executeQuery('ListItems');
      expect(logs.single, contains('clear text'));
      expect(logs.single, isNot(contains(fakeAuthToken)));
      expect(logs.single, isNot(contains('10.1.2.3')));
    });

    for (final String host in <String>['10.1.2.3:9399', '[fd00::1]:9399']) {
      test('$host in clear text: one warning over two calls', () async {
        final FakeTransport transport = FakeTransport();
        final List<String> logs = <String>[];
        final DataConnect dc = _signedIn(host, transport, logs);
        addTearDown(dc.close);

        await dc.executeQuery('ListItems');
        await dc.executeMutation('CreateItem');
        expect(logs, hasLength(1));
        expect(logs.single, contains('clear text'));
        expect(logs.single, isNot(contains(fakeAuthToken)));
        expect(logs.single, isNot(contains('10.1.2.3')));
        expect(logs.single, isNot(contains('fd00')));
        expect(transport.calls, hasLength(2));
        for (final FakeCall call in transport.calls) {
          expect(call.authToken, fakeAuthToken);
          expect(call.appCheckToken, fakeAppCheckToken);
        }
      });
    }

    for (final String host in <String>[
      'localhost:9399',
      '127.0.0.1:9399',
      '[::1]:9399',
    ]) {
      test('loopback $host: no warning', () async {
        final FakeTransport transport = FakeTransport();
        final List<String> logs = <String>[];
        final DataConnect dc = _signedIn(host, transport, logs);
        addTearDown(dc.close);

        await dc.executeQuery('ListItems');
        expect(logs, isEmpty);
        expect(transport.calls.single.authToken, fakeAuthToken);
      });
    }

    test('no warning while no token is sent', () async {
      final FakeTransport transport = FakeTransport();
      final List<String> logs = <String>[];
      final DataConnect dc = DataConnect.test(
        newTestApp(),
        connector: _connector,
        emulatorHost: '10.1.2.3:9399',
        logger: logs.add,
        transportFactory: transport.create,
      );
      addTearDown(dc.close);

      await dc.executeQuery('ListItems');
      expect(logs, isEmpty);
      expect(transport.calls.single.tokenHeaders, isEmpty);
    });

    test('a TLS emulator off this machine: tokens sent, no warning', () async {
      final FakeTransport transport = FakeTransport();
      final List<String> logs = <String>[];
      final DataConnect dc = _signedIn(
        '10.1.2.3:9399',
        transport,
        logs,
        emulatorSecure: true,
      );
      addTearDown(dc.close);

      await dc.executeQuery('ListItems');
      final TransportConfig config = transport.configs.single;
      expect(config.secure, isTrue);
      expect(config.origin, Uri(scheme: 'https', host: '10.1.2.3', port: 9399));
      expect(transport.calls.single.authToken, fakeAuthToken);
      expect(transport.calls.single.appCheckToken, fakeAppCheckToken);
      expect(logs, isEmpty);
    });
  });

  group('DataConnect.emulator', () {
    test('an invalid address is refused when the instance is made', () {
      for (final (String host, int port) in <(String, int)>[
        ('sentinel.googleapis.com', 443),
        ('localhost', 0),
        ('localhost', 65536),
        ('http://localhost', 9399),
        ('[::1', 9399),
      ]) {
        expect(
          () => DataConnect.emulator(
            newTestApp(),
            connector: _connector,
            host: host,
            port: port,
          ),
          throwsA(
            isA<ArgumentError>().having(
              (ArgumentError e) => e.message.toString(),
              'message',
              isNot(contains(host)),
            ),
          ),
          reason: '$host:$port',
        );
      }
    });

    test(
      'takes localhost by default, a name, an IPv4 and an IPv6 address',
      () async {
        for (final DataConnect dc in <DataConnect>[
          DataConnect.emulator(newTestApp(), connector: _connector, port: 9399),
          DataConnect.emulator(
            newTestApp(),
            connector: _connector,
            host: 'LocalHost',
            port: 9399,
            secure: true,
          ),
          DataConnect.emulator(
            newTestApp(),
            connector: _connector,
            host: '10.1.2.3',
            port: 9399,
          ),
          DataConnect.emulator(
            newTestApp(),
            connector: _connector,
            host: '[::1]',
            port: 9399,
          ),
          DataConnect.emulator(
            newTestApp(),
            connector: _connector,
            host: '::1',
            port: 9399,
          ),
        ]) {
          await dc.close();
        }
      },
    );
  });

  group('environment', () {
    test(
      'on the VM: FIREBASE_DATA_CONNECT_EMULATOR_HOST, trimmed, null when unset or empty',
      () {
        final String? variable = environmentVariable(
          'FIREBASE_DATA_CONNECT_EMULATOR_HOST',
        );
        final DataConnect? dc = DataConnect.emulatorFromEnvironment(
          newTestApp(),
          connector: _connector,
        );
        addTearDown(() => dc?.close());
        expect(dc, variable == null ? isNull : isNotNull);
      },
      testOn: 'vm',
    );

    test('on the web: null', () {
      expect(
        DataConnect.emulatorFromEnvironment(
          newTestApp(),
          connector: _connector,
        ),
        isNull,
      );
    }, testOn: 'browser');

    test('the constructor does not read it', () async {
      final FakeTransport transport = FakeTransport();
      final DataConnect dc = _signedIn(null, transport, <String>[]);
      addTearDown(dc.close);

      await dc.executeQuery('ListItems');
      expect(
        transport.configs.single.host,
        'firebasedataconnect.googleapis.com',
      );
    });
  });
}
