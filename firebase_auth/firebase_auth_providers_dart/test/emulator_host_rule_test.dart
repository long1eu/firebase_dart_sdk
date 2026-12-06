// The emulator host of FirebaseUserAuth goes through the one emulator host rule (EmulatorHost of
// _firebase_transport_dart): the shared table of the design note of 2026-12-06 and of its review,
// through the public entry points (the constructor, useEmulator, emulatorOrigin and the
// environment variable). Nothing here replaces the parser: the HTTP client only records.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

const String apiKey = 'test-api-key';
const String _child = 'test/support/print_emulator_from_environment.dart';

/// Accepted in every product: the input, the origin the requests go to, and whether a warning is
/// logged (the host is not loopback).
const List<(String, String, bool)> _accepted = <(String, String, bool)>[
  ('127.0.0.1:9099', 'http://127.0.0.1:9099', false),
  ('localhost:9099', 'http://localhost:9099', false),
  ('LOCALHOST:9099', 'http://localhost:9099', false),
  ('[::1]:9099', 'http://[::1]:9099', false),
  ('[0:0:0:0:0:0:0:1]:9099', 'http://[::1]:9099', false),
  ('10.0.2.2:9099', 'http://10.0.2.2:9099', true),
  ('0.0.0.0:9099', 'http://0.0.0.0:9099', true),
  ('my-mac.local:9099', 'http://my-mac.local:9099', true),
  (
    '9099-ws.cluster-x.cloudworkstations.dev:443',
    'https://9099-ws.cluster-x.cloudworkstations.dev:443',
    true,
  ),
  (
    'a.cloudworkstations.dev.example.com:443',
    'http://a.cloudworkstations.dev.example.com:443',
    true,
  ),
  ('notgoogleapis.com:9099', 'http://notgoogleapis.com:9099', true),
  (
    'googleapis.com.example.org:9099',
    'http://googleapis.com.example.org:9099',
    true,
  ),
  ('hosted.app.example.org:1', 'http://hosted.app.example.org:1', true),
  ('localhost:65535', 'http://localhost:65535', false),
  ('localhost:1', 'http://localhost:1', false),
  ('localhost:09099', 'http://localhost:9099', false),
  ('-bad-.example:9099', 'http://-bad-.example:9099', true),
  // Punycode of an ASCII label: sent as it is; no such domain exists.
  ('xn--googleapis-.com:443', 'http://xn--googleapis-.com:443', true),
  ('[::ffff:127.0.0.1]:9099', 'http://[::ffff:7f00:1]:9099', true),
  // Auth trims, and removes one final "/".
  (' localhost:9099 ', 'http://localhost:9099', false),
  ('localhost:9099\n', 'http://localhost:9099', false),
  ('\tlocalhost:9099', 'http://localhost:9099', false),
  ('localhost:9099/', 'http://localhost:9099', false),
];

/// Accepted by Auth only: the URL form.
const List<(String, String, bool)> _acceptedUrls = <(String, String, bool)>[
  ('http://localhost:9099', 'http://localhost:9099', false),
  ('http://localhost:9099/', 'http://localhost:9099', false),
  ('https://tunnel.example.com', 'https://tunnel.example.com', true),
  ('https://tunnel.example.com:8443/', 'https://tunnel.example.com:8443', true),
  ('https://Tunnel.Example.COM', 'https://tunnel.example.com', true),
  // The scheme that was given wins over the Cloud Workstations rule.
  (
    'http://9099-ws.cluster-x.cloudworkstations.dev:8080',
    'http://9099-ws.cluster-x.cloudworkstations.dev:8080',
    true,
  ),
  ('HTTPS://localhost:9099', 'https://localhost:9099', false),
  ('https://[::1]', 'https://[::1]', false),
  ('http://[0:0:0:0:0:0:0:1]:9099', 'http://[::1]:9099', false),
  ('http://localhost', 'http://localhost', false),
];

