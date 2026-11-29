// The emulator host (the shared rule E), the one clear-text warning, the `secure` flag of
// `DataConnectEmulator`, and its environment constructor. A TLS emulator's tokens are allowed through the origins, with no clear-text
// warning.
import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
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
    emulator: emulatorHost == null
        ? null
        : DataConnectEmulator.parse(emulatorHost, secure: emulatorSecure),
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
        emulator: DataConnectEmulator.parse('10.1.2.3:9399'),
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

  group('the DataConnectEmulator value', () {
    test('an invalid address is refused when the value is made', () {
      expect(
        () => DataConnectEmulator('sentinel.googleapis.com', 443),
        throwsArgumentError,
      );
      expect(() => DataConnectEmulator('localhost', 0), throwsArgumentError);
      expect(() => DataConnectEmulator.local(65536), throwsArgumentError);
    });

    test('the constructor, parse and local agree', () {
      expect(
        DataConnectEmulator('[::1]', 9399),
        DataConnectEmulator.parse('[::1]:9399'),
      );
      expect(
        DataConnectEmulator('LocalHost', 9399),
        DataConnectEmulator.parse('localhost:9399'),
      );
      expect(
        DataConnectEmulator.local(9399),
        DataConnectEmulator.parse('127.0.0.1:9399'),
      );
      expect(
        DataConnectEmulator.parse('localhost:9399').hashCode,
        DataConnectEmulator('localhost', 9399).hashCode,
      );
    });

    test('secure is part of the value', () {
      expect(
        DataConnectEmulator('localhost', 9399, secure: true),
        isNot(DataConnectEmulator('localhost', 9399)),
      );
      expect(DataConnectEmulator('localhost', 9399, secure: true).secure, true);
    });

    test('toString names the origin', () {
      expect(
        DataConnectEmulator('localhost', 9399).toString(),
        'DataConnectEmulator(http://localhost:9399)',
      );
      expect(
        DataConnectEmulator.parse('[::1]:9399', secure: true).toString(),
        'DataConnectEmulator(https://[::1]:9399)',
      );
    });
  });

  group('environment', () {
    test(
      'on the VM: FIREBASE_DATA_CONNECT_EMULATOR_HOST, trimmed, null when unset or empty',
      () {
        final String? variable = environmentVariable(
          'FIREBASE_DATA_CONNECT_EMULATOR_HOST',
        );
        expect(
          DataConnectEmulator.fromEnvironment(),
          variable == null ? isNull : DataConnectEmulator.parse(variable),
        );
        expect(
          DataConnectEmulator.fromEnvironment(secure: true)?.secure,
          variable == null ? isNull : isTrue,
        );
      },
      testOn: 'vm',
    );

    test('on the web: null', () {
      expect(DataConnectEmulator.fromEnvironment(), isNull);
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
