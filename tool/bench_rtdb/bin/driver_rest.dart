// REST floor driver: the same scenarios over plain HTTP (dart:io HttpClient, keep-alive), no sync
// logic. Usage: dart run bin/driver_rest.dart --scenario=NAME --scenarios=FILE --endpoint=HOST:PORT
// Prints one JSON line. Listener scenarios (child_events) report status "skipped": REST cannot
// listen.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bench_rtdb/kit.dart';

late String base;
late String project;

Uri url(String path, [Map<String, String> q = const <String, String>{}]) =>
    Uri.parse('$base/$path.json')
        .replace(queryParameters: <String, String>{'ns': project, ...q});

Future<(int, String, HttpClientResponse)> call(
    HttpClient c, String method, Uri u,
    {Object? body,
    Map<String, String> headers = const <String, String>{}}) async {
  final HttpClientRequest req = await c.openUrl(method, u);
  headers.forEach(req.headers.set);
  if (body != null) {
    final List<int> bytes = utf8.encode(jsonEncode(body));
    req.headers.contentLength = bytes.length;
    req.add(bytes);
  }
  final HttpClientResponse res = await req.close();
  final String text = await utf8.decodeStream(res);
  return (res.statusCode, text, res);
}

Future<void> main(List<String> args) async {
  final DriverArgs a = DriverArgs(args);
  final Scenarios sc = Scenarios.load(a.scenariosFile);
  project = a.project ?? sc.project;
  base = 'http://${a.endpoint}';
  final Map<String, Object?> s = sc.byName(a.scenario);
  final DriverResult out = DriverResult(
      'rest',
      'dart:io HttpClient (Dart ${Platform.version.split(' ').first})',
      a.scenario);
  try {
    switch (s['kind']) {
      case 'baseline':
        // runtime started, no request made: the RSS floor of this driver
        break;
      case 'cold_connect':
        await coldConnect(s, out);
      case 'snapshot':
        await snapshot(s, out);
      case 'write':
        await write(s, out);
      case 'query':
        await query(s, out);
      case 'transaction':
        await transaction(s, out);
      default:
        out.status = 'skipped';
        out.error = 'REST cannot run ${s['kind']} (no listeners)';
    }
  } on Object catch (e, st) {
    out.status = 'error';
    out.error = '$e\n$st'.split('\n').take(4).join(' | ');
  }
  out.print_();
  exit(0);
}

double elapsedMs(Stopwatch sw) => sw.elapsedMicroseconds / 1000;

Future<void> coldConnect(Map<String, Object?> s, DriverResult out) async {
  final int runs = s['runs']! as int, warmup = s['warmup']! as int;
  final List<double> v = <double>[];
  for (int r = 0; r < warmup + runs; r++) {
    final HttpClient c = HttpClient();
    final Stopwatch sw = Stopwatch()..start();
    final (int code, String t, _) =
        await call(c, 'GET', url(s['path']! as String));
    final Object? j = jsonDecode(t);
    final double total = elapsedMs(sw);
    if (r == 0) out.extra['first_run_ms'] = r3(total);
    if (r >= warmup) v.add(total);
    if (code != 200) out.correct = false;
    out.checkData('connect $r', j, s['expect_hash']);
    c.close(force: true);
    out.opsTotal++;
  }
  out.metric('connect_to_first_value_ms', 'ms', v);
}

Future<void> snapshot(Map<String, Object?> s, DriverResult out) async {
  final int runs = s['runs']! as int, warmup = s['warmup']! as int;
  final String path = s['path']! as String;
  final List<double> ftotal = <double>[], ffetch = <double>[];
  for (int r = 0; r < warmup + runs; r++) {
    final HttpClient c = HttpClient();
    final Stopwatch sw = Stopwatch()..start();
    final (int code, String t, _) = await call(c, 'GET', url(path));
    final double f = elapsedMs(sw);
    final Object? j = jsonDecode(t);
    final double tt = elapsedMs(sw);
    if (code != 200 || j is! Map) out.correct = false;
    if (r >= warmup) {
      ftotal.add(tt);
      ffetch.add(f);
      out.extra['leaves'] = (j as Map<Object?, Object?>).length;
    }
    out.checkData('fresh read $r', j, s['expect_hash']);
    out.opsTotal++;
    c.close(force: true);
  }
  out.metric('fresh_connection_get_plus_val_ms', 'ms', ftotal);
  out.metric('fresh_connection_get_ms', 'ms', ffetch);
  final HttpClient c = HttpClient();
  await call(c, 'GET', url('bench/tiny'));
  final List<double> total = <double>[];
  String last = 'null';
  for (int r = 0; r < warmup + runs; r++) {
    final Stopwatch sw = Stopwatch()..start();
    (_, last, _) = await call(c, 'GET', url(path));
    if (r >= warmup) total.add(elapsedMs(sw));
    out.opsTotal++;
  }
  out.metric('get_ms_warm_connection', 'ms', total);
  out.checkData('last warm read', jsonDecode(last), s['expect_hash']);
  c.close(force: true);
}

