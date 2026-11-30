// What the reviewer's check runs (gsi_relay/fs2/b1_portable.py): requests that are reset once they are whole.
import 'dart:async';
import 'dart:io';

import 'package:function_server/function_server.dart';

int working = 0;
int done = 0;
bool end = false;
const Duration ms = Duration(milliseconds: 1);
void mark() => throw StateError('MARK');

Future<Answer> handle(Exchange x) async {
  switch (x.path) {
    case '/stats':
      return Answer.json(200, <String, Object>{
        'rss': ProcessInfo.currentRss >> 20,
        'w': working,
        'done': done,
      });
    case '/slow':
      await x.read();
      await Future<void>.delayed(ms * 1000);
      done++;
      return Answer.json(200, const <String, Object>{});
    case '/slowempty':
      await x.read();
      await Future<void>.delayed(ms * 1000);
      done++;
      return Answer(204);
    case '/two':
      working += 2;
      x.whenOver(() => working--);
      x.whenOver(() => working--); // throws
      await Completer<void>().future;
    case '/stray':
      unawaited(Future<void>.delayed(ms * 50, mark));
      await Future<void>.delayed(ms * 300);
      return Answer.json(200, 1);
    case '/endthrow':
      end = true;
      mark();
  }
  return Answer.json(404, const <String, Object>{});
}

void main() => guardProcess(
  () => neverReturn(
    () => serveForEver(
      handle,
      ServerOptions(
        buildId: 'b1',
        serviceTimeout: ms * 20000,
        watchdog: ms * 4000,
        answerTime: ms * 2000,
        mustEnd: () => end,
      ),
    ),
  ),
);
