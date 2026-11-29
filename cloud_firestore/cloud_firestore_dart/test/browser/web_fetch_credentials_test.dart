// The two options of `fetch` that keep the credentials of a request where they belong
// (lib/src/firebase/firestore/remote/datastore/web/fetch_http_client.dart), in a real browser:
//
// * `redirect: 'error'`: WebChannel carries the Authorization and App Check values in the body of the handshake
//   POST, REST in headers. A browser that follows a 307 or 308 sends the request again, body included, to wherever
//   the response says.
// * `credentials: 'omit'`: no cookies of the browser, except to a Cloud Workstations host from Firestore Lite.
//
// Each is checked twice: on the `RequestInit` that reaches `fetch` (a fake `fetch`), and on what a server sees
// (an HTTP server in the test runner, no emulator needed):
//
//   dart test -p chrome test/browser/web_fetch_credentials_test.dart
//   dart test -p chrome -c dart2wasm test/browser/web_fetch_credentials_test.dart

@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/web/fetch_http_client.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/web/rest_client.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/web/web_channel.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/web/web_http_client.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

const String _database = 'projects/demo-test/databases/(default)';

/// Runs in the test runner (the VM). Answers with the CORS headers a browser needs to let a page of another origin
/// read the response, also with credentials; `/redirect` answers 307 to `/target`; `/log` returns what the other
/// paths received.
const String _server = r'''
import 'dart:convert';
import 'dart:io';

Future<void> hybridMain(dynamic channel) async {
  final HttpServer server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final List<Map<String, Object?>> log = <Map<String, Object?>>[];
  server.listen((HttpRequest request) async {
    final HttpResponse response = request.response;
    response.headers
      ..set('Access-Control-Allow-Origin', request.headers.value('origin') ?? '*')
      ..set('Access-Control-Allow-Credentials', 'true')
      ..set('Access-Control-Allow-Headers', 'content-type, authorization')
      ..set('Cache-Control', 'no-store');
    final String body = await utf8.decodeStream(request);
    final String path = request.uri.path;
    if (request.method == 'OPTIONS') {
      response.statusCode = 204;
    } else if (path == '/log') {
      response.write(jsonEncode(log));
    } else {
      log.add(<String, Object?>{
        'path': path,
        'method': request.method,
        'body': body,
        'cookie': request.headers.value('cookie'),
      });
      if (path == '/redirect') {
        response.statusCode = 307;
        response.headers.set('Location', '/target');
      } else {
        response.write('ok');
      }
    }
    await response.close();
  });
  channel.sink.add(server.port);
  await channel.stream.drain<void>();
  await server.close(force: true);
}
''';

/// A `fetch` that records its arguments and answers 200 without a network.
class _FakeFetch {
  final List<(String, web.RequestInit)> calls = <(String, web.RequestInit)>[];
  JSAny? _original;

  void install() {
    _original = globalContext.getProperty('fetch'.toJS);
    globalContext.setProperty(
      'fetch'.toJS,
      ((JSString url, web.RequestInit init) {
        calls.add((url.toDart, init));
        return Future<web.Response>.value(web.Response('{}'.toJS)).toJS;
      }).toJS,
    );
  }

  void restore() => globalContext.setProperty('fetch'.toJS, _original);

  web.RequestInit get single => calls.single.$2;
}

