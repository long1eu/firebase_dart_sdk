// Minimal reproduction of the Realtime Database emulator failure under concurrent REST writes.
//
//   firebase emulators:start --only database --project demo-rtdb-bench   (database emulator jar v4.11.2)
//   dart run tool/bench_rtdb/repro/emulator_npe.dart [host:port] [workers] [requests] [path prefix]
//
// `workers` keep-alive connections each PUT a 100-byte object to a distinct key, `requests` in total. Prints the
// status counts; a 500 "An internal error occurred" (or 503 afterwards) means the emulator hit the NPE in
// RequestContext.addRuleResult (see database-debug.log) and reset the namespace.
import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  final String hostPort = args.isNotEmpty ? args[0] : '127.0.0.1:9410';
  final int workers = args.length > 1 ? int.parse(args[1]) : 16;
  final int total = args.length > 2 ? int.parse(args[2]) : 5000;
  final String prefix = args.length > 3 ? args[3] : 'repro';
  final HttpClient c = HttpClient()..maxConnectionsPerHost = workers;
  final Map<int, int> codes = <int, int>{};
  int next = 0;
  final List<int> body =
      utf8.encode('{"i":1,"name":"item","pad":"${'x' * 70}"}');
  await Future.wait(List<Future<void>>.generate(workers, (_) async {
    while (next < total) {
      final int i = next++;
      final HttpClientRequest r = await c.putUrl(
          Uri.parse('http://$hostPort/$prefix/k$i.json?ns=demo-rtdb-bench'));
      r.headers.contentLength = body.length;
      r.add(body);
      final HttpClientResponse res = await r.close();
      await res.drain<void>();
      codes[res.statusCode] = (codes[res.statusCode] ?? 0) + 1;
    }
  }));
  stdout.writeln('workers=$workers requests=$total status counts: $codes');
  exit(codes.keys.every((int k) => k == 200) ? 0 : 1);
}
