// The emulator host of FirebaseStorage goes through the one emulator host rule (EmulatorHost of
// _firebase_transport_dart), and its tokens through rule T: the shared table of the design note of
// 2026-12-06 and of its review, through the public constructor and the environment variable.
// Nothing here replaces the parser: the HTTP client only records.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_storage_dart/firebase_storage_dart.dart';
import 'package:firebase_storage_dart/src/errors.dart';
import 'package:firebase_storage_dart/src/request/requester.dart';
import 'package:test/test.dart';

import 'fakes.dart';

const String _child = 'test/support/print_emulator_from_environment.dart';

/// Accepted: the input and the origin the requests go to.
const List<(String, String)> _accepted = <(String, String)>[
  ('127.0.0.1:9099', 'http://127.0.0.1:9099'),
  ('localhost:9099', 'http://localhost:9099'),
  ('LOCALHOST:9099', 'http://localhost:9099'),
  ('[::1]:9099', 'http://[::1]:9099'),
  ('[0:0:0:0:0:0:0:1]:9099', 'http://[::1]:9099'),
  ('10.0.2.2:9099', 'http://10.0.2.2:9099'),
  ('0.0.0.0:9099', 'http://0.0.0.0:9099'),
  ('my-mac.local:9099', 'http://my-mac.local:9099'),
  (
    '9099-ws.cluster-x.cloudworkstations.dev:443',
    'https://9099-ws.cluster-x.cloudworkstations.dev:443',
  ),
  (
    'a.cloudworkstations.dev.example.com:443',
    'http://a.cloudworkstations.dev.example.com:443',
  ),
  ('notgoogleapis.com:9099', 'http://notgoogleapis.com:9099'),
  ('googleapis.com.example.org:9099', 'http://googleapis.com.example.org:9099'),
  ('hosted.app.example.org:1', 'http://hosted.app.example.org:1'),
  ('localhost:65535', 'http://localhost:65535'),
  ('localhost:1', 'http://localhost:1'),
  ('localhost:09099', 'http://localhost:9099'),
  ('-bad-.example:9099', 'http://-bad-.example:9099'),
  // Punycode of an ASCII label: sent as it is; no such domain exists.
  ('xn--googleapis-.com:443', 'http://xn--googleapis-.com:443'),
  ('[::ffff:127.0.0.1]:9099', 'http://[::ffff:7f00:1]:9099'),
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
  // Storage does not trim.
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
  '',
];