/// One write request of the scenario's op with index [i] under [root].
Future<void> writeOne(
    HttpClient c, String op, int i, String root, DriverResult out) async {
  final Map<String, Object?> p = payload(i);
  final (int code, String body, _) = switch (op) {
    'set' => await call(c, 'PUT', url('$root/$i'), body: p),
    'update' => await call(c, 'PATCH', url(root), body: <String, Object?>{
        '$i/i': i,
        '$i/name': p['name'],
        '$i/pad': p['pad']
      }),
    'update_spread' => await call(c, 'PATCH', url('$root/$i'), body: p),
    'update_same' => await call(c, 'PATCH', url(root), body: <String, Object?>{
        'x/i': i,
        'x/name': p['name'],
        'x/pad': p['pad']
      }),
    'push' => await call(c, 'POST', url(root), body: p),
    _ => throw ArgumentError('unknown write op $op'),
  };
  if (code != 200) {
    out.correct = false;
    out.extra['bad_responses'] =
        ((out.extra['bad_responses'] as int?) ?? 0) + 1;
    out.extra['first_bad'] ??=
        '$op $root/$i -> $code ${body.length > 200 ? body.substring(0, 200) : body}';
  }
  out.opsTotal++;
}

Future<void> write(Map<String, Object?> s, DriverResult out) async {
  final int runs = s['runs']! as int, warmup = s['warmup']! as int;
  final String path = s['path']! as String, op = s['op']! as String;
  final int seq = s['seq_ops']! as int, piped = s['pipelined_ops']! as int;
  final HttpClient c = HttpClient()..maxConnectionsPerHost = 1;
  for (int i = 0; i < warmup; i++) {
    await writeOne(c, op, i, '$path/warm', out);
  }
  final List<double> ack = <double>[];
  for (int i = 0; i < seq; i++) {
    final Stopwatch sw = Stopwatch()..start();
    await writeOne(c, op, i, '$path/seq', out);
    ack.add(elapsedMs(sw));
  }
  final List<double> tput = <double>[];
  for (int r = 0; r < runs; r++) {
    final Stopwatch sw = Stopwatch()..start();
    // One request in flight: two or more concurrent REST writes make the emulator's rules evaluator
    // throw (HTTP 500 and a namespace reset, see the report); 16 and 4 in flight both did
    for (int i = 0; i < piped; i++) {
      await writeOne(c, op, i, '$path/p$r', out);
    }
    tput.add(piped / (sw.elapsedMicroseconds / 1e6));
  }
  out.metric('seq_ack_ms', 'ms', ack);
  out.metric('pipelined_ops_per_s', 'ops/s', tput);
  out.extra['in_flight'] = 1;
  c.close(force: true);
}

Future<void> query(Map<String, Object?> s, DriverResult out) async {
  final int runs = s['runs']! as int, warmup = s['warmup']! as int;
  final int limit = s['limit']! as int;
  final List<Object?>? want = s['expect_hashes'] as List<Object?>?;
  final HttpClient c = HttpClient();
  await call(c, 'GET', url('bench/tiny'));
  final List<double> v = <double>[];
  for (int r = 0; r < warmup + runs; r++) {
    final Stopwatch sw = Stopwatch()..start();
    final (int code, String t, _) = await call(
        c,
        'GET',
        url(s['path']! as String, <String, String>{
          'orderBy': '"${s['child']}"',
          'limitToLast': '${limit + r}'
        }));
    final Object? j = jsonDecode(t);
    final double ms = elapsedMs(sw);
    if (code != 200 || j is! Map || j.length != limit + r) out.correct = false;
    if (r >= warmup) v.add(ms);
    out.opsTotal++;
    out.checkData('query $r', j, want?[r]);
  }
  out.metric('query_ms', 'ms', v);
  c.close(force: true);
}

/// One client's increments by ETag and if-match, retried on 412 (at most 25 tries, like the SDKs).
Future<void> restIncrements(String p, int inc, TxLedger ledger,
    DriverResult out, void Function(bool committed) count) async {
  final HttpClient c = HttpClient();
  for (int i = 0; i < inc; i++) {
    int tries = 0;
    while (true) {
      if (++tries > 25) {
        ledger.failed('maxretries');
        break;
      }
      final (int gcode, String t, HttpClientResponse res) = await call(
          c, 'GET', url(p),
          headers: <String, String>{'X-Firebase-ETag': 'true'});
      if (gcode != 200) {
        ledger.failed('http-$gcode');
        break;
      }
      final String etag = res.headers.value('etag')!;
      final (int code, _, _) = await call(c, 'PUT', url(p),
          body: (jsonDecode(t) as int) + 1,
          headers: <String, String>{'if-match': etag});
      out.opsTotal++;
      if (code == 200) {
        count(true);
        ledger.committed();
        break;
      }
      if (code != 412) {
        ledger.failed('http-$code');
        break;
      }
      count(false);
    }
  }
  c.close(force: true);
}

Future<void> transaction(Map<String, Object?> s, DriverResult out) async {
  // No transactions in REST: optimistic concurrency with ETag and if-match, retried on 412.
  final int clients = s['clients']! as int,
      inc = s['increments_per_client']! as int;
  final List<double> total = <double>[];
  int retries = 0, commits = 0;
  void count(bool committed) => committed ? commits++ : retries++;
  final TxLedger ledger = TxLedger();
  for (int r = 0; r < (s['runs']! as int); r++) {
    ledger.startRun();
    final String p = '${s['path']}/r$r';
    await call(HttpClient(), 'PUT', url(p), body: 0);
    final Stopwatch sw = Stopwatch()..start();
    await Future.wait(List<Future<void>>.generate(
        clients, (_) => restIncrements(p, inc, ledger, out, count)));
    total.add(elapsedMs(sw));
    final (_, String t, _) = await call(HttpClient(), 'GET', url(p));
    ledger.endRun(jsonDecode(t), attempted: clients * inc);
  }
  ledger.into(out);
  out.metric('total_ms', 'ms', total);
  out.extra['retries_per_commit'] = r3(retries / commits);
  out.extra['commits_per_s'] = r3(clients *
      inc /
      (total.reduce((double x, double y) => x + y) / total.length / 1000));
}