/// Refused in every product.
const List<String> _refused = <String>[
  'a.cloudworkstations.dev.:443',
  'identitytoolkit.googleapis.com:443',
  'firebasestorage.googleapis.com:443',
  'my-proj-default-rtdb.firebaseio.com:443',
  'my-proj-default-rtdb.europe-west1.firebasedatabase.app:443',
  'my-proj.web.app:443',
  'my-proj.firebaseapp.com:443',
  'my-proj.appspot.com:443',
  'my-proj.firebasestorage.app:443',
  'us-central1-my-proj.cloudfunctions.net:443',
  'svc-abc123-uc.a.run.app:443',
  'WWW.GoogleAPIs.com:443',
  'www.googleapis.com.:443',
  'www.google.com:443',
  // The suffixes of _firebase_transport_dart 0.1.3.
  'x.googleusercontent.com:443',
  'my-app.hosted.app:443',
  'x.firebase.com:443',
  'x.cloud.goog:443',
  'goog:443',
  'www.gstatic.com:443',
  'www.googleapis.cn:443',
  'www.recaptcha.net:443',
  'firebase-settings.crashlytics.com:443',
  'app-measurement.com:443',
  'www.google-analytics.com:443',
  'firebasestorage%2egoogleapis%2ecom:443',
  'localhost',
  'localhost:0',
  'localhost:65536',
  'localhost:99999',
  'localhost:',
  'localhost:+9099',
  'localhost:0x237B',
  'firebase_emulators:9099',
  'exämple.com:9099',
  '[fe80::1%25en0]:9099',
  '[fe80::1%en0]:9099',
  '[not-an-address]:9099',
  '::1:9099',
  '[::1]',
  'localhost.:9099',
  'a..b:9099',
  '.a:9099',
  'user:secret@localhost:9099',
  'localhost:9099/x',
  'localhost:9099?x=1',
  'localhost:9099#x',
  'localhost:9099//',
  // Numeric spellings of an IPv4 address.
  '127.1:9099',
  '2130706433:9099',
  '0x7f.1:9099',
  '0x7f000001:9099',
  '017700000001:9099',
  '0177.0.0.1:9099',
  '1.2.3.0x4:9099',
  // Control characters, Unicode dots and letters, brackets around a name.
  'local\nhost:9099',
  'local\thost:9099',
  'localhost\u0000:9099',
  r'localhost\@googleapis.com:443',
  'localhost:1@googleapis.com:443',
  'googleapis。com:443',
  'googleapis．com:443',
  'ｇoogleapis.com:443',
  '[googleapis.com]:443',
  '[localhost]:9099',
  '[]:9099',
  'local host:9099',
  '',
  '/',
];

/// Refused by Auth only: the URL form.
const List<String> _refusedUrls = <String>[
  'ftp://localhost:9099',
  'ws://localhost:9099',
  'https://identitytoolkit.googleapis.com',
  'https://identitytoolkit%2egoogleapis%2ecom',
  'https://identitytoolkit.googleapis.com.',
  'HTTPS://IDENTITYTOOLKIT.GOOGLEAPIS.COM:443',
  'https://auth-emu-abc-uc.a.run.app',
  'https://securetoken.googleapis.com/',
  'http://localhost:9099/path',
  'http://user@localhost:9099',
  'http://user:secret@localhost:9099',
  'http://::1:9099',
  'https://[example.com]:443',
  'https://[identitytoolkit.googleapis.com]',
  'http://localhost:',
  'http://localhost:+80',
  'http://:80',
  'http://',
  'http:///localhost:9099',
  'http://localhost:9099//',
  'http://http://localhost:9099',
  r'https:\\identitytoolkit.googleapis.com',
  'https://localhost:9099@identitytoolkit.googleapis.com',
  'https://localhost@identitytoolkit.googleapis.com',
  'https://firebase_emulators',
  'https://127.1',
  'https://[fe80::1%25en0]',
  'http://localhost:9099?x=1',
  'http://localhost#x',
  'http://local\nhost:9099',
];

/// Everything an [ArgumentError] can show.
String _textOf(ArgumentError e) => '$e | ${e.message} | ${e.invalidValue}';

