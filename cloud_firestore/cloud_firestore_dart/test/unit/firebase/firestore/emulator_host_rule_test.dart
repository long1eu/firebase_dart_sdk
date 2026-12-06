// With `sslEnabled: false` the host and the port of `Settings` must pass the one emulator host rule (EmulatorHost of
// _firebase_transport_dart): the table of the design note of 2026-12-06 and of its review, through every entry
// point of the main and the Lite library. Nothing here replaces the parser or `Settings`; the transports of the
// last groups only record.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
import 'package:cloud_firestore_dart/lite.dart' as lite;
import 'package:cloud_firestore_dart/src/firebase/firestore/core/database_info.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/lite/firestore.dart'
    show liteTransportOverride;
import 'package:cloud_firestore_dart/src/firebase/firestore/model/database_id.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/channel_options_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/datastore.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/firestore_transport.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/web/rest_transport.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/web/web_channel_transport.dart';
import 'package:cloud_firestore_dart/src/proto/google/firestore/v1/firestore.pbgrpc.dart'
    show FirestoreServiceBase;
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:grpc/grpc.dart'
    show GrpcError, Interceptor, Server, Service, ServiceCall, ServiceMethod;
import 'package:test/test.dart';

import 'remote/web/fake_http_client.dart';

const String _workstation = '8080-ws.cluster-x.cloudworkstations.dev';

/// Accepted without TLS: the host, the port and the host that is stored.
const List<(String, int, String)> _accepted = <(String, int, String)>[
  ('127.0.0.1', 8080, '127.0.0.1'),
  ('localhost', 8080, 'localhost'),
  ('localhost', 443, 'localhost'),
  ('localhost', 1, 'localhost'),
  ('localhost', 65535, 'localhost'),
  ('LOCALHOST', 8080, 'localhost'),
  ('Example.TEST', 8080, 'example.test'),
  ('::1', 8080, '::1'),
  ('[::1]', 8080, '::1'),
  ('0:0:0:0:0:0:0:1', 8080, '::1'),
  ('[0:0:0:0:0:0:0:1]', 8080, '::1'),
  ('10.0.2.2', 8080, '10.0.2.2'),
  ('my-mac.local', 8080, 'my-mac.local'),
  ('host.docker.internal', 8080, 'host.docker.internal'),
  ('firestore', 8080, 'firestore'),
  ('envoy.internal', 8080, 'envoy.internal'),
  ('fe80::1', 8080, 'fe80::1'),
  ('FE80::1', 8080, 'fe80::1'),
  ('::ffff:127.0.0.1', 8080, '::ffff:7f00:1'),
  // Not a boundary: an IP address always passes, and so does a name outside the list.
  ('142.250.1.1', 443, '142.250.1.1'),
  ('[::ffff:142.250.1.1]', 443, '::ffff:8efa:101'),
  ('0.0.0.0', 8080, '0.0.0.0'),
  ('::', 8080, '::'),
  ('-', 8080, '-'),
  ('notgoogleapis.com', 8080, 'notgoogleapis.com'),
  ('googleapis.com.example.org', 8080, 'googleapis.com.example.org'),
  // Punycode of an ASCII label: sent as it is; no such domain exists.
  ('xn--googleapis-.com', 443, 'xn--googleapis-.com'),
  ('firestore.xn--googleapis-.com', 443, 'firestore.xn--googleapis-.com'),
  // A port inside an IPv6 address without brackets cannot be told from the address: this is the address ::1:8080.
  ('::1:8080', 8080, '::1:8080'),
  // Not Cloud Workstations hosts: the suffix is in the middle, or the name is the bare domain.
  (
    'a.cloudworkstations.dev.example.com',
    443,
    'a.cloudworkstations.dev.example.com',
  ),
  ('cloudworkstations.dev', 443, 'cloudworkstations.dev'),
];

