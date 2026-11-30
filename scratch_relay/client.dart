// client.dart <port> <watch seconds> <many> <good request> [name|request] ...   (\r\n escaped; "drip" in a name sends 1 byte / 2 s)
import 'dart:async'; import 'dart:convert'; import 'dart:io';
String u(String s) => s.replaceAll(r'\r\n', '\r\n');
Future<String> watch(int port, String req, int secs, {bool drip = false, bool stopAtAnswer = false}) async {
  final s = await Socket.connect('127.0.0.1', port, timeout: const Duration(seconds: 5)); final w = Stopwatch()..start(); int? first; String? head; final end = Completer<String>();
  s.listen((d) { first ??= w.elapsedMilliseconds; head ??= utf8.decode(d, allowMalformed: true).split('\r\n').first; if (stopAtAnswer && !end.isCompleted) end.complete(''); },
    onError: (Object e) { if (!end.isCompleted) end.complete('reset at ${w.elapsedMilliseconds} ms'); },
    onDone: () { if (!end.isCompleted) end.complete('closed at ${w.elapsedMilliseconds} ms'); });
  s.done.then((_) {}, onError: (_) {}); if (req.isNotEmpty) s.write(req);
  final t = drip ? Timer.periodic(const Duration(seconds: 2), (_) { try { s.add([97]); } catch (_) {} }) : null;
  final r = await end.future.timeout(Duration(seconds: secs), onTimeout: () => 'STILL OPEN after $secs s'); t?.cancel(); s.destroy();
  return 'answer=${head ?? 'NONE'}${first == null ? '' : ' at $first ms'}; $r';
}
Future<String> good(int port, String req) async { try { return await watch(port, req, 5, stopAtAnswer: true); } on Object catch (e) { return 'could not connect: ${e.runtimeType}'; } }
Future<void> main(List<String> a) async {
  final port = int.parse(a[0]), secs = int.parse(a[1]), many = int.parse(a[2]), g = u(a[3]);
  print('good request before: ${await good(port, g)}');
  await Future.wait([for (final c in a.skip(4)) if (!c.startsWith('MANY|')) () async { final i = c.indexOf('|'), n = c.substring(0, i); print('${n.padRight(32)} ${await watch(port, u(c.substring(i + 1)), secs, drip: n.contains('drip'))}'); }()]);
  if (many > 0) {
    final c = u(a.firstWhere((x) => x.startsWith('MANY|')).substring(5)); final held = <Socket>[]; var failed = 0, closed = 0; final w = Stopwatch()..start();
    for (var i = 0; i < many; i++) { try { final s = await Socket.connect('127.0.0.1', port, timeout: const Duration(seconds: 2)); s.listen((_) {}, onError: (_) => closed++, onDone: () => closed++); s.done.then((_) {}, onError: (_) {}); s.write(c); held.add(s); } on Object { failed++; if (failed > 5) break; } }
    print('MANY: ${held.length} connected, $failed failed, $closed closed; good request: ${await good(port, g)}');
    for (final at in [25, 45, 65]) { final d = Duration(seconds: at) - w.elapsed; if (!d.isNegative) await Future<void>.delayed(d); print('MANY at $at s: $closed closed; good request: ${await good(port, g)}'); }
  }
  exit(0);
}