void main() {
  late List<http.Request> requests;

  setUp(() => requests = <http.Request>[]);

  FirebaseUserAuth create(String? emulatorHost) {
    final FirebaseUserAuth auth = FirebaseUserAuth(
      apiKey: apiKey,
      emulatorHost: emulatorHost,
      httpClient: MockClient((http.Request request) async {
        requests.add(request);
        return http.Response('{"error":{"code":400,"message":"X"}}', 400);
      }),
    );
    addTearDown(auth.dispose);
    return auth;
  }

  /// The lines printed (where `Log` writes) while [body] runs.
  List<String> printedBy(void Function() body) {
    final List<String> printed = <String>[];
    runZoned(
      body,
      zoneSpecification: ZoneSpecification(
        print: (Zone self, ZoneDelegate parent, Zone zone, String line) =>
            printed.add(line),
      ),
    );
    return printed;
  }

  /// Checks that [call] throws an ArgumentError named `emulatorHost` whose text repeats nothing
  /// of [input].
  void expectRefused(String input, void Function() call) {
    try {
      call();
    } on ArgumentError catch (e) {
      expect(e.name, 'emulatorHost', reason: '"$input"');
      expect(e.invalidValue, isNull, reason: '"$input"');
      final String text = _textOf(e);
      final String trimmed = input.trim();
      if (trimmed.length > 1) {
        expect(text, isNot(contains(trimmed)), reason: '"$input"');
      }
      for (final String part in <String>['secret', 'googleapis', '9099']) {
        expect(text, isNot(contains(part)), reason: '"$input"');
      }
      return;
    }
    fail('"$input" was accepted');
  }

  test(
    'accepted values: the password goes to the parsed origin, and only a host off loopback warns',
    () async {
      for (final (String given, String origin, bool warns)
          in <(String, String, bool)>[..._accepted, ..._acceptedUrls]) {
        requests.clear();
        late FirebaseUserAuth auth;
        final List<String> printed = printedBy(() => auth = create(given));
        expect(printed, hasLength(warns ? 1 : 0), reason: '"$given"');
        if (warns) {
          expect(printed.single, contains(origin), reason: '"$given"');
        }
        expect(auth.emulatorHost, given, reason: '"$given"');
        expect(
          printedBy(
            () => expect(
              FirebaseUserAuth.emulatorOrigin(given),
              origin,
              reason: '"$given"',
            ),
          ),
          hasLength(warns ? 1 : 0),
        );
        await expectLater(
          auth.signInWithEmailAndPassword(
            email: 'a@example.com',
            password: 'p',
          ),
          throwsA(isA<FirebaseAuthException>()),
        );
        // Compared as URLs: `Uri` leaves the default port of a scheme out of its text.
        final Uri target = Uri.parse(origin);
        final Uri sent = requests.single.url;
        expect(sent.scheme, target.scheme, reason: '"$given"');
        expect(sent.host, target.host, reason: '"$given"');
        expect(sent.port, target.port, reason: '"$given"');
        expect(sent.userInfo, isEmpty, reason: '"$given"');
        expect(
          sent.path,
          '/identitytoolkit.googleapis.com/v1/accounts:signInWithPassword',
          reason: '"$given"',
        );
      }
    },
  );

  test('disableWarnings leaves the warning out', () {
    expect(
      printedBy(
        () => FirebaseUserAuth(
          apiKey: apiKey,
          emulatorHost: 'my-mac.local:9099',
          emulatorOptions: const AuthEmulatorOptions(disableWarnings: true),
        ),
      ),
      isEmpty,
    );
  });

  test('the parsed configuration holds the canonical host', () {
    for (final (String given, AuthEmulatorConfig expected)
        in <(String, AuthEmulatorConfig)>[
          (
            'LOCALHOST:9099',
            const AuthEmulatorConfig(
              protocol: 'http',
              host: 'localhost',
              port: 9099,
            ),
          ),
          (
            '[0:0:0:0:0:0:0:1]:9099',
            const AuthEmulatorConfig(
              protocol: 'http',
              host: '[::1]',
              port: 9099,
            ),
          ),
          (
            '9099-ws.cluster-x.cloudworkstations.dev:443',
            const AuthEmulatorConfig(
              protocol: 'https',
              host: '9099-ws.cluster-x.cloudworkstations.dev',
              port: 443,
            ),
          ),
          (
            'https://tunnel.example.com',
            const AuthEmulatorConfig(
              protocol: 'https',
              host: 'tunnel.example.com',
            ),
          ),
          (
            'https://tunnel.example.com:443',
            const AuthEmulatorConfig(
              protocol: 'https',
              host: 'tunnel.example.com',
              port: 443,
            ),
          ),
          (
            'https://[::1]',
            const AuthEmulatorConfig(protocol: 'https', host: '[::1]'),
          ),
        ]) {
      final FirebaseUserAuth auth = FirebaseUserAuth(
        apiKey: apiKey,
        emulatorHost: given,
        emulatorOptions: const AuthEmulatorOptions(disableWarnings: true),
      );
      addTearDown(auth.dispose);
      expect(
        auth.emulatorConfig,
        AuthEmulatorConfig(
          protocol: expected.protocol,
          host: expected.host,
          port: expected.port,
          options: const AuthEmulatorOptions(disableWarnings: true),
        ),
        reason: given,
      );
    }
  });

  test(
    'refused values: an ArgumentError without the input, from every entry point, and no request',
    () async {
      final FirebaseUserAuth auth = create(null);
      final List<String> printed = printedBy(() {
        for (final String input in <String>[..._refused, ..._refusedUrls]) {
          expectRefused(input, () => create(input));
          expectRefused(input, () => auth.useEmulator(input));
          expectRefused(input, () => FirebaseUserAuth.emulatorOrigin(input));
          expect(auth.emulatorHost, isNull, reason: '"$input"');
          expect(auth.emulatorConfig, isNull, reason: '"$input"');
        }
      });
      // A refused value is not logged either.
      expect(printed, isEmpty);
      expect(requests, isEmpty);
    },
  );

  test(
    'useEmulator with a refused value after a good one changes nothing: the password still goes to the first',
    () async {
      final FirebaseUserAuth auth = create('127.0.0.1:9099');
      final AuthEmulatorConfig? before = auth.emulatorConfig;
      for (final String input in <String>[
        'identitytoolkit.googleapis.com:443',
        'https://identitytoolkit.googleapis.com',
        'https://identitytoolkit%2egoogleapis%2ecom',
        'https://auth-emu-abc-uc.a.run.app',
        'user:secret@localhost:9099',
        'firebase_emulators:9099',
        '0x7f.1:9099',
      ]) {
        expectRefused(input, () => auth.useEmulator(input));
        expect(auth.emulatorHost, '127.0.0.1:9099');
        expect(auth.emulatorConfig, before);
      }
      await expectLater(
        auth.signInWithEmailAndPassword(email: 'a@example.com', password: 'p'),
        throwsA(isA<FirebaseAuthException>()),
      );
      expect(requests, hasLength(1));
      expect(requests.single.url.origin, 'http://127.0.0.1:9099');
    },
  );

  test("the scheme message is Auth's own, the others are the rule's", () {
    String messageOf(String input) {
      try {
        FirebaseUserAuth.emulatorOrigin(input);
      } on ArgumentError catch (e) {
        return '${e.message}';
      }
      fail('"$input" was accepted');
    }

    expect(
      messageOf('ftp://localhost:9099'),
      contains('invalid-emulator-scheme'),
    );
    expect(messageOf('localhost'), 'emulator host: expected host:port');
    expect(
      messageOf('localhost:0'),
      'emulator host: the port must be 1 to 65535',
    );
    expect(messageOf('[:::]:9099'), 'emulator host: not an IPv6 address');
    expect(messageOf('127.1:9099'), 'emulator host: not an IPv4 address');
    expect(
      messageOf('https://auth-emu-abc-uc.a.run.app'),
      'emulator host: a production host is not an emulator',
    );
  });

  group('FIREBASE_AUTH_EMULATOR_HOST, read in a child process', () {
    Future<Object?> readInChild(String? value) async {
      final ProcessResult result = await Process.run(
        Platform.resolvedExecutable,
        <String>[_child],
        environment: <String, String>{'FIREBASE_AUTH_EMULATOR_HOST': ?value},
        includeParentEnvironment: false,
      );
      expect(result.exitCode, 0, reason: '${result.stderr}');
      return jsonDecode((result.stdout as String).trim());
    }

    test(
      'an accepted value, with the spaces of the variable removed',
      () async {
        expect(await readInChild(null), <String, Object?>{'origin': null});
        expect(await readInChild(' LocalHost:9099 '), <String, Object?>{
          'origin': 'http://localhost:9099',
        });
      },
    );

    for (final String value in <String>[
      'identitytoolkit.googleapis.com:443',
      'firebasestorage%2egoogleapis%2ecom:443',
      'firebase_emulators:9099',
      'user:secret@localhost:9099',
      'https://auth-emu-abc-uc.a.run.app',
    ]) {
      test('$value is refused, and not repeated', () async {
        expect(await readInChild(value), <String, Object?>{
          'error': 'emulatorHost',
          'echo': false,
        });
      });
    }
  });
}