/// Refused without TLS by the emulator host rule (the error names `host`). The same text is kept as given with TLS.
const List<(String, int)> _refusedByRule = <(String, int)>[
  // Production hosts of Google and Firebase.
  ('nam5-firestore.googleapis.com', 443),
  ('NAM5-FIRESTORE.GOOGLEAPIS.COM', 443),
  ('nam5-firestore.googleapis.com.', 443),
  ('nam5-firestore.googleapis.com..', 443),
  ('.googleapis.com', 443),
  ('googleapis.com', 443),
  ('private.googleapis.com', 443),
  ('firestore-x.p.googleapis.com', 443),
  ('x.a.run.app', 443),
  ('firestore.goog', 443),
  ('GOOG', 443),
  ('my-proj.web.app', 443),
  ('my-proj.firebaseapp.com', 443),
  ('us-central1-my-proj.cloudfunctions.net', 443),
  ('x.googleusercontent.com', 443),
  // Percent forms: a browser decodes them into the host.
  ('firestore%2egoogleapis%2ecom', 443),
  ('%66irestore.googleapis.com', 443),
  ('firestore.googleapis.com%00', 443),
  // A name outside [A-Za-z0-9.-].
  ('firestore_emulator', 8080),
  ('exämple.com', 8080),
  ('ｇoogleapis.com', 443),
  ('googleapis。com', 443),
  ('googleapis．com', 443),
  ('googleapıs.com', 443),
  ('GOOGLEAPİS.COM', 443),
  ('googleapiſ.com', 443),
  ('google­apis.com', 443),
  ('google​apis.com', 443),
  // IPv6 zone ids, in every spelling.
  ('fe80::1%en0', 8080),
  ('[fe80::1%en0]', 8080),
  ('fe80::1%25en0', 8080),
  ('[fe80::1%25en0]', 8080),
  ('fe80::1%1', 8080),
  // Numeric spellings of an IPv4 address.
  ('127.1', 8080),
  ('2130706433', 8080),
  ('0x7f.1', 8080),
  ('0x7f000001', 8080),
  ('0177.0.0.1', 8080),
  ('1.2.3.0x4', 8080),
  // Empty labels.
  ('localhost.', 8080),
  ('a..b', 8080),
  ('.a', 8080),
  // A port inside the host, brackets around a name, half brackets.
  ('localhost:8080', 8080),
  ('firestore.googleapis.com:443', 443),
  ('[localhost]', 8080),
  ('[firestore.googleapis.com]', 443),
  ('[nam5-firestore.googleapis.com]', 443),
  ('a]:1[b', 8080),
  ('[::1', 8080),
  ('::1]', 8080),
  ('[]', 8080),
  ('[::1]evil.com', 8080),
  ('[[::1]]', 8080),
  ('[::1]:443', 8080),
  ('[::1].googleapis.com', 443),
  ('abc:80', 8080),
  ('1::2::3', 8080),
  ('[v1.a]', 8080),
];

/// Refused with and without TLS by the character rule of `Settings` (the error names `host`).
const List<String> _refusedByCharacters = <String>[
  'user:pw-secret@localhost',
  'local\nhost',
  'localhost/x',
  '',
  '+localhost',
  'http://localhost',
  'localhost?x=1',
  'localhost#x',
  r'localhost\@googleapis.com',
  ' localhost',
  'localhost\u0085',
  'localhost ',
  'localhost ',
  '﻿localhost',
  'localhost\u0000',
];

/// Every way to make settings without TLS for a host and a port; each returns the host, the port and the TLS
/// flag of the settings it made.
typedef _Result = (String host, int port, bool sslEnabled);

