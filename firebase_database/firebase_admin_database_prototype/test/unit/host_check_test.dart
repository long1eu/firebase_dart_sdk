// Copyright 2026 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

// The access token goes only to Realtime Database hosts: these tests pin the
// one rule (`isRealtimeDatabaseUri`) for the database URL, for redirects of
// plain requests and for redirects of listener streams. Each must fail when
// the rule is weakened (substring match, `http`, user info, another port, an
// emulator that follows anywhere).

import 'dart:async';
import 'dart:convert';

import 'package:firebase_admin_database_prototype/database.dart';
import 'package:firebase_admin_database_prototype/src/database/database.dart'
    show DatabaseStreamTiming, isRealtimeDatabaseUri;
import 'package:http/http.dart';
import 'package:http/testing.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// Stands for the authenticated client: records every request it is asked to
/// send (each would carry the access token) and adds an `Authorization`
/// header, as `googleapis_auth`'s client does.
class TokenClient extends BaseClient {
  TokenClient(this.respond);

  static const token = 'Bearer real-access-token';

  final StreamedResponse Function(BaseRequest request) respond;
  final requests = <BaseRequest>[];

  List<String> get hosts => [for (final r in requests) r.url.host];

  @override
  Future<StreamedResponse> send(BaseRequest request) async {
    request.headers['Authorization'] = token;
    requests.add(request);
    return respond(request);
  }
}

StreamedResponse answer(
  String body,
  int status, [
  Map<String, String> headers = const {},
]) =>
    StreamedResponse(Stream.value(utf8.encode(body)), status, headers: headers);

StreamedResponse redirectTo(String location) =>
    answer('', 307, {'location': location});

/// Hosts and URLs that are not Realtime Database: no token for them.
const untrusted = <String>[
  // Other hosts, and look-alikes of the two domains.
  'https://evil.example',
  'https://my-db.firebaseio.com.evil.example',
  'https://my-db.firebasedatabase.app.evil.example',
  'https://evilfirebaseio.com',
  'https://my-db.evilfirebaseio.com',
  'https://my-dbfirebaseio.com',
  'https://firebaseio.com.evil.example',
  'https://firebaseio.com',
  'https://firebasedatabase.app',
  'https://.firebaseio.com',
  'https://my-db..firebaseio.com',
  'https://my-db.firebaseio.co',
  'https://my-db.firebaseio.com.',
  'https://my-db.firebaseio.comx',
  'https://my-db.firebaseio-demo.com',
  'https://127.0.0.1',
  'https://[::1]',
  // The domain somewhere other than the host.
  'https://my-db.firebaseio.com@evil.example',
  'https://my-db.firebaseio.com:x@evil.example',
  'https://evil.example#.firebaseio.com',
  'https://evil.example?.firebaseio.com',
  'https://evil.example/.firebaseio.com',
  r'https://evil.example\.firebaseio.com',
  r'https://evil.example\@my-db.firebaseio.com',
  // User info.
  'https://user@my-db.firebaseio.com',
  'https://user:pw@my-db.firebaseio.com',
  // Ports.
  'https://my-db.firebaseio.com:444',
  'https://my-db.firebaseio.com:8443',
  'https://my-db.firebaseio.com:80',
  'https://my-db.firebaseio.com:99999',
  // Percent-escapes and control characters in the host.
  'https://evil.example%00.firebaseio.com',
  'https://evil.example%2F.firebaseio.com',
  'https://evil.example%23.firebaseio.com',
  'https://evil.example%09.firebaseio.com',
  'https://evil.example%2e.firebaseio.com',
  'https://evil.example\t.firebaseio.com',
  'https://evil.example\n.firebaseio.com',
  'https://evil.example\u0000.firebaseio.com',
  'https://evil.example .firebaseio.com',
  'https://my-db.firebaseio.com\r\nHost: evil.example',
  // Not ASCII: the Kelvin sign lower-cases to "k", a full-width dot.
  'https://my-db.firebaseio.Kom',
  'https://my-db．firebaseio.com',
  'https://[::1].firebaseio.com',
  // Schemes.
  'http://my-db.firebaseio.com',
  'http://my-db.firebaseio.com:443',
  'http://my-db.firebaseio.com:443/x',
  'ftp://my-db.firebaseio.com',
  'ws://my-db.firebaseio.com',
  'https:my-db.firebaseio.com',
  'https:/my-db.firebaseio.com',
];

