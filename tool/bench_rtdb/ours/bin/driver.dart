// Our pure-Dart Realtime Database client (package:firebase_database_dart, path dependency). Same
// command line and one-JSON-line output as the other drivers (see lib/kit.dart); the operations,
// metrics and checks mirror js/driver.mjs, the SDK-shaped reference.
//
//   dart run bin/driver.dart --scenario=NAME --scenarios=FILE --endpoint=HOST:PORT
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:bench_rtdb/kit.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_database_dart/firebase_database_dart.dart';

/// performance.now() of the JS driver: milliseconds since the program started.
final Stopwatch clock = Stopwatch()..start();
double now() => clock.elapsedMicroseconds / 1000;
double ms(double t0) => now() - t0;

late String endpoint;
late String project;
int appN = 0;

/// A fresh app with a unique name, so a fresh connection. The namespace is [project] (`?ns=`), as
/// the JS driver's databaseURL; without it the client would use `<projectId>-default-rtdb`.
FirebaseDatabase open() {
  final FirebaseApp app = FirebaseApp.withOptions(
    FirebaseOptions(
      apiKey: 'demo-key',
      appId: '1:1234567890:dart:bench',
      projectId: project,
      databaseURL: 'http://$endpoint?ns=$project',
    ),
    name: 'b${appN++}',
  );
  final Uri address = Uri.parse('http://$endpoint');
  return FirebaseDatabase.emulator(app, host: address.host, port: address.port);
}

/// deleteApp of the JS driver: closes the connection and frees the app.
Future<void> dispose(FirebaseDatabase db) async {
  await db.close();
  await db.app.delete();
}

Future<void> main(List<String> args) async {
  final DriverArgs a = DriverArgs(args);
  final Scenarios sc = Scenarios.load(a.scenariosFile);
  project = a.project ?? sc.project;
  endpoint = a.endpoint;
  final Map<String, Object?> s = sc.byName(a.scenario);
  final DriverResult out = DriverResult(
    'ours',
    'firebase_database_dart 0.0.1 (path) / Dart ${Platform.version.split(' ').first}',
    a.scenario,
  );
  out.extra['transport'] = 'dart:io WebSocket (firebase_database_dart)';
  try {
    await run(s, out);
  } on Object catch (e, st) {
    out.status = 'error';
    out.error = '$e\n$st'.split('\n').take(4).join(' | ');
  }
  out.print_();
  exit(0);
}

Future<void> run(Map<String, Object?> s, DriverResult out) async {
  switch (s['kind']) {
    case 'baseline':
      // runtime started, no client opened: the RSS floor of this driver
      break;
    case 'cold_connect':
      await coldConnect(s, out);
    case 'snapshot':
      await snapshot(s, out);
    case 'write':
      await write(s, out);
    case 'child_events':
      await childEvents(s, out);
    case 'query':
      await query(s, out);
    case 'transaction':
      await transaction(s, out);
    default:
      out.status = 'skipped';
      out.error = 'unknown kind ${s['kind']}';
  }
}

/// One fresh client: open, wait for the handshake (`.info/connected` true), read [path].
class FreshRead {
  late FirebaseDatabase db;
  late DataSnapshot snap;
  late double t0, open_, connected, value;

  Future<void> run(String path) async {
    t0 = now();
    db = open();
    open_ = ms(t0);
    await db.onConnected.firstWhere((bool c) => c);
    connected = ms(t0);
    snap = await db.ref(path).get();
    value = ms(t0);
  }
}

Future<void> coldConnect(Map<String, Object?> s, DriverResult out) async {
  final int runs = s['runs']! as int, warmup = s['warmup']! as int;
  final List<double> total = <double>[], opened = <double>[];
  final List<double> conn = <double>[], read = <double>[];
  for (int r = 0; r < warmup + runs; r++) {
    final FreshRead f = FreshRead();
    await f.run(s['path']! as String);
    if (r == 0) out.extra['first_run_ms'] = r3(f.value);
    if (r >= warmup) {
      total.add(f.value);
      opened.add(f.open_);
      conn.add(f.connected);
      read.add(f.value - f.connected);
    }
    if (!f.snap.exists) out.correct = false;
    out.opsTotal++;
    out.checkData('connect $r', f.snap.value, s['expect_hash']);
    await dispose(f.db);
  }
  out.metric('connect_to_first_value_ms', 'ms', total);
  out.metric('open_ms', 'ms', opened);
  out.metric('connected_ms', 'ms', conn);
  out.metric('read_after_connect_ms', 'ms', read);
}

