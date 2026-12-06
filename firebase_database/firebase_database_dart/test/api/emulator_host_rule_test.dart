// The emulator host of FirebaseDatabase passes this package's own grammar and then the one emulator
// host rule (EmulatorHost of _firebase_transport_dart): the shared table of the design note of
// 2026-12-06 and of its review, through every entry point. The rule itself is the real one.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_database_dart/firebase_database_dart.dart';
import 'package:firebase_database_dart/src/core/repo_info.dart';
import 'package:firebase_database_dart/src/realtime/database_url.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

const String _child =
    'test/api/support/print_emulator_rule_from_environment.dart';
const String _variable = 'FIREBASE_DATABASE_EMULATOR_HOST';

/// Accepted: the input, the host of the RepoInfo and whether the connection is secure.
const List<(String, String, bool)> _accepted = <(String, String, bool)>[
  ('127.0.0.1:9099', '127.0.0.1:9099', false),
  ('localhost:9099', 'localhost:9099', false),
  ('LOCALHOST:9099', 'localhost:9099', false),
  ('[::1]:9099', '[::1]:9099', false),
  ('10.0.2.2:9099', '10.0.2.2:9099', false),
  ('0.0.0.0:9099', '0.0.0.0:9099', false),
  ('my-mac.local:9099', 'my-mac.local:9099', false),
  (
    '9099-ws.cluster-x.cloudworkstations.dev:443',
    '9099-ws.cluster-x.cloudworkstations.dev:443',
    true,
  ),
  (
    'a.cloudworkstations.dev.example.com:443',
    'a.cloudworkstations.dev.example.com:443',
    false,
  ),
  ('notgoogleapis.com:9099', 'notgoogleapis.com:9099', false),
  ('googleapis.com.example.org:9099', 'googleapis.com.example.org:9099', false),
  ('hosted.app.example.org:1', 'hosted.app.example.org:1', false),
  ('localhost:65535', 'localhost:65535', false),
  ('localhost:1', 'localhost:1', false),
];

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
  'storage.googleapis.com:443',
  // The suffixes of _firebase_transport_dart 0.1.3.
  'x.googleusercontent.com:443',
  'my-app.hosted.app:443',
  'x.firebase.com:443',
  'x.cloud.goog:443',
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
  'localhost:9099/',
  'localhost:9099/x',
  'localhost:9099?x=1',
  'localhost:9099#x',
  'http://localhost:9099',
  'https://firebasestorage.googleapis.com',
  // No trimming.
  ' localhost:9099 ',
  'localhost:9099\n',
  '\tlocalhost:9099',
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
  'localhost\u0000:9099',
  r'localhost\@googleapis.com:443',
  'localhost:1@googleapis.com:443',
  'googleapis。com:443',
  'googleapis．com:443',
  'ｇoogleapis.com:443',
  '[googleapis.com]:443',
  '[localhost]:9099',
  '[]:9099',
  // Refused by the grammar of this package before the rule.
  '-bad-.example:9099',
];

/// What a refusal may not repeat, whatever the input.
const List<String> _parts = <String>['secret', 'googleapis', '9099'];

void _expectNoEcho(String text, String input) {
  if (input.trim().length > 1) {
    expect(text, isNot(contains(input.trim())), reason: '"$input"');
  }
  for (final String part in _parts) {
    expect(text, isNot(contains(part)), reason: '"$input"');
  }
}

