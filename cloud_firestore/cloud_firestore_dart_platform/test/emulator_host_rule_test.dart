// Without TLS the host of the settings must pass the emulator host rule of cloud_firestore_dart. The adapter never
// calls `withEmulator`: for it an emulator is "a host with sslEnabled false", set by `useFirestoreEmulator` of
// cloud_firestore (on a native platform through the settings, on the web through `useEmulator`). These tests go
// through the real cloud_firestore call and the real `Settings` of cloud_firestore_dart; no emulator is needed.

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_firestore_dart/cloud_firestore_dart.dart' as fs;
import 'package:cloud_firestore_dart_platform/cloud_firestore_dart_platform.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

const FirebaseOptions _options = FirebaseOptions(
  apiKey: 'test-api-key',
  appId: '1:1:web:1',
  messagingSenderId: '1',
  projectId: 'demo-emulator-host-rule',
);

const String _workstation = '8080-ws.cluster-x.cloudworkstations.dev';

/// Refused without TLS: the host and the port given to `useFirestoreEmulator`.
const List<(String, int)> _refused = <(String, int)>[
  ('nam5-firestore.googleapis.com', 443),
  ('NAM5-FIRESTORE.GOOGLEAPIS.COM', 443),
  ('firestore.googleapis.com', 443),
  ('x.a.run.app', 443),
  ('my-proj.web.app', 443),
  ('firestore_emulator', 8080),
  ('fe80::1%en0', 8080),
  ('[fe80::1%en0]', 8080),
  ('firestore%2egoogleapis%2ecom', 443),
  ('localhost.', 8080),
  ('127.1', 8080),
  ('2130706433', 8080),
  (_workstation, 443),
];

/// Accepted without TLS: the host and the port given, and the host `cloud_firestore_dart` connects to.
const List<(String, int, String)> _accepted = <(String, int, String)>[
  ('127.0.0.1', 8080, '127.0.0.1'),
  ('localhost', 8080, 'localhost'),
  ('LOCALHOST', 8080, 'localhost'),
  ('::1', 8080, '::1'),
  ('[::1]', 8080, '::1'),
  ('0:0:0:0:0:0:0:1', 8080, '::1'),
  ('fe80::1', 8080, 'fe80::1'),
  ('10.0.2.2', 8080, '10.0.2.2'),
  ('emulator.example.test', 8080, 'emulator.example.test'),
];