void main() {
  group('the RequestInit that reaches fetch', () {
    late _FakeFetch fetch;
    late FetchHttpClient client;

    setUp(() {
      fetch = _FakeFetch()..install();
      addTearDown(fetch.restore);
      client = FetchHttpClient();
      addTearDown(client.close);
    });

    test('a request sends no cookies and does not follow a redirect', () async {
      final WebHttpResponse response = await client
          .send('POST', Uri.parse('https://firestore.example/x'), body: 'b')
          .response;
      expect(await response.readAll(), '{}');
      expect(fetch.calls.single.$1, 'https://firestore.example/x');
      expect(fetch.single.method, 'POST');
      expect(fetch.single.credentials, 'omit');
      expect(fetch.single.redirect, 'error');
    });

    test('with includeCredentials it sends the cookies, and still does not '
        'follow a redirect', () async {
      final WebHttpResponse response = await client
          .send(
            'POST',
            Uri.parse('https://firestore.example/x'),
            includeCredentials: true,
          )
          .response;
      await response.readAll();
      expect(fetch.single.credentials, 'include');
      expect(fetch.single.redirect, 'error');
    });

    test(
      'the WebChannel handshake, which carries the tokens in its body',
      () async {
        final WebChannelStream stream = WebChannelStream(
          client,
          'https://abc.cloudworkstations.dev/google.firestore.v1.Firestore/Listen/channel',
          _database,
          const <String, String>{'Authorization': 'Bearer the-id-token'},
        );
        stream.messages.listen((_) {}, onError: (Object _) {});
        stream.send('{"database":"$_database"}');
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await stream.close();

        final web.RequestInit handshake = fetch.calls.first.$2;
        expect(
          (handshake.body as JSString?)?.toDart,
          contains('the-id-token'),
          reason: 'the request this test is about',
        );
        for (final (String url, web.RequestInit init) in fetch.calls) {
          // Not even to a Cloud Workstations host: only Firestore Lite does that.
          expect(init.credentials, 'omit', reason: url);
          expect(init.redirect, 'error', reason: url);
        }
      },
    );

    test('a REST call: cookies only to a Cloud Workstations host, and only '
        'when asked to', () async {
      Future<web.RequestInit> call(
        String baseUrl, {
        required bool forward,
      }) async {
        fetch.calls.clear();
        await RestClient(
          client,
          baseUrl,
          forwardCloudWorkstationCredentials: forward,
        ).invoke(
          'Commit',
          <String, Object?>{'database': _database},
          const <String, String>{'Authorization': 'Bearer the-id-token'},
        );
        return fetch.single;
      }

      for (final (String baseUrl, bool forward, String credentials)
          in <(String, bool, String)>[
            ('https://firestore.googleapis.com', false, 'omit'),
            ('https://firestore.googleapis.com', true, 'omit'),
            ('https://abc.cloudworkstations.dev', false, 'omit'),
            ('https://abc.cloudworkstations.dev', true, 'include'),
            // Look-alikes of the Workstations suffix.
            ('https://evilcloudworkstations.dev', true, 'omit'),
            ('https://abc.cloudworkstations.dev.evil.example', true, 'omit'),
            ('https://cloudworkstations.dev', true, 'omit'),
          ]) {
        final web.RequestInit init = await call(baseUrl, forward: forward);
        expect(init.credentials, credentials, reason: '$baseUrl $forward');
        expect(init.redirect, 'error', reason: '$baseUrl $forward');
      }
    });
  });

  group('what a server sees', () {
    late Uri server;
    late FetchHttpClient client;

    setUpAll(() async {
      final dynamic channel = spawnHybridCode(_server);
      final int port = ((await channel.stream.first) as num).toInt();
      // The host of the page: its cookies are those of that host, whatever the port.
      server = Uri(
        scheme: 'http',
        host: web.window.location.hostname,
        port: port,
      );
    });

    setUp(() {
      client = FetchHttpClient();
      addTearDown(client.close);
    });

    /// What the server received since [from], oldest first.
    Future<List<Map<String, Object?>>> log({int from = 0}) async {
      final web.Response response = await web.window
          .fetch(server.resolve('/log').toString().toJS)
          .toDart;
      final List<Object?> entries =
          jsonDecode((await response.text().toDart).toDart) as List<Object?>;
      return entries
          .skip(from)
          .map(
            (Object? e) =>
                (e! as Map<Object?, Object?>).cast<String, Object?>(),
          )
          .toList();
    }

    test('a 307 is an error, and its target never gets the body', () async {
      final int before = (await log()).length;
      const String body = 'headers=Authorization:Bearer the-id-token';

      // What the browser does when left alone: the target gets the request again, body included.
      final web.Response followed = await web.window
          .fetch(
            server.resolve('/redirect').toString().toJS,
            web.RequestInit(method: 'POST', body: body.toJS),
          )
          .toDart;
      expect(followed.redirected, isTrue);
      expect(await log(from: before), <Matcher>[
        containsPair('path', '/redirect'),
        allOf(containsPair('path', '/target'), containsPair('body', body)),
      ]);

      // And through the client of the transport.
      final int then = (await log()).length;
      await expectLater(
        client
            .send(
              'POST',
              server.resolve('/redirect'),
              headers: const <String, String>{'Content-Type': 'text/plain'},
              body: body,
            )
            .response,
        throwsA(anything),
      );
      // Time for a request to the target, if the browser made one.
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(await log(from: then), <Matcher>[
        allOf(containsPair('path', '/redirect'), containsPair('body', body)),
      ]);
    });

    // The server is of another origin, where the default 'same-origin' sends no cookie either: this pins the
    // opt-in (includeCredentials), and the fake-fetch tests above pin `credentials: 'omit'` itself.
    test('the cookies of the browser are not sent, unless asked for', () async {
      web.document.cookie = 'fs_probe=1; path=/';
      addTearDown(() => web.document.cookie = 'fs_probe=; path=/; max-age=0');
      final int before = (await log()).length;

      Future<void> post(String path, {required bool includeCredentials}) async {
        final WebHttpResponse response = await client
            .send(
              'POST',
              server.resolve(path),
              headers: const <String, String>{'Content-Type': 'text/plain'},
              body: 'b',
              includeCredentials: includeCredentials,
            )
            .response;
        expect(await response.readAll(), 'ok');
      }

      await post('/plain', includeCredentials: false);
      // The control: the browser has a cookie it would send to this server.
      await post('/workstation', includeCredentials: true);

      expect(await log(from: before), <Matcher>[
        allOf(containsPair('path', '/plain'), containsPair('cookie', isNull)),
        allOf(
          containsPair('path', '/workstation'),
          containsPair('cookie', contains('fs_probe=1')),
        ),
      ]);
    });
  });
}