/// Database URLs that are Realtime Database, with the host requests go to.
const trusted = <String, String>{
  'https://my-db.firebaseio.com': 'my-db.firebaseio.com',
  'https://my-db.firebaseio.com/': 'my-db.firebaseio.com',
  'https://my-db.firebaseio.com:443': 'my-db.firebaseio.com',
  'https://MY-DB.FIREBASEIO.COM': 'my-db.firebaseio.com',
  'HTTPS://my-db.firebaseio.com': 'my-db.firebaseio.com',
  'https://my-db-default-rtdb.firebaseio.com':
      'my-db-default-rtdb.firebaseio.com',
  'https://my-db.europe-west1.firebasedatabase.app':
      'my-db.europe-west1.firebasedatabase.app',
  'https://s-usc1c-nss-2077.firebaseio.com': 's-usc1c-nss-2077.firebaseio.com',
};

String show(String url) => jsonEncode(url);

void main() {
  group('isRealtimeDatabaseUri', () {
    for (final url in trusted.keys) {
      test('accepts ${show(url)}', () {
        expect(isRealtimeDatabaseUri(Uri.parse(url)), isTrue);
      });
    }
    for (final url in untrusted) {
      test('refuses ${show(url)}', () {
        final uri = Uri.tryParse(url);
        expect(uri != null && isRealtimeDatabaseUri(uri), isFalse);
      });
    }
  });

  group('the database URL', () {
    for (final MapEntry(key: url, value: host) in trusted.entries) {
      test('${show(url)} is used', () async {
        final real = TokenClient((_) => answer('null', 200));
        final service = DatabaseService(client: real);
        addTearDown(service.delete);
        await service.database(url: url).ref('a').get();
        expect(
          real.requests.single.url.toString(),
          'https://$host/a.json?format=export',
        );
      });
    }

    for (final url in untrusted) {
      test('${show(url)} is invalid-argument; no request', () async {
        final real = TokenClient((_) => answer('null', 200));
        final asDefault = DatabaseService(client: real, databaseURL: url);
        final asArgument = DatabaseService(
          client: real,
          databaseURL: testDatabaseUrl,
        );
        addTearDown(asDefault.delete);
        addTearDown(asArgument.delete);
        expect(
          asDefault.database,
          throwsDatabaseException(DatabaseErrorCode.invalidArgument),
        );
        expect(
          () => asArgument.database(url: url),
          throwsDatabaseException(DatabaseErrorCode.invalidArgument),
        );
        await pumpEventQueue();
        expect(real.requests, isEmpty);
      });
    }

    test('an explicit emulator URL never uses the real client', () async {
      for (final url in [
        'http://localhost:9000?ns=my-db',
        'http://evil.example?ns=my-db',
        'https://evil.example?ns=my-db',
        'https://my-db.firebaseio.com?ns=my-db',
      ]) {
        final real = TokenClient((_) => answer('null', 200));
        final emulator = FakeHttp();
        final service = DatabaseService(
          client: real,
          emulatorHttpClient: emulator.client,
        );
        addTearDown(service.delete);
        await service.database(url: url).ref('a').get();
        expect(real.requests, isEmpty, reason: url);
        expect(emulator.last.headers['Authorization'], 'Bearer owner');
      }
    });

    test('with an emulator host the URL only names the namespace', () async {
      final real = TokenClient((_) => answer('null', 200));
      final emulator = FakeHttp();
      final service = DatabaseService(
        client: real,
        databaseURL: 'https://my-db.firebaseio.com',
        emulatorHost: '127.0.0.1:9000',
        emulatorHttpClient: emulator.client,
      );
      addTearDown(service.delete);
      await service.database().ref('a').get();
      await service.database(url: 'https://other.example').ref('a').get();
      expect(real.requests, isEmpty);
      expect(emulator.requests.map((r) => '${r.url}'), [
        'http://127.0.0.1:9000/a.json?format=export&ns=my-db',
        'http://127.0.0.1:9000/a.json?format=export&ns=other',
      ]);
    });
  });

  group('emulatorHost', () {
    for (final host in [
      '',
      'localhost',
      ':9000',
      'localhost:',
      'localhost:port',
      'localhost:0',
      'localhost:65536',
      'localhost:123456',
      'http://localhost:9000',
      '//localhost:9000',
      'user@localhost:9000',
      'localhost:9000/path',
      'localhost:9000?q=1',
      'localhost:9000#x',
      'evil.example/p?q=:9000',
      'a b:9000',
      'local\thost:9000',
      'localhost:9000 ',
      '-host:9000',
      '::1:9000',
    ]) {
      test('${show(host)} is invalid-argument', () {
        final service = DatabaseService(
          client: FakeHttp().client,
          databaseURL: testDatabaseUrl,
          emulatorHost: host,
          emulatorHttpClient: FakeHttp().client,
        );
        expect(
          service.database,
          throwsDatabaseException(
            DatabaseErrorCode.invalidArgument,
            'must follow format "host:port"',
          ),
        );
      });
    }

    for (final host in ['localhost:9000', '127.0.0.1:1', '[::1]:65535']) {
      test('${show(host)} is accepted', () async {
        final emulator = FakeHttp();
        final service = DatabaseService(
          client: FakeHttp().client,
          databaseURL: testDatabaseUrl,
          emulatorHost: host,
          emulatorHttpClient: emulator.client,
        );
        await service.database().ref('a').get();
        expect(emulator.last.url.authority, host);
      });
    }
  });

  // A database URL may hold a password (user info) or a legacy database
  // secret (`?auth=`), and so may what is pasted as the emulator host; errors
  // reach logs. One case per error of `DatabaseTarget.resolve`.
  group('no error repeats the URL or the emulator host', () {
    const secret = 'hunter2-secret';

    Matcher doesNotRepeat(String text) => isA<FirebaseDatabaseException>()
        .having((e) => e.message, 'message', isNot(contains(text)))
        .having((e) => '$e', 'toString()', isNot(contains(text)));

    for (final url in [
      'ftp://admin:$secret@my-db.firebaseio.com',
      'https://admin:$secret@my-db.firebaseio.com /',
      'https://admin:$secret@my-db.firebaseio.com/child',
      'http://admin:$secret@localhost:9000',
      'https://my-db.firebaseio.com?ns=&auth=$secret',
      'https://admin:$secret@db.example.com',
      'https://admin:$secret@my-db.firebaseio.com',
      'https://my-db.firebaseio.com:8443?auth=$secret',
      'https://$secret.example.com',
    ]) {
      test('the database URL ${show(url)}', () {
        final service = DatabaseService(client: FakeHttp().client);
        addTearDown(service.delete);
        expect(
          () => service.database(url: url),
          throwsA(
            allOf(
              isDatabaseException(DatabaseErrorCode.invalidArgument, 'URL'),
              doesNotRepeat(secret),
            ),
          ),
        );
      });
    }

    for (final host in [
      'admin:$secret@localhost:9000',
      'localhost:9000?auth=$secret',
      '$secret:99999',
    ]) {
      test('the emulator host ${show(host)}', () {
        final service = DatabaseService(
          client: FakeHttp().client,
          databaseURL: testDatabaseUrl,
          emulatorHost: host,
          emulatorHttpClient: FakeHttp().client,
        );
        addTearDown(service.delete);
        expect(
          service.database,
          throwsA(
            allOf(
              isDatabaseException(
                DatabaseErrorCode.invalidArgument,
                'FIREBASE_DATABASE_EMULATOR_HOST',
              ),
              doesNotRepeat(secret),
            ),
          ),
        );
      });
    }
  });

  group('redirects of a production database', () {
    /// Runs one request whose first answer is a redirect to [location];
    /// returns the client and the outcome.
    Future<(TokenClient, Object?)> follow(String location) async {
      final real = TokenClient(
        (request) => request.url.host == 'my-db.firebaseio.com'
            ? redirectTo(location)
            : answer('7', 200),
      );
      final service = DatabaseService(
        client: real,
        databaseURL: testDatabaseUrl,
      );
      addTearDown(service.delete);
      Object? outcome;
      try {
        outcome = (await service.database().ref('a').get()).val();
      } on Object catch (error) {
        outcome = error;
      }
      return (real, outcome);
    }

    for (final url in untrusted) {
      for (final location in {url, '$url/x.json'}) {
        test('${show(location)} is refused; the token stays', () async {
          final (real, outcome) = await follow(location);
          expect(
            outcome,
            isDatabaseException(DatabaseErrorCode.unavailable),
            reason: 'hosts: ${real.hosts}',
          );
          // Only the first request was made. (A relative reference such as
          // "https:x" resolves to the database itself: never to another host.)
          expect(real.hosts.toSet(), {'my-db.firebaseio.com'});
          expect(real.requests.length, anyOf(1, 6));
        });
      }
    }

    for (final location in [
      '//evil.example/x',
      '//user@s-usc1.firebaseio.com/x',
      '//s-usc1.firebaseio.com:8443/x',
      'https://s-usc1.firebaseio.com:99999/x',
      'https://user:pw@s-usc1.firebaseio.com/x',
      'http://s-usc1.firebaseio.com/x',
      'https://[::1/x',
      'https://s-usc1.firebaseio.com:port/x',
      'https://%zz.firebaseio.com/x',
      '\u0000',
    ]) {
      test('${show(location)} is refused with a typed error', () async {
        final (real, outcome) = await follow(location);
        expect(
          outcome,
          isDatabaseException(DatabaseErrorCode.unavailable, 'Refusing'),
        );
        expect(real.hosts, ['my-db.firebaseio.com']);
      });
    }

    for (final MapEntry(key: location, value: host) in {
      'https://s-usc1.firebaseio.com/a.json': 's-usc1.firebaseio.com',
      'https://S-USC1.FIREBASEIO.COM/a.json': 's-usc1.firebaseio.com',
      'https://s-usc1.firebaseio.com:443/a.json': 's-usc1.firebaseio.com',
      '//s-usc1.firebaseio.com/a.json': 's-usc1.firebaseio.com',
      'https://my-db.europe-west1.firebasedatabase.app/a.json':
          'my-db.europe-west1.firebasedatabase.app',
      '/b.json?orderBy=%22x%22': 'my-db.firebaseio.com',
    }.entries) {
      test('${show(location)} is followed, with the token', () async {
        final real = TokenClient(
          (request) =>
              request.url.path == '/a.json' &&
                  request.url.host == 'my-db.firebaseio.com'
              ? redirectTo(location)
              : answer('7', 200),
        );
        final service = DatabaseService(
          client: real,
          databaseURL: testDatabaseUrl,
        );
        addTearDown(service.delete);
        expect((await service.database().ref('a').get()).val(), 7);
        expect(real.hosts, ['my-db.firebaseio.com', host]);
        expect(real.requests.last.url.isScheme('https'), isTrue);
        expect(real.requests.last.url.port, 443);
        expect(
          real.requests.map((r) => r.headers['Authorization']),
          everyElement(TokenClient.token),
        );
      });
    }

    test('a listener stream is not redirected off Realtime Database '
        'hosts', () async {
      final real = TokenClient((_) => redirectTo('https://evil.example/x'));
      final service = DatabaseService(
        client: real,
        databaseURL: testDatabaseUrl,
        streamTiming: const DatabaseStreamTiming(
          initialBackoff: Duration(milliseconds: 5),
          maxBackoff: Duration(milliseconds: 10),
        ),
      );
      addTearDown(service.delete);
      final subscription = service.database().ref('a').onValue.listen(null);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await subscription.cancel();
      // It keeps retrying the database, and nothing else.
      expect(real.requests.length, greaterThan(1));
      expect(real.hosts.toSet(), {'my-db.firebaseio.com'});
    });

    test('a listener stream follows a redirect to a namespace server, with '
        'the token', () async {
      final real = TokenClient(
        (request) => request.url.host == 'my-db.firebaseio.com'
            ? redirectTo('https://s-usc1.firebaseio.com/a.json?format=export')
            : answer('event: put\ndata: {"path":"/","data":5}\n\n', 200),
      );
      final service = DatabaseService(
        client: real,
        databaseURL: testDatabaseUrl,
      );
      addTearDown(service.delete);
      final event = await service.database().ref('a').onValue.first;
      expect(event.snapshot.val(), 5);
      expect(real.hosts.take(2), [
        'my-db.firebaseio.com',
        's-usc1.firebaseio.com',
      ]);
      expect(real.requests[1].headers['Authorization'], TokenClient.token);
    });

    test('messages do not carry the query (the auth override)', () async {
      final real = TokenClient(
        (_) => redirectTo('https://my-db.firebaseio.com/loop.json'),
      );
      final service = DatabaseService(
        client: real,
        databaseURL: testDatabaseUrl,
        databaseAuthVariableOverride: const {'uid': 'secret-uid'},
      );
      addTearDown(service.delete);
      await expectLater(
        service.database().ref('a').get(),
        throwsA(
          allOf(
            isDatabaseException(
              DatabaseErrorCode.unavailable,
              'Too many redirects',
            ),
            isA<FirebaseDatabaseException>().having(
              (e) => e.message,
              'message',
              isNot(contains('secret-uid')),
            ),
          ),
        ),
      );
    });
  });

  group('redirects of an emulator', () {
    Future<(TokenClient, FakeHttp, Object?)> follow(
      String location, {
      String? url,
      String? emulatorHost = '127.0.0.1:9000',
    }) async {
      final real = TokenClient((_) => answer('7', 200));
      final emulator = FakeHttp(
        (request) => request.url.path == '/a.json'
            ? Response('', 307, headers: {'location': location})
            : Response('7', 200),
      );
      final service = DatabaseService(
        client: real,
        databaseURL: url ?? testDatabaseUrl,
        emulatorHost: emulatorHost,
        emulatorHttpClient: emulator.client,
      );
      addTearDown(service.delete);
      Object? outcome;
      try {
        outcome = (await service.database().ref('a').get()).val();
      } on Object catch (error) {
        outcome = error;
      }
      return (real, emulator, outcome);
    }

    for (final location in [
      'http://127.0.0.1:9001/b.json',
      'http://127.0.0.1/b.json',
      'http://localhost:9000/b.json',
      'http://127.0.0.1.evil.example:9000/b.json',
      'http://evil.example/b.json',
      'https://127.0.0.1:9000/b.json',
      'https://my-db.firebaseio.com/b.json',
      'https://s-usc1.firebaseio.com/b.json',
      'ftp://127.0.0.1:9000/b.json',
      'http://user@127.0.0.1:9000/b.json',
      'http://127.0.0.1:9000@evil.example/b.json',
      '//evil.example/b.json',
      r'http://evil.example\@127.0.0.1:9000/b.json',
      'http://[::1/b.json',
      'http://127.0.0.1:9000\t/b.json',
    ]) {
      test('${show(location)} is refused', () async {
        final (real, emulator, outcome) = await follow(location);
        expect(
          outcome,
          isDatabaseException(DatabaseErrorCode.unavailable, 'Refusing'),
        );
        expect(emulator.requests, hasLength(1));
        expect(real.requests, isEmpty);
      });
    }

    test('the same origin is followed, with Bearer owner, never the real '
        'client', () async {
      for (final location in [
        'http://127.0.0.1:9000/b.json?ns=my-db',
        '/b.json?ns=my-db',
        '//127.0.0.1:9000/b.json?ns=my-db',
      ]) {
        final (real, emulator, outcome) = await follow(location);
        expect(outcome, 7, reason: location);
        expect(emulator.requests.map((r) => r.url.authority), [
          '127.0.0.1:9000',
          '127.0.0.1:9000',
        ]);
        expect(
          emulator.requests.map((r) => r.headers['Authorization']),
          everyElement('Bearer owner'),
        );
        expect(real.requests, isEmpty);
      }
    });

    test('an explicit emulator URL follows only its own origin', () async {
      final (real, emulator, outcome) = await follow(
        'http://localhost:9001/b.json',
        url: 'http://localhost:9000?ns=my-db',
        emulatorHost: null,
      );
      expect(outcome, isDatabaseException(DatabaseErrorCode.unavailable));
      expect(emulator.requests, hasLength(1));
      expect(real.requests, isEmpty);
    });
  });

  test('the fake token client is what the tests think it is', () async {
    // Guards the guard: a request through it is recorded with the token.
    final real = TokenClient((_) => answer('null', 200));
    await MockClient((r) async => Response('', 200)).get(Uri.http('x', ''));
    await real.get(Uri.https('my-db.firebaseio.com', '/a.json'));
    expect(real.requests.single.headers['Authorization'], TokenClient.token);
  });
}
