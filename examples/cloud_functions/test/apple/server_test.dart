// bin/apple_relay.dart in a subprocess: what it writes to stdout and stderr while it serves answers
// with tokens, codes and names, bad requests, other methods and paths. It must write its one start
// line and nothing else (a logRequests() middleware, or a print of a field, fails this test).

@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_functions/src/apple_serve.dart';
import 'package:test/test.dart';

const String marker = 'SECRET-MARKER-7f3a';

void main() {
  test('listens on loopback unless HOST or K_SERVICE says otherwise', () {
    const Map<String, String> cloudRun = <String, String>{'K_SERVICE': 'relay'};
    expect(relayAddress(<String, String>{}), InternetAddress.loopbackIPv4);
    expect(
      relayAddress(<String, String>{'HOST': '', 'K_SERVICE': ''}),
      InternetAddress.loopbackIPv4,
    );
    expect(relayAddress(cloudRun), InternetAddress.anyIPv4);
    expect(relayAddress(<String, String>{'HOST': '0.0.0.0'}), '0.0.0.0');
    expect(
      relayAddress(<String, String>{...cloudRun, 'HOST': '127.0.0.1'}),
      '127.0.0.1',
    );
  });

  test('the server logs nothing but its start line', () async {
    final Process server = await Process.start(
      Platform.resolvedExecutable,
      <String>['bin/apple_relay.dart'],
      environment: <String, String>{
        'APPLE_SERVICES_ID': 'com.example.app.web',
        'PORT': '0',
        // As if unset, whatever the machine has.
        'HOST': '',
        'K_SERVICE': '',
        // Forwards unchecked tokens, so that the request with the marker is answered with the
        // form page (the path that handles a token) without Apple's keys.
        'APPLE_RELAY_VERIFY_TOKENS': 'false',
      },
    );
    final List<String> out = <String>[];
    final List<String> err = <String>[];
    final Completer<int> port = Completer<int>();
    final StreamSubscription<String> outs = server.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((String line) {
          out.add(line);
          final Match? m = RegExp(r'port (\d+),').firstMatch(line);
          if (m != null && !port.isCompleted) {
            port.complete(int.parse(m[1]!));
          }
        });
    final StreamSubscription<String> errs = server.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(err.add);
    try {
      final int p = await port.future.timeout(const Duration(seconds: 60));
      final HttpClient client = HttpClient();
      Future<int> send(String method, String path, {String? body}) async {
        final HttpClientRequest request = await client.openUrl(
          method,
          Uri.parse('http://127.0.0.1:$p$path'),
        );
        if (body != null) {
          request.headers.contentType = ContentType(
            'application',
            'x-www-form-urlencoded',
          );
          request.write(body);
        }
        final HttpClientResponse response = await request.close();
        await response.drain<void>();
        return response.statusCode;
      }

      final String state = '54321.${'A' * 43}.${'b' * 43}';
      final String fields = Uri(
        queryParameters: <String, String>{
          'state': state,
          'id_token': 'x.$marker.y',
          'code': marker,
          'user': '{"name":{"firstName":"$marker"}}',
        },
      ).query;
      expect(await send('POST', '/apple', body: fields), 200);
      expect(
        await send('POST', '/apple', body: 'state=$marker&id_token=$marker'),
        400,
      );
      expect(await send('POST', '/apple', body: 'state=$state'), 400);
      expect(await send('GET', '/apple?id_token=$marker'), 405);
      expect(await send('POST', '/other?code=$marker', body: fields), 404);
      client.close(force: true);

      // A client that goes away in the middle of its body, and one that withholds it.
      final String head =
          'POST /apple?code=$marker HTTP/1.1\r\nHost: x\r\n'
          'Content-Type: application/x-www-form-urlencoded\r\nContent-Length: 800\r\n\r\n';
      final Socket gone = await Socket.connect('127.0.0.1', p);
      gone.write('${head}code=$marker');
      await gone.flush();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      gone.destroy();
      final Socket stalled = await Socket.connect('127.0.0.1', p);
      stalled.write(head.replaceFirst('/apple', '/other'));
      final String refusal = await latin1
          .decodeStream(stalled)
          .timeout(const Duration(seconds: 10));
      expect(refusal, startsWith('HTTP/1.1 404 '));
      // Only serveRelay sets it: the handler alone has no limits for the connection.
      expect(refusal, contains('connection: close'));
      stalled.destroy();
    } finally {
      server.kill();
      await server.exitCode;
      await outs.cancel();
      await errs.cancel();
    }
    expect(out, hasLength(1), reason: out.join('\n'));
    expect(out.single, startsWith('apple_relay: port '));
    expect(out.single, contains(', address 127.0.0.1, path /apple'));
    expect(err, isEmpty, reason: err.join('\n'));
    expect(<String>[...out, ...err].join('\n'), isNot(contains(marker)));
  });
}