Future<void> snapshot(Map<String, Object?> s, DriverResult out) async {
  // fresh connection per run (the cache of an SDK that keeps data must not answer), then repeat
  // gets on one connection (with no listener, get() asks the server every time)
  final int runs = s['runs']! as int, warmup = s['warmup']! as int;
  final String path = s['path']! as String;
  final Map<String, List<double>> m = <String, List<double>>{
    for (final String k in <String>[
      'open',
      'conn',
      'read',
      'get',
      'getVal',
      'val1',
      'val1NoGc',
      'val2',
    ])
      k: <double>[],
  };
  out.extra['first_val_runs_with_gc'] = 0;
  for (int r = 0; r < warmup + runs; r++) {
    final FreshRead f = FreshRead();
    await f.run(path);
    // Cleared by any collection, new or old space, that runs while the value is built.
    final WeakReference<Object> gcProbe = WeakReference<Object>(Object());
    final Object? j = f.snap.value;
    final double t2 = ms(f.t0);
    final bool gcInVal1 = gcProbe.target == null;
    final Object? j2 =
        f.snap.value; // built once per node and kept (children_node.dart)
    final double t3 = ms(f.t0);
    if (r >= warmup) {
      m['open']!.add(f.open_);
      m['conn']!.add(f.connected);
      m['read']!.add(f.value - f.connected);
      m['get']!.add(f.value);
      m['getVal']!.add(t2);
      m['val1']!.add(t2 - f.value);
      if (gcInVal1) {
        out.extra['first_val_runs_with_gc'] =
            (out.extra['first_val_runs_with_gc']! as int) + 1;
      } else {
        m['val1NoGc']!.add(t2 - f.value);
      }
      m['val2']!.add(t3 - t2);
      out.extra['leaves'] = f.snap.childrenCount;
      out.extra['second_val_identical'] = identical(j, j2);
    }
    if (f.snap.childrenCount < 1 || j is! Map) out.correct = false;
    out.checkData('fresh read $r', j, s['expect_hash']);
    out.opsTotal++;
    await dispose(f.db);
  }
  out.metric('fresh_connection_open_ms', 'ms', m['open']!);
  out.metric('fresh_connection_connected_ms', 'ms', m['conn']!);
  out.metric('fresh_connection_read_ms', 'ms', m['read']!);
  out.metric('fresh_connection_get_ms', 'ms', m['get']!);
  out.metric('fresh_connection_get_plus_val_ms', 'ms', m['getVal']!);
  out.metric('first_val_ms', 'ms', m['val1']!);
  if (m['val1NoGc']!.isNotEmpty) {
    out.metric('first_val_no_gc_ms', 'ms', m['val1NoGc']!);
  }
  out.metric('second_val_ms', 'ms', m['val2']!);
  final FirebaseDatabase db = open();
  await db.ref('bench/tiny').get();
  final List<double> g = <double>[];
  DataSnapshot? last;
  for (int r = 0; r < warmup + runs; r++) {
    final double t0 = now();
    last = await db.ref(path).get();
    if (r >= warmup) g.add(ms(t0));
    out.opsTotal++;
  }
  out.metric('get_ms_warm_connection', 'ms', g);
  out.checkData('last warm read', last?.value, s['expect_hash']);
}

/// One write of the scenario's op with index [i] under [root]; the orchestrator checks the final
/// state.
Future<void> writeOp(FirebaseDatabase db, String op, int i, String root) {
  final Map<String, Object?> p = payload(i);
  return switch (op) {
    'set' => db.ref('$root/$i').set(p),
    'update' => db.ref(root).update(<String, Object?>{
      '$i/i': i,
      '$i/name': p['name'],
      '$i/pad': p['pad'],
    }),
    'update_spread' => db.ref('$root/$i').update(p),
    'update_same' => db.ref(root).update(<String, Object?>{
      'x/i': i,
      'x/name': p['name'],
      'x/pad': p['pad'],
    }),
    'push' => db.ref(root).push().set(p),
    _ => throw ArgumentError('unknown write op $op'),
  };
}

Future<void> write(Map<String, Object?> s, DriverResult out) async {
  final int runs = s['runs']! as int, warmup = s['warmup']! as int;
  final String path = s['path']! as String, op = s['op']! as String;
  final int seqOps = s['seq_ops']! as int,
      pipelined = s['pipelined_ops']! as int;
  final FirebaseDatabase db = open();
  await db.ref('bench/tiny').get();
  Future<void> doOp(int i, String root) {
    out.opsTotal++;
    return writeOp(db, op, i, root);
  }

  for (int i = 0; i < warmup; i++) {
    await doOp(i, '$path/warm');
  }
  final List<double> ack = <double>[];
  for (int i = 0; i < seqOps; i++) {
    final double t0 = now();
    await doOp(i, '$path/seq');
    ack.add(ms(t0));
  }
  final List<double> tput = <double>[];
  for (int r = 0; r < runs; r++) {
    final double t0 = now();
    await Future.wait(
      List<Future<void>>.generate(pipelined, (int i) => doOp(i, '$path/p$r')),
    );
    tput.add(pipelined / (ms(t0) / 1000));
  }
  out.metric('seq_ack_ms', 'ms', ack);
  out.metric('pipelined_ops_per_s', 'ops/s', tput);
  out.extra['in_flight'] = pipelined;
}

