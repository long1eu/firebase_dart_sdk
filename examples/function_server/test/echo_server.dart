// What the tests compile: a handler that says what it was given.
import 'dart:async';
import 'dart:io';

import 'package:function_server/function_server.dart';
import 'package:function_server/src/server.dart' show active;

final Log log = Log(const <String>{
  'afterwards', 'refusal', 'over', 'note', 'half', 'freed', 'bad', 'a', 'b', //
  'c', 'd', 'one', 'two', 'long', 'key',
});
int waiting = 0;
int bodies = 0;
final List<(int, Timer)> timers = <(int, Timer)>[];
bool end = false;
final bool pages = Platform.environment['FAILED'] == 'page';
bool endThrows = false;
Future<void>? shared;
final Redirects redirects = Redirects(
  origins: <String>{'https://app.example'},
  loopback: true,
);
late Future<void> Function() failing;
const Duration ms = Duration(milliseconds: 1);
void mark() => throw StateError('MARK');

Future<Answer> handle(Exchange x) async {
  switch (x.path) {
    case '/refuse':
      return Answer.json(403, const <String, Object>{});
    case '/throw':
      mark();
    case '/unawaited':
      unawaited(Future<void>.delayed(ms * 20, mark));
      await Completer<void>().future;
    case '/hang':
      waiting++;
      x.whenOver(() => waiting--);
      await Completer<void>().future;
    case '/badstop':
      x.whenOver(mark);
      await Completer<void>().future;
    case '/stats':
      return Answer.json(200, <String, Object>{
        'waiting': waiting,
        'active': active.length,
        'bodies': bodies,
        'timers': <int>[
          for (final (int ms, Timer t) in timers)
            if (t.isActive) ms,
        ],
        'rss': ProcessInfo.currentRss >> 20,
      });
    case '/slow':
      await Future<void>.delayed(ms * 2000);
    case '/afterwards': // a handler that goes on after its 504
      await Future<void>.delayed(ms * 4500);
      final Body b = await x.read();
      await log.line('afterwards', <String, Object>{
        'refusal': b.refusal ?? 0,
        'over': x.over,
      });
    case '/half': // the answer comes while it reads, and the body ends after that
      try {
        final Body b = await x.read();
        await Future<void>.delayed(ms * 20); // the line of the error first
        await log.line('half', <String, Object>{'refusal': b.refusal ?? 0});
        return Answer(200);
      } finally {
        await log.line('freed');
      }
    case '/twice':
      await x.read();
      await x.read();
    case '/bytes': // a refusal that nobody looked at
      return Answer.json(200, (await x.read()).bytes.length);
    case '/note': // what it was given, also when nobody hears the answer
      final Body b = await x.read();
      await log.line('note', <String, Object>{
        'refusal': b.refusal ?? 0,
        'n': b.refusal == null ? b.bytes.length : 0,
      });
      return Answer(200);
    case '/bodies': // counts the body when it is over, and stays
      x.whenBodyOver(() => bodies++);
      await Future<void>.delayed(ms * 3000);
      return Answer(200);
    case '/refusebody':
      x.whenBodyOver(() => bodies++);
      return Answer(403);
    case '/lateBodies': // asks when it has its answer and nothing reads the body any more
      unawaited(
        Future<void>.delayed(ms * 1300, () => x.whenBodyOver(() => bodies++)),
      );
      return Answer(403);
    case '/layers': // two layers: each takes back its own only, and one that throws stops none
      final void Function() first = x.whenOver(() => waiting -= 100);
      x.whenOver(mark);
      x.whenOver(() => waiting += 7);
      first();
      await Completer<void>().future;
    case '/bodylayers':
      final void Function() first = x.whenBodyOver(() => bodies += 100);
      x.whenBodyOver(mark);
      x.whenBodyOver(() => bodies++);
      first();
      await x.read();
      return Answer(200);
    case '/forked': // an error zone of its own
      final Completer<Answer> c = Completer<Answer>();
      unawaited(
        runZonedGuarded(() async {
          await Future<void>.delayed(ms * 50, mark);
          c.complete(Answer(200));
        }, (_, _) {}),
      );
      return c.future;
    case '/zoned': // a zone, no error zone
      return runZoned(
        () async => Answer.json(200, Zone.current[#a]),
        zoneValues: <Object?, Object?>{#a: 'b'},
      );
    case '/count': // what a caller causes
      log.count(x.rawQuery);
      return Answer(403);
    case '/tearoff':
      <void Function(String)>[log.count].first('the text of a request');
      return Answer(200);
    case '/leftover':
      await Future<void>.delayed(ms * 4300);
      waiting = x.left.inMilliseconds + 1000;
    case '/late2':
      await Future<void>.delayed(ms * 1500);
    case '/long':
      await Future<void>.delayed(ms * 7100);
      return Answer(200);
    case '/noread': // whatever is declared, nobody reads it
      return Answer.json((await x.read()).refusal ?? 200, 'read');
    case '/endthrow':
      end = true;
      mark();
    case '/endhang':
      end = true;
      await Completer<void>().future;
    case '/endstray':
      end = true;
      unawaited(Future<void>.delayed(ms * 20, mark));
      await Completer<void>().future;
    case '/endbad':
      endThrows = true;
      return Answer(200);
    case '/whole': // a whole body, and work after it
      await x.read();
      await Future<void>.delayed(ms * 800);
      return Answer.json(200, const <String, Object>{});
    case '/wholeempty':
      await x.read();
      await Future<void>.delayed(ms * 800);
      return Answer(204);
    case '/wholecap':
      await x.read();
      await Future<void>.delayed(ms * 800);
      return Answer(200, body: 'a' * maxCap, contentType: 'text/plain');
    case '/empty':
      return Answer(403);
    case '/empty204':
      return Answer(204);
    case '/stray': // an error that is nobody's, while the handler works
      unawaited(Future<void>.delayed(ms * 50, mark));
      await Future<void>.delayed(ms * 300);
      return Answer.json(200, 'worked');
    case '/shared':
      await (shared ??= Future<void>.delayed(ms * 300, mark));
    case '/sharedboot':
      await failing();
    case '/large':
      return Answer(200, body: 'a' * (64 << 20), contentType: 'text/plain');
    case '/utf8':
      return Answer(200, body: 'é' * 700000, contentType: 'text/plain');
    case '/cap':
      return Answer(200, body: 'a' * maxCap, contentType: 'text/plain');
    case '/latepage': // starts 0.2 s before the watchdog
      await x.read();
      await Future<void>.delayed(ms * 3800);
      return Answer(200, body: 'a' * maxCap, contentType: 'text/plain');
    case '/page':
      return Answer.page(
        200,
        '<p>hi',
        contentSecurityPolicy: "default-src 'none'",
        referrerPolicy: 'origin',
      );
    case '/503b':
      return Answer(503, retryAfter: ms * 1500);
    case '/stopfirst': // the work stops before the answer is written
      x.whenOver(() => sleep(ms * 600));
      await Completer<void>().future;
    case '/latestop': // asks when it has its answer
      unawaited(
        Future<void>.delayed(ms * 4500, () => x.whenOver(() => waiting += 7)),
      );
      await Completer<void>().future;
    case '/303':
      return redirects.seeOther(Uri.parse('http://127.0.0.1:5000/a?code=x'))!;
    case '/redirect': // wherever the client wants
      return redirects.seeOther(Uri.parse(x.rawQuery)) ?? Answer(400);
    case '/query':
      return Answer.json(200, x.query?.length);
    case '/left':
      return Answer.json(200, x.left.inMilliseconds);
    case '/drains': // what it sees before and after SIGTERM
      final bool before = x.draining;
      await Future<void>.delayed(ms * 1500);
      return Answer.json(200, <Object>[
        before,
        x.draining,
        x.left.inMilliseconds,
      ]);
    case '/address':
      return Answer.json(200, x.remoteAddress);
    case '/badlog':
      await log.line('bad', <String, Object>{
        'a': Duration.zero,
        'b': double.nan,
        'c': Uri(),
        'd': 'a text',
      });
      return Answer(200);
    case '/twolog':
      unawaited(log.line('one'));
      unawaited(log.line('two', <String, Object>{'n': 2}));
      return Answer(200);
    case '/longlog':
      await log.line('long', <String, Object>{
        'a': 1e300,
        'b': 1e300,
        'c': 1e300,
        'd': 'a',
        'one': 1e300,
        'two': 1e300,
        'refusal': 1e300,
        'over': 1e300,
        'note': 1e300,
        'half': 1e300,
        'freed': 1e300,
        'bad': 1e300,
      });
      return Answer(200);
    case '/204':
      return Answer(204);
    case '/503':
      return Answer(503, retryAfter: const Duration(seconds: 30));
    case '/405':
      return Answer(405, allow: 'POST');
    case '/inject':
      return Answer(200, referrerPolicy: 'x\r\nset-cookie: a=b');
    case '/late':
      await Future<void>.delayed(ms * 400);
    case '/header':
      return Answer.json(200, <Object?>[
        for (final String name in <String>['x-one', 'origin', 'content-type'])
          <Object?>[
            x.header(name).isPresent,
            x.header(name).isRepeated,
            x.header(name).single,
          ],
      ]);
    case '/end':
      end = true;
  }
  if (x.declaresTooMuch) {
    return Answer.json(413, const <String, Object>{});
  }
  final Body body = await x.read();
  return Answer.json(body.refusal ?? 200, <String, Object?>{
    'bytes': body.refusal == null ? body.bytes.length : 0,
  });
}

/// With TIMERS set, every timer of 100 ms or more is told when it is made, and kept.
void main() async {
  final String? ends = Platform.environment['ENDS'];
  if (ends != null) {
    // Something else that serves, as the runtime would: only a barrier ends this process.
    await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  }
  switch (ends) {
    case 'callback':
      unawaited(neverReturn(() async {}));
    case 'callback throws':
      unawaited(neverReturn(() async => mark()));
    case 'boot':
      guardProcess(() async {});
    case 'boot throws':
      guardProcess(() async => mark());
    case 'options':
      guardProcess(
        () => neverReturn(
          () => serveForEver(
            handle,
            ServerOptions(buildId: 'b1', serviceTimeout: ms * 14000),
          ),
        ),
      );
    case 'zone':
      guardProcess(
        () => neverReturn(
          () => runZonedGuarded(
            () => serveForEver(
              handle,
              ServerOptions(buildId: 'b1', serviceTimeout: ms * 20000),
            ),
            (_, _) {},
          )!,
        ),
      );
    case 'early':
      guardProcess(() {
        Timer.run(mark);
        return Completer<void>().future;
      });
    default:
      run();
  }
}

void run() => Platform.environment['TIMERS'] == null
    ? serve()
    : runZoned(
        serve,
        zoneSpecification: ZoneSpecification(
          createTimer: (Zone self, ZoneDelegate parent, Zone zone, d, f) {
            final Timer t = parent.createTimer(zone, d, f);
            if (d.inMilliseconds >= 100) {
              timers.add((d.inMilliseconds, t));
              stderr.writeln('timer ${d.inMilliseconds}');
            }
            return t;
          },
        ),
      );

void serve() => guardProcess(
  () => neverReturn(() async {
    final Completer<void> here = Completer<void>();
    failing = () {
      Timer(ms * 300, () {
        if (!here.isCompleted) {
          here.completeError(StateError('MARK'));
        }
      });
      return here.future;
    };
    await serveForEver(
      handle,
      ServerOptions(
        buildId: 'b1',
        serviceTimeout: ms * 30000,
        bodyCap: 100,
        bodyTime: ms * int.parse(Platform.environment['BODYTIME'] ?? '600'),
        watchdog: ms * int.parse(Platform.environment['WATCHDOG'] ?? '4000'),
        answerTime: ms * 3000,
        answerCap: maxCap,
        timedOut: pages
            ? Answer.page(504, '<p>late', contentSecurityPolicy: 'x')
            : null,
        failed: switch (Platform.environment['FAILED']) {
          'page' => Answer.page(500, '<p>bad', contentSecurityPolicy: 'x'),
          'empty' => Answer(500),
          _ => null,
        },
        mustEnd: () => endThrows ? throw StateError('MARK') : end,
      ),
    );
  }),
);