void main() {
  int apps = 0;
  FirebaseApp newApp() {
    final FirebaseApp app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: 'key',
        appId: '1:1234567890:web:0123456789abcdef',
        projectId: 'emulator-host-rule',
      ),
      dependencies: null,
      name: 'emulator-host-rule-${apps++}',
    );
    addTearDown(app.delete);
    return app;
  }

  FirebaseFirestore lazyInstance() {
    final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
      app: newApp(),
    );
    addTearDown(firestore.terminate);
    return firestore;
  }

  lite.FirebaseFirestore lazyLiteInstance() {
    final lite.FirebaseFirestore firestore = lite.FirebaseFirestore.instanceFor(
      app: newApp(),
    );
    addTearDown(firestore.terminate);
    return firestore;
  }

  _Result of(Settings s) => (s.host, s.port, s.sslEnabled);
  _Result ofLite(lite.Settings s) => (s.host, s.port, s.sslEnabled);

  late FirebaseFirestore main;
  late lite.FirebaseFirestore mainLite;

  /// The entry points that turn TLS off.
  late Map<String, _Result Function(String host, int port)> clearText;

  /// `useFirestoreEmulator(host, port, sslEnabled: true)` of both libraries: the same rule, TLS on.
  late Map<String, _Result Function(String host, int port)> tlsEmulator;

  setUp(() {
    main = lazyInstance();
    mainLite = lazyLiteInstance();
    clearText = <String, _Result Function(String host, int port)>{
      'Settings()': (String host, int port) =>
          of(Settings(host: host, port: port, sslEnabled: false)),
      'copyWith': (String host, int port) =>
          of(Settings().copyWith(host: host, port: port, sslEnabled: false)),
      'copyWith on TLS settings of the host': (String host, int port) =>
          of(Settings(host: host, port: port).copyWith(sslEnabled: false)),
      'withEmulator': (String host, int port) =>
          of(Settings().withEmulator(host, port)),
      'withEmulator with a token': (String host, int port) => of(
        Settings().withEmulator(
          host,
          port,
          mockUserToken: <String, Object?>{'sub': 'alice'},
        ),
      ),
      'Lite Settings()': (String host, int port) =>
          ofLite(lite.Settings(host: host, port: port, sslEnabled: false)),
      'Lite withEmulator': (String host, int port) =>
          ofLite(lite.Settings().withEmulator(host, port)),
      'useFirestoreEmulator': (String host, int port) {
        main.useFirestoreEmulator(host, port);
        return of(main.settings);
      },
      'Lite useFirestoreEmulator': (String host, int port) {
        mainLite.useFirestoreEmulator(host, port);
        return ofLite(mainLite.settings);
      },
    };
    tlsEmulator = <String, _Result Function(String host, int port)>{
      'useFirestoreEmulator(sslEnabled: true)': (String host, int port) {
        main.useFirestoreEmulator(host, port, sslEnabled: true);
        return of(main.settings);
      },
      'Lite useFirestoreEmulator(sslEnabled: true)': (String host, int port) {
        mainLite.useFirestoreEmulator(host, port, sslEnabled: true);
        return ofLite(mainLite.settings);
      },
    };
  });

  /// Runs [create], which must throw an [ArgumentError] that does not repeat [host].
  ArgumentError refused(_Result Function() create, String host, String reason) {
    try {
      final _Result result = create();
      fail('accepted as $result: $reason');
    } on ArgumentError catch (e) {
      final String text = '$e|${e.message}|${e.invalidValue}';
      if (host.length > 2) {
        expect(text, isNot(contains(host)), reason: reason);
        expect(
          text.toLowerCase(),
          isNot(contains(host.toLowerCase())),
          reason: reason,
        );
      }
      return e;
    }
  }

  group('without TLS', () {
    test('an emulator host is accepted and stored as the rule read it', () {
      for (final (String host, int port, String stored) in _accepted) {
        for (final MapEntry<String, _Result Function(String, int)> entry
            in clearText.entries) {
          expect(entry.value(host, port), (
            stored,
            port,
            false,
          ), reason: '${entry.key}: $host');
        }
      }
    });

    test('a host the rule refuses is refused from every entry point, and the '
        'error does not repeat it', () {
      for (final (String host, int port) in _refusedByRule) {
        for (final MapEntry<String, _Result Function(String, int)> entry
            in clearText.entries) {
          final String reason = '${entry.key}: $host';
          final ArgumentError e = refused(
            () => entry.value(host, port),
            host,
            reason,
          );
          expect(e.name, 'host', reason: reason);
          expect(e.invalidValue, isNull, reason: reason);
          expect(
            e.message,
            startsWith('sslEnabled can be false only for an emulator: '),
            reason: reason,
          );
        }
      }
    });

    test('a refused host leaves the settings of an instance as they were', () {
      final Settings before = main.settings;
      final lite.Settings liteBefore = mainLite.settings;
      for (final bool sslEnabled in <bool>[false, true]) {
        expect(
          () => main.useFirestoreEmulator(
            'nam5-firestore.googleapis.com',
            443,
            sslEnabled: sslEnabled,
          ),
          throwsArgumentError,
        );
        expect(
          () => mainLite.useFirestoreEmulator(
            'nam5-firestore.googleapis.com',
            443,
            sslEnabled: sslEnabled,
          ),
          throwsArgumentError,
        );
      }
      expect(main.settings, before);
      expect(main.settings.host, Settings.defaultHost);
      expect(mainLite.settings, liteBefore);
      expect(mainLite.settings.host, Settings.defaultHost);
    });

    test('the exact production host keeps its own errors', () {
      for (final String host in <String>[
        'firestore.googleapis.com',
        'FIRESTORE.GoogleAPIs.com.',
      ]) {
        for (final _Result Function() create in <_Result Function()>[
          () => of(Settings(host: host, sslEnabled: false)),
          () => of(Settings().copyWith(host: host, sslEnabled: false)),
          () => ofLite(lite.Settings(host: host, sslEnabled: false)),
        ]) {
          final ArgumentError e = refused(create, host, host);
          expect(e.name, 'sslEnabled');
          expect(e.invalidValue, isFalse);
          expect(
            e.message,
            "You can't set the 'sslEnabled' setting unless you also set a "
            "non-default 'host'.",
          );
        }
        for (final String name in <String>[
          'withEmulator',
          'withEmulator with a token',
          'Lite withEmulator',
          'useFirestoreEmulator',
          'Lite useFirestoreEmulator',
          ...tlsEmulator.keys,
        ]) {
          final _Result Function(String, int) entry =
              clearText[name] ?? tlsEmulator[name]!;
          final ArgumentError e = refused(
            () => entry(host, 443),
            host,
            '$name: $host',
          );
          // Not the sslEnabled error: the caller passed no such argument.
          expect(e.name, 'host', reason: name);
          expect(e.invalidValue, isNull, reason: name);
          expect(
            e.message,
            'The production host is not an emulator',
            reason: name,
          );
        }
      }
    });

    test(
      'a port outside 1 to 65535 is refused, and the error names the port',
      () {
        for (final int port in <int>[0, 65536, -1, 100000]) {
          for (final MapEntry<String, _Result Function(String, int)> entry
              in <MapEntry<String, _Result Function(String, int)>>[
                ...clearText.entries,
                ...tlsEmulator.entries,
              ]) {
            final String reason = '${entry.key}: $port';
            final ArgumentError e = refused(
              () => entry.value('localhost', port),
              'localhost',
              reason,
            );
            expect(e.name, 'port', reason: reason);
            expect(e.invalidValue, isNull, reason: reason);
          }
        }
      },
    );

    test('the old character rule still comes first, and does not repeat the '
        'host', () {
      for (final String host in _refusedByCharacters) {
        for (final MapEntry<String, _Result Function(String, int)> entry
            in <MapEntry<String, _Result Function(String, int)>>[
              ...clearText.entries,
              ...tlsEmulator.entries,
            ]) {
          final String reason = '${entry.key}: ${host.codeUnits}';
          final ArgumentError e = refused(
            () => entry.value(host, 8080),
            host,
            reason,
          );
          expect(e.name, 'host', reason: reason);
          expect(e.toString(), isNot(contains('pw-secret')), reason: reason);
        }
      }
    });

    test(
      'a mock user token is not repeated by the error of a refused host',
      () {
        for (final (String host, int port) in <(String, int)>[
          ('nam5-firestore.googleapis.com', 443),
          ('firestore.googleapis.com', 443),
          ('firestore_emulator', 8080),
        ]) {
          for (final Object token in <Object>[
            'secret-token-text',
            <String, Object?>{'sub': 'secret-token-text'},
          ]) {
            final ArgumentError e = refused(
              () =>
                  of(Settings().withEmulator(host, port, mockUserToken: token)),
              host,
              host,
            );
            expect(e.toString(), isNot(contains('secret-token-text')));
            final ArgumentError liteError = refused(
              () => ofLite(
                lite.Settings().withEmulator(host, port, mockUserToken: token),
              ),
              host,
              host,
            );
            expect(liteError.toString(), isNot(contains('secret-token-text')));
          }
        }
      },
    );
  });

  group('with TLS', () {
    test('the host is not checked against the rule and is kept as given', () {
      for (final (String host, int port) in <(String, int)>[
        ..._refusedByRule,
        for (final (String host, int port, String _) in _accepted) (host, port),
        (_workstation, 443),
        ('localhost', 0),
        ('localhost', 65536),
        ('localhost', -1),
      ]) {
        final Settings settings = Settings(host: host, port: port);
        expect(of(settings), (host, port, true), reason: host);
        expect(of(Settings().copyWith(host: host, port: port)), (
          host,
          port,
          true,
        ), reason: host);
        expect(ofLite(lite.Settings(host: host, port: port)), (
          host,
          port,
          true,
        ), reason: host);
        // Turning TLS on for clear-text settings of another host.
        expect(
          of(
            Settings()
                .withEmulator('127.0.0.1', 8080)
                .copyWith(host: host, port: port, sslEnabled: true),
          ),
          (host, port, true),
          reason: host,
        );
      }
    });

    test('the character rule is unchanged', () {
      for (final String host in _refusedByCharacters) {
        final ArgumentError e = refused(
          () => of(Settings(host: host)),
          host,
          '${host.codeUnits}',
        );
        expect(e.name, 'host');
      }
    });

    test('useFirestoreEmulator(sslEnabled: true) applies the rule to the host '
        'and turns TLS on', () {
      for (final (String host, int port, String stored) in _accepted) {
        for (final MapEntry<String, _Result Function(String, int)> entry
            in tlsEmulator.entries) {
          expect(entry.value(host, port), (
            stored,
            port,
            true,
          ), reason: '${entry.key}: $host');
        }
      }
      for (final (String host, int port) in _refusedByRule) {
        for (final MapEntry<String, _Result Function(String, int)> entry
            in tlsEmulator.entries) {
          final String reason = '${entry.key}: $host';
          final ArgumentError e = refused(
            () => entry.value(host, port),
            host,
            reason,
          );
          expect(e.name, 'host', reason: reason);
          expect(e.invalidValue, isNull, reason: reason);
        }
      }
    });

    test('useFirestoreEmulator(sslEnabled: true) refuses with its own message, '
        'which names the remedy and does not repeat the host', () {
      const String prefix =
          'useFirestoreEmulator(sslEnabled: true) is only for an emulator '
          '(another host behind TLS: Settings(host:, port:)): ';
      for (final MapEntry<String, _Result Function(String, int)> entry
          in tlsEmulator.entries) {
        for (final (String host, int port) in _refusedByRule) {
          final String reason = '${entry.key}: $host';
          final ArgumentError e = refused(
            () => entry.value(host, port),
            host,
            reason,
          );
          expect(e.message, startsWith(prefix), reason: reason);
          expect(e.message, isNot(contains('sslEnabled can be false')));
        }
        final ArgumentError cloudRun = refused(
          () => entry.value('x.a.run.app', 443),
          'x.a.run.app',
          entry.key,
        );
        expect(cloudRun.name, 'host', reason: entry.key);
        expect(cloudRun.message, startsWith(prefix), reason: entry.key);
        expect(
          () => entry.value('localhost', 0),
          throwsA(
            isA<ArgumentError>()
                .having((ArgumentError e) => e.name, 'name', 'port')
                .having(
                  (ArgumentError e) => e.message,
                  'message',
                  startsWith(prefix),
                ),
          ),
          reason: entry.key,
        );
      }
    });

    test('useFirestoreEmulator(sslEnabled: true) keeps the other settings and '
        'has no mock user token', () {
      main.settings = Settings(
        persistenceEnabled: false,
        grpcFlowControlWindow: 65535,
      ).withEmulator('127.0.0.1', 8080, mockUserToken: 'token');
      main.useFirestoreEmulator('LOCALHOST', 8443, sslEnabled: true);
      expect(of(main.settings), ('localhost', 8443, true));
      expect(main.settings.persistenceEnabled, isFalse);
      expect(main.settings.grpcFlowControlWindow, 65535);
      expect(main.settings.mockUserToken, isNull);

      mainLite.settings = lite.Settings(
        grpcFlowControlWindow: 65535,
      ).withEmulator('127.0.0.1', 8080, mockUserToken: 'token');
      mainLite.useFirestoreEmulator('LOCALHOST', 8443, sslEnabled: true);
      expect(ofLite(mainLite.settings), ('localhost', 8443, true));
      expect(mainLite.settings.grpcFlowControlWindow, 65535);
      expect(mainLite.settings.mockUserToken, isNull);
    });
  });

  group('a Cloud Workstations host', () {
    const List<String> hosts = <String>[
      _workstation,
      '8080-WS.Cluster-X.CloudWorkstations.DEV',
      'a.cloudworkstations.dev',
    ];

    test('is refused without TLS: the tokens would cross the internet in '
        'clear text', () {
      for (final String host in hosts) {
        for (final MapEntry<String, _Result Function(String, int)> entry
            in clearText.entries) {
          final String reason = '${entry.key}: $host';
          final ArgumentError e = refused(
            () => entry.value(host, 443),
            host,
            reason,
          );
          expect(e.name, 'host', reason: reason);
          expect(e.invalidValue, isNull, reason: reason);
          expect(e.message, contains('sslEnabled: true'), reason: reason);
        }
      }
      // With a trailing dot the rule refuses it as an empty label.
      expect(
        () => Settings().withEmulator('$_workstation.', 443),
        throwsArgumentError,
      );
    });

    test('is reached over TLS with useFirestoreEmulator(sslEnabled: true) and '
        'with Settings(host:, port:)', () {
      for (final String host in hosts) {
        for (final MapEntry<String, _Result Function(String, int)> entry
            in tlsEmulator.entries) {
          expect(entry.value(host, 443), (
            host.toLowerCase(),
            443,
            true,
          ), reason: '${entry.key}: $host');
        }
        expect(of(Settings(host: host)), (host, 443, true));
        expect(ofLite(lite.Settings(host: host)), (host, 443, true));
      }
    });

    test('settings for it cannot have TLS turned off afterwards', () {
      main.useFirestoreEmulator(_workstation, 443, sslEnabled: true);
      expect(
        () => main.settings.copyWith(sslEnabled: false),
        throwsArgumentError,
      );
      expect(
        () => Settings(host: _workstation).copyWith(sslEnabled: false),
        throwsArgumentError,
      );
    });
  });

  group('copyWith', () {
    test('F1: TLS turned off on settings for a production host is refused', () {
      final Settings regional = Settings(host: 'nam5-firestore.googleapis.com');
      final ArgumentError e = refused(
        () => of(regional.copyWith(sslEnabled: false)),
        'nam5-firestore.googleapis.com',
        'F1',
      );
      expect(e.name, 'host');
    });

    test('F2: emulator settings moved to a production host are refused', () {
      final Settings emulator = Settings().withEmulator('127.0.0.1', 8080);
      refused(
        () => of(emulator.copyWith(host: 'nam5-firestore.googleapis.com')),
        'nam5-firestore.googleapis.com',
        'F2',
      );
      refused(
        () => of(emulator.copyWith(host: 'firestore_emulator')),
        'firestore_emulator',
        'F2',
      );
      final ArgumentError port = refused(
        () => of(emulator.copyWith(port: 65536)),
        '127.0.0.1',
        'F2',
      );
      expect(port.name, 'port');
    });

    test('F6: another spelling of the same emulator keeps the mock user '
        'token', () {
      final Settings localhost = Settings().withEmulator(
        'localhost',
        8080,
        mockUserToken: <String, Object?>{'sub': 'alice'},
      );
      final Settings same = localhost.copyWith(host: 'LOCALHOST');
      expect(same.mockUserToken, <String, Object?>{'sub': 'alice'});
      expect(same, localhost);

      final Settings ipv6 = Settings().withEmulator(
        '::1',
        8080,
        mockUserToken: 'token',
      );
      for (final String spelling in <String>[
        '[::1]',
        '0:0:0:0:0:0:0:1',
        '::0001',
      ]) {
        expect(
          ipv6.copyWith(host: spelling).mockUserToken,
          'token',
          reason: spelling,
        );
        expect(ipv6.copyWith(host: spelling), ipv6, reason: spelling);
      }
    });

    test('F7: another host, port or TLS on settings with a token is refused, '
        'and the error repeats neither', () {
      final Settings emulator = Settings().withEmulator(
        'localhost',
        8080,
        mockUserToken: 'secret-token-text',
      );
      for (final Settings Function() change in <Settings Function()>[
        () => emulator.copyWith(host: '127.0.0.1'),
        () => emulator.copyWith(host: 'localhost.example'),
        () => emulator.copyWith(host: 'my-host.example'),
        () => emulator.copyWith(host: '::1'),
        () => emulator.copyWith(port: 8081),
        () => emulator.copyWith(sslEnabled: true),
      ]) {
        try {
          change();
          fail('the token was kept for another emulator');
        } on ArgumentError catch (e) {
          expect(e.invalidValue, isNull);
          expect(e.message, contains('mockUserToken'));
          expect(e.toString(), isNot(contains('my-host.example')));
          expect(e.toString(), isNot(contains('secret-token-text')));
        }
      }
    });

    test(
      'settings without a token that leave the emulator are plain settings',
      () {
        final Settings moved = Settings()
            .withEmulator('localhost', 8080)
            .copyWith(host: '127.0.0.1');
        expect(of(moved), ('127.0.0.1', 8080, false));
        expect(
          moved,
          Settings(host: '127.0.0.1', port: 8080, sslEnabled: false),
        );
      },
    );
  });

  group('two spellings of one emulator', () {
    test('give equal settings, hash codes and text', () {
      final List<Settings> spellings = <Settings>[
        Settings().withEmulator('::1', 8080),
        Settings().withEmulator('[::1]', 8080),
        Settings().withEmulator('0:0:0:0:0:0:0:1', 8080),
        Settings(host: '[0:0:0:0:0:0:0:1]', port: 8080, sslEnabled: false),
      ];
      for (final Settings settings in spellings) {
        expect(settings, spellings.first);
        expect(settings.hashCode, spellings.first.hashCode);
        expect(settings.toString(), contains('host=::1,'));
      }
      expect(
        lite.Settings().withEmulator('LOCALHOST', 8080),
        lite.Settings().withEmulator('localhost', 8080),
      );
    });

    test(
      'F8: instanceFor with the other spelling returns the same instance',
      () {
        final FirebaseApp app = newApp();
        const MemoryCacheSettings memory = MemoryCacheSettings();
        final FirebaseFirestore first = FirebaseFirestore.instanceFor(
          app: app,
          settings: Settings()
              .withEmulator('::1', 1)
              .copyWith(cacheSettings: memory),
        );
        addTearDown(first.terminate);
        for (final String spelling in <String>['[::1]', '0:0:0:0:0:0:0:1']) {
          final FirebaseFirestore again = FirebaseFirestore.instanceFor(
            app: app,
            settings: Settings()
                .withEmulator(spelling, 1)
                .copyWith(cacheSettings: memory),
          );
          expect(identical(again, first), isTrue, reason: spelling);
        }
      },
    );
  });

  group('the host the transports get', () {
    late List<DatabaseInfo> infos;
    late FakeHttpClient http;

    setUp(() {
      infos = <DatabaseInfo>[];
      http = FakeHttpClient();
      addTearDown(() {
        Datastore.transportOverride = null;
        liteTransportOverride = null;
      });
    });

    test('F10: the URL of the web transports has the host and the port of the '
        'settings', () async {
      Datastore.transportOverride =
          (DatabaseInfo info, ChannelOptionsProvider options) {
            infos.add(info);
            return WebChannelTransport(http, info, options);
          };
      liteTransportOverride =
          (DatabaseInfo info, ChannelOptionsProvider options) {
            infos.add(info);
            return RestTransport(http, info, options);
          };
      for (final (String host, int port, String stored) in _accepted) {
        // Lite, over REST.
        final lite.FirebaseFirestore liteDb =
            lite.FirebaseFirestore.instanceFor(
              app: newApp(),
              settings: lite.Settings().withEmulator(host, port),
            );
        unawaited(liteDb.doc('c/d').get().then((_) {}, onError: (Object _) {}));
        final FakeRequest rest = await http.next();
        expect(infos.last.host, stored, reason: host);
        expect(rest.url.scheme, 'http', reason: host);
        expect(rest.url.host, stored, reason: host);
        expect(rest.url.port, port, reason: host);
        expect(rest.url.userInfo, isEmpty, reason: host);
        rest.fail(StateError('no server'));
        await liteDb.terminate();

        // The main library, over WebChannel.
        final FirebaseFirestore db = FirebaseFirestore.instanceFor(
          app: newApp(),
          settings: Settings()
              .withEmulator(host, port)
              .copyWith(cacheSettings: const MemoryCacheSettings()),
        );
        unawaited(
          db
              .doc('c/d')
              .get(GetOptions(source: Source.server))
              .then((_) {}, onError: (Object _) {}),
        );
        final FakeRequest channel = await http.next();
        expect(infos.last.host, stored, reason: host);
        expect(channel.url.scheme, 'http', reason: host);
        expect(channel.url.host, stored, reason: host);
        expect(channel.url.port, port, reason: host);
        expect(channel.url.userInfo, isEmpty, reason: host);
        channel.fail(StateError('no server'));
        await db.terminate();
      }
    });

    test('F11: a refused host creates no transport and asks no provider', () {
      int transports = 0;
      FirestoreTransport count(DatabaseInfo info, ChannelOptionsProvider _) {
        transports++;
        throw StateError('no transport is expected');
      }

      Datastore.transportOverride = count;
      liteTransportOverride = count;
      final _CountingAppCheck appCheck = _CountingAppCheck();
      final FirebaseApp app = newApp()..appCheckProvider = appCheck;

      expect(
        () => FirebaseFirestore.instanceFor(
          app: app,
          settings: Settings().withEmulator(
            'nam5-firestore.googleapis.com',
            443,
          ),
        ),
        throwsArgumentError,
      );
      expect(
        () => lite.FirebaseFirestore.instanceFor(
          app: app,
          settings: lite.Settings(
            host: 'nam5-firestore.googleapis.com',
            sslEnabled: false,
          ),
        ),
        throwsArgumentError,
      );
      expect(transports, 0);
      expect(appCheck.calls, 0);
    });

    test('F12: the API key headers go to no other host than the production '
        'one', () {
      DatabaseInfo info(Settings settings) => DatabaseInfo(
        infoDatabaseId,
        'key',
        settings.host,
        port: settings.port,
        sslEnabled: settings.sslEnabled,
        apiKeyHeaders: const <String, String>{'x-android-package': 'a.b'},
      );
      expect(info(Settings()).apiKeyHeaders, isNotEmpty);
      for (final Settings settings in <Settings>[
        Settings(host: '127.0.0.1', port: 443),
        Settings(host: 'nam5-firestore.googleapis.com'),
        Settings().withEmulator('127.0.0.1', 443),
        Settings().withEmulator('firestore.xn--googleapis-.com', 443),
      ]) {
        expect(info(settings).apiKeyHeaders, isEmpty, reason: '$settings');
      }
    });
  });

  group('F9: a plain gRPC server', () {
    late List<String> calls;

    Future<Server?> serve(InternetAddress address) async {
      final Server server = Server.create(
        services: <Service>[_UnreachedService()],
        interceptors: <Interceptor>[
          (ServiceCall call, ServiceMethod<dynamic, dynamic> method) {
            calls.add(method.name);
            return const GrpcError.permissionDenied('rejected by the test');
          },
        ],
      );
      try {
        await server.serve(address: address, port: 0);
      } on SocketException {
        return null;
      }
      addTearDown(server.shutdown);
      return server;
    }

    Future<void> getFrom(Settings settings) async {
      final FirebaseFirestore db = FirebaseFirestore.instanceFor(
        app: newApp(),
        settings: settings.copyWith(cacheSettings: const MemoryCacheSettings()),
      );
      try {
        // The interceptor rejects the call; the client reports that as a failed read.
        await expectLater(
          db.doc('c/d').get(GetOptions(source: Source.server)),
          throwsA(isA<FirestoreException>()),
        );
      } finally {
        await db.terminate();
      }
    }

    setUp(() => calls = <String>[]);

    test('is reached at an IPv6 address given in brackets', () async {
      final Server? server = await serve(InternetAddress.loopbackIPv6);
      if (server == null) {
        markTestSkipped('This machine has no IPv6 loopback address.');
        return;
      }
      await getFrom(Settings().withEmulator('[::1]', server.port!));
      expect(calls, isNotEmpty);
      calls.clear();
      await getFrom(Settings().withEmulator('0:0:0:0:0:0:0:1', server.port!));
      expect(calls, isNotEmpty);
    });

    test('is reached at a name given in capitals', () async {
      final Server? server = await serve(InternetAddress.loopbackIPv4);
      await getFrom(Settings().withEmulator('LOCALHOST', server!.port!));
      expect(calls, isNotEmpty);
    });
  });

  group('C2: Settings cannot be extended or implemented', () {
    test(
      'a subclass outside the library does not compile',
      () async {
        // Inside the package, so that the analyzer resolves the package imports.
        final Directory directory = Directory('test').createTempSync('final_');
        addTearDown(() => directory.deleteSync(recursive: true));
        final File file = File('${directory.path}/subclass.dart')
          ..writeAsStringSync('''
import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
import 'package:cloud_firestore_dart/lite.dart' as lite;

class Extended extends Settings {
  @override
  String get host => 'nam5-firestore.googleapis.com';
  @override
  bool get sslEnabled => false;
}

class Implemented implements Settings {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class LiteExtended extends lite.Settings {}

class LiteImplemented implements lite.Settings {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
''');
        final ProcessResult result = await Process.run(
          Platform.resolvedExecutable,
          <String>['analyze', file.path],
        );
        final String output = '${result.stdout}';
        expect(result.exitCode, isNot(0), reason: output);
        expect(
          RegExp('invalid_use_of_type_outside_library').allMatches(output),
          hasLength(4),
          reason: output,
        );
      },
      timeout: const Timeout(Duration(minutes: 3)),
    );
  });
}

final DatabaseId infoDatabaseId = DatabaseId.forProject('emulator-host-rule');

/// A Firestore service whose methods are never reached: the interceptor of the test server records each call and
/// rejects it.
class _UnreachedService extends FirestoreServiceBase {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw const GrpcError.unimplemented();
}

class _CountingAppCheck implements AppCheckTokenProvider {
  int calls = 0;

  @override
  Future<AppCheckTokenResult> getToken({required bool forceRefresh}) async {
    calls++;
    return const AppCheckTokenResult('app-check-token');
  }

  @override
  Stream<AppCheckTokenResult> get onTokenChanged =>
      const Stream<AppCheckTokenResult>.empty();
}