void main() {
  int apps = 0;

  setUpAll(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    CloudFirestoreDart.registerWith();
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
  });

  tearDownAll(() {
    debugDefaultTargetPlatformOverride = null;
  });

  Future<FirebaseFirestore> newFirestore() async {
    final FirebaseApp app = await Firebase.initializeApp(
      name: 'emulator-host-rule-${apps++}',
      options: _options,
    );
    final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(app: app);
    addTearDown(firestore.terminate);
    return firestore;
  }

  /// Runs [use], which must throw an [ArgumentError] that does not repeat [host].
  void refused(void Function() use, String host, String reason) {
    try {
      use();
      fail('accepted: $reason');
    } on ArgumentError catch (e) {
      final String text = '$e|${e.message}|${e.invalidValue}'.toLowerCase();
      expect(text, isNot(contains(host.toLowerCase())), reason: reason);
    }
  }

  (String, int, bool) dart(Settings settings) {
    final fs.Settings mapped = DartFirebaseFirestore.dartSettingsOf(settings);
    return (mapped.host, mapped.port, mapped.sslEnabled);
  }

  group('useFirestoreEmulator of cloud_firestore on a native platform', () {
    test('a host that is not an emulator host is refused at the call, and the '
        'settings stay as they were', () async {
      expect(kIsWeb, isFalse);
      final FirebaseFirestore firestore = await newFirestore();
      final Settings before = firestore.settings;
      for (final (String host, int port) in _refused) {
        refused(() => firestore.useFirestoreEmulator(host, port), host, host);
        expect(firestore.settings, before, reason: host);
      }
      expect(firestore.settings.host, isNull);
    });

    test('an emulator host is accepted and reaches cloud_firestore_dart as the '
        'rule read it', () async {
      final FirebaseFirestore firestore = await newFirestore();
      for (final (String host, int port, String stored) in _accepted) {
        firestore.useFirestoreEmulator(host, port);
        expect(firestore.settings.host, '$host:$port', reason: host);
        expect(dart(firestore.settings), (stored, port, false), reason: host);
      }
    });

    test("Android's mapping of localhost to 10.0.2.2 is accepted", () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final FirebaseFirestore firestore = await newFirestore();
      for (final String host in <String>['localhost', '127.0.0.1']) {
        firestore.useFirestoreEmulator(host, 8080);
        expect(firestore.settings.host, '10.0.2.2:8080');
        expect(dart(firestore.settings), ('10.0.2.2', 8080, false));
      }
    });

    test('with the client already running a refused host is still an '
        'ArgumentError, and the client keeps its settings', () async {
      final FirebaseFirestore firestore = await newFirestore();
      firestore.useFirestoreEmulator('127.0.0.1', 1);
      // The first operation starts the client; nothing listens on port 1.
      await firestore
          .doc('a/b')
          .get(const GetOptions(source: Source.cache))
          .then((_) {}, onError: (Object _) {});
      for (final (String host, int port) in _refused) {
        refused(() => firestore.useFirestoreEmulator(host, port), host, host);
        expect(firestore.settings.host, '127.0.0.1:1', reason: host);
      }
      // Another emulator is refused too, by the running client.
      expect(
        () => firestore.useFirestoreEmulator('127.0.0.1', 2),
        throwsA(
          isA<FirebaseException>().having(
            (FirebaseException e) => e.code,
            'code',
            'failed-precondition',
          ),
        ),
      );
      expect(firestore.settings.host, '127.0.0.1:1');
    });

    test(
      'a Cloud Workstations host is reached with sslEnabled: true',
      () async {
        final FirebaseFirestore firestore = await newFirestore();
        refused(
          () => firestore.useFirestoreEmulator(_workstation, 443),
          _workstation,
          'without TLS',
        );
        firestore.useFirestoreEmulator(_workstation, 443, sslEnabled: true);
        expect(firestore.settings.host, '$_workstation:443');
        expect(dart(firestore.settings), (_workstation, 443, true));
      },
    );
  });

  group('the settings setter', () {
    test('F13: settings without TLS for a host that is not an emulator host '
        'are refused at the call', () async {
      final FirebaseFirestore firestore = await newFirestore();
      for (final String host in <String>[
        'nam5-firestore.googleapis.com:443',
        // Without a port: 443.
        'nam5-firestore.googleapis.com',
        'firestore_emulator:8080',
        'fe80::1%en0:8080',
        '[fe80::1%en0]:8080',
        '$_workstation:443',
        'firestore.googleapis.com',
      ]) {
        refused(
          () => firestore.settings = Settings(host: host, sslEnabled: false),
          host,
          host,
        );
        expect(firestore.settings.host, isNull, reason: host);
      }
    });

    test(
      'F14: with TLS, which is the default, the same hosts are kept',
      () async {
        final FirebaseFirestore firestore = await newFirestore();
        for (final (Settings settings, (String, int, bool) expected)
            in <(Settings, (String, int, bool))>[
              (
                const Settings(host: 'nam5-firestore.googleapis.com'),
                ('nam5-firestore.googleapis.com', 443, true),
              ),
              (
                const Settings(
                  host: 'nam5-firestore.googleapis.com:443',
                  sslEnabled: true,
                ),
                ('nam5-firestore.googleapis.com', 443, true),
              ),
              (
                const Settings(host: '[fe80::1%en0]:8443', sslEnabled: true),
                ('fe80::1%en0', 8443, true),
              ),
              (
                const Settings(host: 'firestore_proxy:8443'),
                ('firestore_proxy', 8443, true),
              ),
              (
                const Settings(host: '$_workstation:443'),
                (_workstation, 443, true),
              ),
            ]) {
          firestore.settings = settings;
          expect(firestore.settings.host, settings.host);
          expect(dart(firestore.settings), expected);
        }
      },
    );

    test('F15: an emulator host without a port keeps the port 443', () async {
      final FirebaseFirestore firestore = await newFirestore();
      firestore.settings = const Settings(host: 'localhost', sslEnabled: false);
      expect(dart(firestore.settings), ('localhost', 443, false));
      firestore.settings = const Settings(host: '::1:8080', sslEnabled: false);
      expect(dart(firestore.settings), ('::1', 8080, false));
      firestore.settings = const Settings(
        host: '[::1]:8080',
        sslEnabled: false,
      );
      expect(dart(firestore.settings), ('::1', 8080, false));
    });
  });

  group('the start of the client', () {
    test('maps the settings with the same rule, whatever checked them '
        'before', () {
      // What `_start` calls: the rule holds there even without the check of the setter.
      for (final (String host, int port) in _refused) {
        final String hostAndPort = host.contains(':') && !host.startsWith('[')
            ? '[$host]:$port'
            : '$host:$port';
        refused(
          () => DartFirebaseFirestore.dartSettingsOf(
            Settings(host: hostAndPort, sslEnabled: false),
          ),
          host,
          host,
        );
      }
    });
  });

  group('useEmulator, as cloud_firestore calls it on the web', () {
    test('a host that is not an emulator host is refused at the call', () {
      for (final (String host, int port) in _refused) {
        final DartFirebaseFirestore firestore = DartFirebaseFirestore();
        refused(() => firestore.useEmulator(host, port), host, host);
        expect(firestore.settings.host, isNull, reason: host);
      }
    });

    test('an emulator host is accepted', () {
      for (final (String host, int port, String stored) in _accepted) {
        final DartFirebaseFirestore firestore = DartFirebaseFirestore()
          ..useEmulator(host, port);
        expect(dart(firestore.settings), (stored, port, false), reason: host);
      }
    });
  });
}
