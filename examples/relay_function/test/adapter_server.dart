// What adapter_test.dart compiles: a shelf handler that says what it was given, with short times.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:function_server/function_server.dart';
import 'package:http/http.dart' as http;
import 'package:relay_function/relay_function.dart';
import 'package:shelf/shelf.dart';

final http.Client client = ForwardClient();
const Duration ms = Duration(milliseconds: 1);
final String google = 'http://127.0.0.1:${Platform.environment['FAKE_PORT']}';

Future<Response> handle(Request r) async {
  switch (r.url.path) {
    case 'echo':
      return Response(
        200,
        body: jsonEncode(<String, Object?>{
          'method': r.method,
          'uri': '${r.requestedUri}',
          'headers': r.headers,
          'context': r.context.length,
          'body': utf8.decode((await readBody(r)).bytes!),
        }),
        headers: <String, String>{
          'content-type': 'application/json',
          'retry-after': '7',
          'allow': 'POST',
          'content-security-policy': "default-src 'none'",
          'referrer-policy': 'origin',
          'connection': 'close',
        },
      );
    case 'early': // a refusal on the head alone
      return Response(403);
    case 'guarded':
      final (:List<int>? bytes, :int? refusal) = await readBody(r);
      return Response(refusal ?? (bytes!.isEmpty ? 204 : 202));
    case 'header':
      final String name = r.url.query;
      return Response(200, body: 'x', headers: <String, String>{name: 'close'});
    case 'connection':
      return Response(
        200,
        headers: <String, String>{'connection': 'keep-alive'},
      );
    case 'stream':
      return Response(200, body: Stream<List<int>>.value(<int>[97]));
    case 'own-read':
      await r.read().drain<void>();
    case 'second-read':
      await readBody(r);
      await readBody(r);
    case 'moved':
      return Response(
        303,
        headers: <String, String>{'location': 'https://a.b/c'},
      );
    case 'badretry':
      return Response(503, headers: <String, String>{'retry-after': 'soon'});
    case 'html':
      return Response(
        200,
        body: '<p>',
        headers: <String, String>{'content-type': 'text/html'},
      );
    case 'throw':
      throw StateError('SECRETMARKER');
    case 'stray':
      unawaited(Future<void>.error(StateError('SECRETMARKER')));
      await Completer<void>().future;
    case 'notes':
      relayLog('refused: SECRETMARKER');
      relayLog('rate limited: user:SECRETMARKER');
      relayLog('Google Analytics answered "SECRETMARKER"');
      relayLog('Google Analytics unreachable (_Type)');
      return Response(204);
    case 'forward': // twice, as a relay that tries again does
      for (int i = 0; i < 2; i++) {
        await client
            .post(Uri.parse(google), headers: {'x-a': 'b'}, body: 'hi')
            .timeout(ms * 10000);
      }
      return Response(204);
    case 'own': // a relay that gives up by itself
      final Completer<void> abort = Completer<void>();
      Timer(ms * 300, abort.complete);
      try {
        await client.send(
          http.AbortableRequest(
            'POST',
            Uri.parse(google),
            abortTrigger: abort.future,
          ),
        );
      } on http.ClientException {
        return Response(503);
      }
      return Response(204);
    case 'late': // ready only when the answer is out
      await Future<void>.delayed(ms * 3000);
      await client.post(Uri.parse(google), body: 'late');
  }
  return Response(404);
}

void main() => guardProcess(
  () => neverReturn(
    () async => serveForEver(
      serve(handle),
      ServerOptions(
        buildId: 'b1',
        serviceTimeout: ms * 6000,
        bodyCap: 100,
        bodyTime: ms * 600,
        watchdog: ms * 2000,
        answerTime: ms * 2000,
        timedOut: timedOut,
        failed: failed,
      ),
    ),
  ),
);