void main() {
  late FirebaseApp app;
  late List<Recorded> requests;

  setUp(() {
    app = newApp();
    requests = <Recorded>[];
    app.authProvider = FakeAuth(<String>['user-token']);
    app.appCheckProvider = FakeAppCheck(const AppCheckTokenResult('app-check'));
  });

  tearDown(() => app.delete());

  FirebaseStorage storageOf(String? emulatorHost, {String? mockUserToken}) {
    final FirebaseStorage storage = storageWith(
      app,
      (Recorded r) => json(<String, Object?>{'name': 'o', 'bucket': 'b'}),
      requests: requests,
      emulatorHost: emulatorHost,
      mockUserToken: mockUserToken,
    );
    addTearDown(storage.close);
    return storage;
  }

  StorageRequest get(String url) => StorageRequest(
    method: 'GET',
    url: Uri.parse(url),
    timeout: Duration.zero,
    errorMapper: sharedErrorMapper('b', 'o'),
  );

  test(
    'accepted values: the request and the token go to the parsed host',
    () async {
      for (final (String given, String origin) in _accepted) {
        requests.clear();
        final FirebaseStorage storage = storageOf(given);
        expect(storage.emulatorHost, given, reason: given);
        expect(storage.origin, origin, reason: given);
        await storage.ref('o').getMetadata();
        final Uri target = Uri.parse(origin);
        final Uri sent = requests.single.url;
        expect(sent.scheme, target.scheme, reason: given);
        expect(sent.host, target.host, reason: given);
        expect(sent.port, target.port, reason: given);
        expect(sent.userInfo, isEmpty, reason: given);
        expect(sent.path, '/v0/b/b/o/o', reason: given);
        expect(
          requests.single.headers['authorization'],
          'Firebase user-token',
          reason: given,
        );
      }
    },
  );

  test(
    'refused values: an ArgumentError without the input, and no request',
    () {
      for (final String input in _refused) {
        for (final String? mock in <String?>[null, 'owner-secret-token']) {
          try {
            storageOf(input, mockUserToken: mock);
          } on ArgumentError catch (e) {
            expect(e.name, 'emulatorHost', reason: '"$input"');
            expect(e.invalidValue, isNull, reason: '"$input"');
            final String text = '$e | ${e.message}';
            if (input.trim().length > 1) {
              expect(text, isNot(contains(input.trim())), reason: '"$input"');
            }
            for (final String part in <String>[
              'secret',
              'googleapis',
              '9099',
            ]) {
              expect(text, isNot(contains(part)), reason: '"$input"');
            }
            continue;
          }
          fail('"$input" was accepted');
        }
      }
      expect(requests, isEmpty);
    },
  );

  test('the messages are those of the rule', () {
    String messageOf(String input) {
      try {
        FirebaseStorage(app, emulatorHost: input);
      } on ArgumentError catch (e) {
        return '${e.message}';
      }
      fail('"$input" was accepted');
    }

    expect(
      messageOf('localhost'),
      startsWith('emulator host: expected host:port'),
    );
    expect(
      messageOf('localhost:0'),
      startsWith('emulator host: the port must be 1 to 65535'),
    );
    expect(
      messageOf('[:::]:9199'),
      startsWith('emulator host: not an IPv6 address'),
    );
    expect(
      messageOf('127.1:9199'),
      startsWith('emulator host: not an IPv4 address'),
    );
    expect(
      messageOf('firebasestorage.googleapis.com:443'),
      startsWith('emulator host: a production host is not an emulator'),
    );
  });

  group('tokens (rule T)', () {
    Future<Recorded> sent(FirebaseStorage storage, String url) async {
      requests.clear();
      await storage.requester.send(get(url));
      return requests.single;
    }

    test('S1: the emulator gets them over http', () async {
      final FirebaseStorage storage = storageOf('my-mac.local:9199');
      for (final String url in <String>[
        'http://my-mac.local:9199/v0/b/b/o/o',
        'http://MY-MAC.local:9199/v0/b/b/o/o',
        'https://upload.example/session',
        'http://localhost:9199/v0/b',
        'http://127.0.0.1:9199/v0/b',
        'http://[::1]:9199/v0/b',
        'http://[0:0:0:0:0:0:0:1]:9199/v0/b',
      ]) {
        final Recorded request = await sent(storage, url);
        expect(
          request.headers['Authorization'],
          'Firebase user-token',
          reason: url,
        );
        expect(request.headers['X-Firebase-AppCheck'], 'app-check');
      }
    });

    test('S2, S3: another port, another host or user info get none', () async {
      final FirebaseStorage storage = storageOf('my-mac.local:9199');
      for (final String url in <String>[
        'http://my-mac.local:9200/v0/b/b/o/o',
        'http://other.local:9199/v0/b/b/o/o',
        'http://user@my-mac.local:9199/v0/b/b/o/o',
        'https://user@upload.example/session',
        'http://my-mac.local.:9199/v0/b/b/o/o',
        'http://a.localhost:9199/v0/b',
        'http://127.999.1.1:9199/v0/b',
        'http://127.0.0.01:9199/v0/b',
        'http://127.1:9199/v0/b',
        'http://[::2]:9199/v0/b',
        'http://example.com/v0/b',
      ]) {
        final Recorded request = await sent(storage, url);
        expect(request.headers['Authorization'], isNull, reason: url);
        expect(request.headers['X-Firebase-AppCheck'], isNull, reason: url);
      }
    });

    test('an IPv6 emulator matches in every spelling', () async {
      final FirebaseStorage storage = storageOf('[2001:DB8:0:0:0:0:0:A]:9199');
      expect(storage.origin, 'http://[2001:db8::a]:9199');
      for (final String url in <String>[
        'http://[2001:db8::a]:9199/v0/b/b/o/o',
        'http://[2001:0DB8:0:0:0:0:0:000A]:9199/v0/b/b/o/o',
      ]) {
        final Recorded request = await sent(storage, url);
        expect(
          request.headers['Authorization'],
          'Firebase user-token',
          reason: url,
        );
      }
      final Recorded other = await sent(
        storage,
        'http://[2001:db8::b]:9199/v0/b/b/o/o',
      );
      expect(other.headers['Authorization'], isNull);
    });
  });

  test(
    'S4: a URL of the emulator is accepted whatever the case it was given in',
    () {
      final FirebaseStorage storage = storageOf('MY-MAC.local:9199');
      expect(
        storage.refFromUrl('http://my-mac.local:9199/v0/b/bucket/o/a').fullPath,
        'a',
      );
      expect(
        () => storage.refFromUrl('http://other.local:9199/v0/b/bucket/o/a'),
        throwsA(isA<FirebaseStorageException>()),
      );
    },
  );

  test('S5: mockUserToken without emulatorHost is refused', () {
    expect(
      () => storageOf(null, mockUserToken: 'owner-secret-token'),
      throwsA(
        isA<ArgumentError>()
            .having((ArgumentError e) => e.name, 'name', 'mockUserToken')
            .having(
              (ArgumentError e) => '$e',
              'text',
              isNot(contains('owner-secret-token')),
            ),
      ),
    );
  });

  test('two spellings of one emulator are equal', () {
    expect(storageOf('[0:0:0:0:0:0:0:1]:9199'), storageOf('[::1]:9199'));
    expect(
      storageOf('[0:0:0:0:0:0:0:1]:9199').hashCode,
      storageOf('[::1]:9199').hashCode,
    );
    expect(storageOf('LOCALHOST:9199'), storageOf('localhost:9199'));
    expect(storageOf('localhost:9199'), isNot(storageOf('127.0.0.1:9199')));
  });

  group('FIREBASE_STORAGE_EMULATOR_HOST, read in a child process', () {
    Future<Object?> readInChild(String? value) async {
      final ProcessResult result = await Process.run(
        Platform.resolvedExecutable,
        <String>[_child],
        environment: <String, String>{'FIREBASE_STORAGE_EMULATOR_HOST': ?value},
        includeParentEnvironment: false,
      );
      expect(result.exitCode, 0, reason: '${result.stderr}');
      return jsonDecode((result.stdout as String).trim());
    }

    test('an accepted value, and no value', () async {
      expect(await readInChild(null), <String, Object?>{
        'origin': 'https://firebasestorage.googleapis.com',
      });
      expect(await readInChild('LocalHost:9199'), <String, Object?>{
        'origin': 'http://localhost:9199',
      });
    });

    for (final String value in <String>[
      'identitytoolkit.googleapis.com:443',
      'firebasestorage%2egoogleapis%2ecom:443',
      'firebase_emulators:9099',
      'user:secret@localhost:9099',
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