Future<void> childEvents(Map<String, Object?> s, DriverResult out) async {
  final int writes = s['writes']! as int, runs = s['runs']! as int;
  final String path = s['path']! as String;
  final FirebaseDatabase a = open(), b = open();
  final List<double> rate = <double>[], lat = <double>[];
  await b.ref('bench/tiny').get();
  String prefixRun = 'w0';
  int got = 0, total = 0, initial = 0;
  final Completer<void> initDone = Completer<void>();
  Completer<void> allDone = Completer<void>();
  final StreamSubscription<DatabaseEvent> sub = a.ref(path).onChildAdded.listen(
    (DatabaseEvent e) {
      final double t = now();
      final String key = e.snapshot.key!;
      if (!key.startsWith('w')) {
        if (++initial == 1000) initDone.complete();
        return;
      }
      if (!key.startsWith(prefixRun)) return;
      final Map<Object?, Object?> val =
          e.snapshot.value! as Map<Object?, Object?>;
      lat.add(t - (val['ts']! as num));
      if (++got == total) allDone.complete();
    },
  );
  await initDone.future;
  for (int r = 0; r < runs; r++) {
    prefixRun = 'w${r}_';
    got = 0;
    total = writes;
    allDone = Completer<void>();
    final double t0 = now();
    final List<Future<void>> pending = <Future<void>>[];
    for (int i = 0; i < total; i++) {
      pending.add(
        b.ref('$path/$prefixRun$i').set(<String, Object?>{
          'ts': now(),
          ...payload(i),
        }),
      );
    }
    await Future.wait(pending);
    await allDone.future;
    rate.add(total / (ms(t0) / 1000));
    out.opsTotal += total;
  }
  await sub.cancel();
  out.metric('events_per_s', 'events/s', rate);
  out.metric('event_latency_ms', 'ms', lat);
  out.extra['note'] =
      'writer and listener are two connections in one process; all writes issued at once';
}

Future<void> query(Map<String, Object?> s, DriverResult out) async {
  // rules.json indexes score under bench/flat_100k, so the server runs the ordered get
  final int runs = s['runs']! as int, warmup = s['warmup']! as int;
  final String child = s['child']! as String;
  final int limit = s['limit']! as int;
  final List<Object?>? want = s['expect_hashes'] as List<Object?>?;
  final FirebaseDatabase db = open();
  await db.ref('bench/tiny').get();
  final List<double> v = <double>[];
  for (int r = 0; r < warmup + runs; r++) {
    final double t0 = now();
    final DataSnapshot snap = await db
        .ref(s['path']! as String)
        .orderByChild(child)
        .limitToLast(limit + r)
        .get();
    final double t = ms(t0);
    if (snap.childrenCount != limit + r) out.correct = false;
    if (r >= warmup) v.add(t);
    out.opsTotal++;
    out.checkData('query $r', snap.value, want?[r]);
  }
  out.metric('query_ms', 'ms', v);
}

Future<void> transaction(Map<String, Object?> s, DriverResult out) async {
  final int clients = s['clients']! as int,
      inc = s['increments_per_client']! as int;
  final List<FirebaseDatabase> conns = List<FirebaseDatabase>.generate(
    clients,
    (_) => open(),
  );
  final List<double> total = <double>[];
  int calls = 0, commits = 0;
  final TxLedger ledger = TxLedger();
  for (int r = 0; r < (s['runs']! as int); r++) {
    ledger.startRun();
    final String p = '${s['path']}/r$r';
    await conns[0].ref(p).set(0);
    for (final FirebaseDatabase c in conns) {
      await c.ref('bench/tiny').get();
    }
    final double t0 = now();
    await Future.wait(
      conns.map((FirebaseDatabase c) async {
        for (int i = 0; i < inc; i++) {
          try {
            final TransactionResult res = await c.ref(p).runTransaction((
              Object? cur,
            ) {
              calls++;
              return Transaction.success(((cur as num?) ?? 0) + 1);
            });
            if (res.committed) {
              commits++;
              ledger.committed();
            } else {
              ledger.aborted();
            }
          } on FirebaseDatabaseException catch (e) {
            ledger.failed(e.code);
          } on Object catch (e) {
            ledger.failed('$e');
          }
          out.opsTotal++;
        }
      }),
    );
    total.add(ms(t0));
    final DataSnapshot fin = await conns[0].ref(p).get();
    ledger.endRun(fin.value, attempted: clients * inc);
  }
  ledger.into(out);
  out.metric('total_ms', 'ms', total);
  out.extra['retries_per_commit'] = r3(
    (calls - commits) / math.max(commits, 1),
  );
  out.extra['commits_per_s'] = r3(
    clients *
        inc /
        (total.reduce((double x, double y) => x + y) / total.length / 1000),
  );
}
