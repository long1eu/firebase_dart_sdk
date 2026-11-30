// What the tests compile: a handler that says what it was given.
import 'dart:async';
import 'dart:convert';

import 'package:function_server/function_server.dart';

Future<Answer> handle(Exchange x) async {
  switch (x.uri.path) {
    case '/refuse':
      return plain(403);
    case '/throw':
      throw StateError('MARK');
    case '/unawaited':
      unawaited(
        Future<void>.delayed(
          const Duration(milliseconds: 20),
          () => throw StateError('MARK'),
        ),
      );
      await Completer<void>().future;
    case '/hang':
      await Completer<void>().future;
    case '/slow':
      await Future<void>.delayed(const Duration(seconds: 2));
    case '/late':
      await Future<void>.delayed(const Duration(milliseconds: 400));
    case '/end':
      end = true;
  }
  if (x.declaresTooMuch) {
    return plain(413);
  }
  final Body body = await x.read();
  return (
    body.refusal ?? 200,
    utf8.encode(jsonEncode(<String, Object?>{'bytes': body.bytes.length})),
  );
}

bool end = false;

void main() => guardProcess(
  () => neverReturn(
    () => serveForEver(
      handle,
      ServerOptions(
        buildId: 'b1',
        bodyCap: 100,
        bodyTime: const Duration(milliseconds: 600),
        watchdog: const Duration(seconds: 4),
        mustEnd: () => end,
      ),
    ),
  ),
);