void main() {
  late FirebaseApp app;

  setUp(() => app = newTestApp());

  test(
    'accepted values, through parseEmulatorHost, emulatorDatabase and .test',
    () {
      for (final (String given, String host, bool secure) in _accepted) {
        final ({String host, int port}) address = parseEmulatorHost(given);
        final RepoInfo info = emulatorDatabase(
          address.host,
          address.port,
          namespace: 'demo',
        );
        expect(info.host, host, reason: given);
        expect(info.secure, secure, reason: given);
        expect(info.isUsingEmulator, isTrue, reason: given);
        final FirebaseDatabase db = FirebaseDatabase.test(
          app,
          emulatorHost: given,
        );
        final Uri target = Uri.parse('http://$host');
        expect(db.databaseUrl.host, target.host, reason: given);
        expect(db.databaseUrl.port, target.port, reason: given);
        db.close();
      }
    },
  );

  test('another spelling of ::1 is accepted', () {
    final ({String host, int port}) address = parseEmulatorHost(
      '[0:0:0:0:0:0:0:1]:9099',
    );
    expect(address.port, 9099);
    expect(
      emulatorDatabase(address.host, address.port, namespace: 'demo').secure,
      isFalse,
    );
  });

  test('refused values: .test throws an ArgumentError for emulatorHost, '
      'without the input, also with a mockUserToken', () {
    for (final String input in _refused) {
      for (final String? mock in <String?>[
        null,
        mockUserTokenFor('ada', projectId: 'test-project'),
      ]) {
        try {
          FirebaseDatabase.test(app, emulatorHost: input, mockUserToken: mock);
        } on ArgumentError catch (e) {
          expect(e.name, 'emulatorHost', reason: '"$input"');
          expect(e.invalidValue, isNull, reason: '"$input"');
          _expectNoEcho('$e | ${e.message}', input);
          continue;
        }
        fail('"$input" was accepted');
      }
    }
  });

  test(
    'refused values: parseEmulatorHost throws a FormatException without the input',
    () {
      for (final String input in _refused) {
        try {
          parseEmulatorHost(input);
        } on FormatException catch (e) {
          expect(e.source, isNull, reason: '"$input"');
          _expectNoEcho('$e', input);
          continue;
        }
        fail('"$input" was accepted');
      }
    },
  );

  test('the production hosts: one message, from every entry point', () {
    const String message =
        'Emulator address: a production host is not an emulator';
    for (final String host in <String>[
      'my-proj-default-rtdb.firebaseio.com',
      'my-proj-default-rtdb.europe-west1.firebasedatabase.app',
      'identitytoolkit.googleapis.com',
      'WWW.GoogleAPIs.com',
      'x.googleusercontent.com',
      'my-app.hosted.app',
      'x.firebase.com',
      'x.cloud.goog',
      'www.gstatic.com',
      'www.googleapis.cn',
      'www.recaptcha.net',
      'firebase-settings.crashlytics.com',
      'app-measurement.com',
      'www.google-analytics.com',
    ]) {
      expect(
        () => parseEmulatorHost('$host:443'),
        throwsA(
          isA<FormatException>().having(
            (FormatException e) => e.message,
            'message',
            message,
          ),
        ),
        reason: host,
      );
      // D2.
      for (final void Function() call in <void Function()>[
        () => FirebaseDatabase.emulator(app, host: host, port: 443),
        () => emulatorDatabase(host, 443, namespace: 'demo'),
      ]) {
        expect(
          call,
          throwsA(
            isA<ArgumentError>()
                .having((ArgumentError e) => e.name, 'name', 'host')
                .having((ArgumentError e) => e.message, 'message', message)
                .having((ArgumentError e) => e.invalidValue, 'value', isNull),
          ),
          reason: host,
        );
      }
      // D4.
      expect(
        () => FirebaseDatabase.test(app, emulatorHost: '$host:443'),
        throwsA(
          isA<ArgumentError>()
              .having((ArgumentError e) => e.name, 'name', 'emulatorHost')
              .having((ArgumentError e) => e.message, 'message', message),
        ),
        reason: host,
      );
    }
  });

  test('emulatorDatabase and .emulator do not repeat a host they refuse', () {
    for (final String host in <String>[
      'user:secret@localhost',
      'firebase_emulators',
      'firebasestorage%2egoogleapis%2ecom',
      'local host',
      '127.1',
    ]) {
      for (final void Function() call in <void Function()>[
        () => emulatorDatabase(host, 9000, namespace: 'demo'),
        () => FirebaseDatabase.emulator(app, host: host, port: 9000),
      ]) {
        try {
          call();
        } on ArgumentError catch (e) {
          expect(e.name, 'host', reason: host);
          expect(e.invalidValue, isNull, reason: host);
          expect('$e', isNot(contains(host)), reason: host);
          expect('$e', isNot(contains('secret')), reason: host);
          continue;
        }
        fail('"$host" was accepted');
      }
    }
  });

  test(
    'D1: the rule is not applied to databaseUrl, which only names the namespace',
    () {
      final FirebaseDatabase db = FirebaseDatabase.emulator(
        app,
        host: 'localhost',
        port: 9000,
        databaseUrl: 'https://my-proj-default-rtdb.firebaseio.com',
      );
      expect(
        db.databaseUrl.toString(),
        'http://localhost:9000?ns=my-proj-default-rtdb',
      );
      db.close();
    },
  );

  test('D5, D6: the persistence key of an emulator URL', () {
    expect(
      () => persistenceDatabaseUrl(
        Uri.parse('http://x.firebaseio.com:9000?ns=a'),
      ),
      throwsA(
        isA<FormatException>().having(
          (FormatException e) => e.message,
          'message',
          allOf(
            contains('a production host is not an emulator'),
            isNot(contains('firebaseio')),
          ),
        ),
      ),
    );
    expect(
      persistenceDatabaseUrl(
        Uri.parse('http://127.0.0.1:9000?ns=a'),
      ).toString(),
      'http://127.0.0.1:9000?ns=a',
    );
  });

  group('$_variable, read in a child process', () {
    Future<Object?> readInChild(String? value) async {
      final ProcessResult result = await Process.run(
        Platform.resolvedExecutable,
        <String>[_child],
        environment: <String, String>{_variable: ?value},
        includeParentEnvironment: false,
      );
      expect(result.exitCode, 0, reason: '${result.stderr}');
      return jsonDecode((result.stdout as String).trim());
    }

    test('an accepted value, and no value', () async {
      expect(await readInChild(null), <String, Object?>{'url': null});
      expect(await readInChild('LocalHost:9000'), <String, Object?>{
        'url': 'http://localhost:9000?ns=demo-env-default-rtdb',
      });
    });

    // D3, and rows 12, 20, 25 and 30.
    for (final String value in <String>[
      'my-proj-default-rtdb.firebaseio.com:443',
      'identitytoolkit.googleapis.com:443',
      'firebasestorage%2egoogleapis%2ecom:443',
      'firebase_emulators:9099',
      'user:secret@localhost:9099',
    ]) {
      test('$value is refused, and not repeated', () async {
        expect(await readInChild(value), <String, Object?>{
          'error': _variable,
          'echo': false,
        });
      });
    }
  });
}
