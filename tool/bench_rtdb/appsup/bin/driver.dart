// appsup firebase_dart (pub.dev, version in pubspec.yaml) driver: the same scenarios as
// js/driver.mjs, through StandaloneFirebaseDatabase (no app, no auth, no persistence) pointed at
// the emulator. Usage: dart run bin/driver.dart --scenario=NAME --scenarios=FILE
// --endpoint=HOST:PORT
import 'dart:async';
import 'dart:io';

import 'package:bench_rtdb/kit.dart';
import 'package:firebase_dart/standalone_database.dart';

late String url;
final Stopwatch clock = Stopwatch()..start();
double nowMs() => clock.elapsedMicroseconds / 1000;

FirebaseDatabase open() => StandaloneFirebaseDatabase(url);
Future<void> dispose(FirebaseDatabase db) =>
    (db as StandaloneFirebaseDatabase).delete();

Future<void> main(List<String> args) async {
  final DriverArgs a = DriverArgs(args);
  final Scenarios sc = Scenarios.load(a.scenariosFile);
  url = 'http://${a.endpoint}?ns=${a.project ?? sc.project}';
  final Map<String, Object?> s = sc.byName(a.scenario);
  final DriverResult out =
      DriverResult('appsup', 'firebase_dart 2.0.0-dev.14', a.scenario);
  try {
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
  } on Object catch (e, st) {
    out.status = 'error';
    out.error = '$e\n$st'.split('\n').take(4).join(' | ');
  }
  out.print_();
  exit(0);
}

/// One fresh client: open, wait for the handshake (`.info/connected` true), read [path] with
/// once().
class FreshRead {
  late FirebaseDatabase db;
  late DataSnapshot snap;
  late double t0, open_, connected, value;

  Future<void> run(String path) async {
    t0 = nowMs();
    db = open();
    open_ = nowMs() - t0;
    await db.reference().child('.info/connected').onValue.firstWhere(
          (Event e) => e.snapshot.value == true,
        );
    connected = nowMs() - t0;
    snap = await db.reference().child(path).once();
    value = nowMs() - t0;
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
    if (f.snap.value == null) out.correct = false;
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
  // fresh connection per run: appsup keeps listened data for a few seconds after once() and answers
  // a repeat read from memory (measured: 0.4 ms), so a warm-connection get would not read the
  // server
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
      'val2'
    ])
      k: <double>[],
  };
  for (int r = 0; r < warmup + runs; r++) {
    final FreshRead f = FreshRead();
    await f.run(path);
    final Object? j = f.snap.value;
    final double t2 = nowMs() - f.t0;
    final Object? j2 = f.snap.value;
    final double t3 = nowMs() - f.t0;
    if (j is! Map || j.isEmpty) out.correct = false;
    if (r >= warmup) {
      m['open']!.add(f.open_);
      m['conn']!.add(f.connected);
      m['read']!.add(f.value - f.connected);
      m['get']!.add(f.value);
      m['getVal']!.add(t2);
      m['val1']!.add(t2 - f.value);
      m['val2']!.add(t3 - t2);
      out.extra['leaves'] = (j as Map<Object?, Object?>).length;
      out.extra['second_val_identical'] = identical(j, j2);
    }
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
  out.metric('second_val_ms', 'ms', m['val2']!);
  final FirebaseDatabase db = open();
  await db.reference().child('bench/tiny').get();
  await db.reference().child(path).once();
  final List<double> rep = <double>[];
  for (int r = 0; r < runs; r++) {
    final double t0 = nowMs();
    await db.reference().child(path).once();
    rep.add(nowMs() - t0);
    out.opsTotal++;
  }
  out.metric('repeat_get_ms_served_from_memory', 'ms', rep);
}

/// One write of the scenario's op with index [i] under [root]; the orchestrator checks the final
/// state.
Future<void> writeOp(FirebaseDatabase db, String op, int i, String root) {
  final DatabaseReference r = db.reference().child(root);
  final Map<String, Object?> p = payload(i);
  return switch (op) {
    'set' => r.child('$i').set(p),
    'update' => r.update(
        <String, Object?>{'$i/i': i, '$i/name': p['name'], '$i/pad': p['pad']}),
    'update_spread' => r.child('$i').update(p),
    'update_same' => r.update(
        <String, Object?>{'x/i': i, 'x/name': p['name'], 'x/pad': p['pad']}),
    'push' => r.push().set(p),
    _ => throw ArgumentError('unknown write op $op'),
  };
}

Future<void> write(Map<String, Object?> s, DriverResult out) async {
  final int runs = s['runs']! as int, warmup = s['warmup']! as int;
  final String path = s['path']! as String, op = s['op']! as String;
  final FirebaseDatabase db = open();
  await db.reference().child('bench/tiny').get();
  Future<void> doOp(int i, String root) {
    out.opsTotal++;
    return writeOp(db, op, i, root);
  }

  for (int i = 0; i < warmup; i++) {
    await doOp(i, '$path/warm');
  }
  final List<double> ack = <double>[];
  for (int i = 0; i < (s['seq_ops']! as int); i++) {
    final double t0 = nowMs();
    await doOp(i, '$path/seq');
    ack.add(nowMs() - t0);
  }
  final int piped = s['pipelined_ops']! as int;
  final List<double> tput = <double>[];
  for (int r = 0; r < runs; r++) {
    final double t0 = nowMs();
    await Future.wait(
        <Future<void>>[for (int i = 0; i < piped; i++) doOp(i, '$path/p$r')]);
    tput.add(piped / ((nowMs() - t0) / 1000));
  }
  out.metric('seq_ack_ms', 'ms', ack);
  out.metric('pipelined_ops_per_s', 'ops/s', tput);
  out.extra['in_flight'] = piped;
}

Future<void> childEvents(Map<String, Object?> s, DriverResult out) async {
  final String path = s['path']! as String;
  final FirebaseDatabase la = open(), wb = open();
  await wb.reference().child('bench/tiny').get();
  final List<double> rate = <double>[], lat = <double>[];
  String prefix = 'w0_';
  int got = 0, initial = 0, total = 0;
  final Completer<void> initDone = Completer<void>();
  Completer<void> allDone = Completer<void>();
  final StreamSubscription<Event> sub =
      la.reference().child(path).onChildAdded.listen((Event e) {
    final double now = nowMs();
    final String key = e.snapshot.key!;
    if (!key.startsWith('w')) {
      if (++initial == 1000) initDone.complete();
      return;
    }
    if (!key.startsWith(prefix)) return;
    lat.add(now -
        ((e.snapshot.value as Map<Object?, Object?>)['ts']! as num).toDouble());
    if (++got == total && !allDone.isCompleted) allDone.complete();
  });
  await initDone.future;
  for (int r = 0; r < (s['runs']! as int); r++) {
    prefix = 'w${r}_';
    got = 0;
    total = s['writes']! as int;
    allDone = Completer<void>();
    final double t0 = nowMs();
    final List<Future<void>> writes = <Future<void>>[
      for (int i = 0; i < total; i++)
        wb
            .reference()
            .child(path)
            .child('$prefix$i')
            .set(<String, Object?>{'ts': nowMs(), ...payload(i)}),
    ];
    await Future.wait(writes);
    await allDone.future;
    rate.add(total / ((nowMs() - t0) / 1000));
    out.opsTotal += total;
  }
  await sub.cancel();
  out.metric('events_per_s', 'events/s', rate);
  out.metric('event_latency_ms', 'ms', lat);
  out.extra['note'] =
      'writer and listener are two connections in one process; all writes issued at once';
}

Future<void> query(Map<String, Object?> s, DriverResult out) async {
  final int runs = s['runs']! as int, warmup = s['warmup']! as int;
  final int limit = s['limit']! as int;
  final List<Object?>? want = s['expect_hashes'] as List<Object?>?;
  final FirebaseDatabase db = open();
  await db.reference().child('bench/tiny').get();
  final List<double> v = <double>[];
  for (int r = 0; r < warmup + runs; r++) {
    final double t0 = nowMs();
    final DataSnapshot snap = await db
        .reference()
        .child(s['path']! as String)
        .orderByChild(s['child']! as String)
        .limitToLast(limit + r)
        .once();
    final double t = nowMs() - t0;
    final Object? j = snap.value;
    if (j is! Map || j.length != limit + r) out.correct = false;
    if (r >= warmup) v.add(t);
    out.opsTotal++;
    out.checkData('query $r', j, want?[r]);
  }
  out.metric('query_ms', 'ms', v);
}

Future<void> transaction(Map<String, Object?> s, DriverResult out) async {
  final int clients = s['clients']! as int,
      inc = s['increments_per_client']! as int;
  final List<FirebaseDatabase> conns = <FirebaseDatabase>[
    for (int i = 0; i < clients; i++) open()
  ];
  final List<double> total = <double>[];
  int calls = 0, commits = 0;
  final TxLedger ledger = TxLedger();
  for (int r = 0; r < (s['runs']! as int); r++) {
    ledger.startRun();
    final String p = '${s['path']}/r$r';
    await conns[0].reference().child(p).set(0);
    for (final FirebaseDatabase c in conns) {
      await c.reference().child('bench/tiny').get();
    }
    final double t0 = nowMs();
    await Future.wait(<Future<void>>[
      for (final FirebaseDatabase c in conns)
        () async {
          for (int i = 0; i < inc; i++) {
            final TransactionResult res =
                await c.reference().child(p).runTransaction((MutableData m) {
              calls++;
              m.value = ((m.value as num?) ?? 0) + 1;
              return m;
            });
            if (res.committed) {
              commits++;
              ledger.committed();
            } else if (res.error != null) {
              // runTransaction returns the error instead of throwing (e.g. maxretries)
              ledger.failed(res.error!.code);
            } else {
              ledger.aborted();
            }
            out.opsTotal++;
          }
        }(),
    ]);
    total.add(nowMs() - t0);
    // a fresh connection reads the server's value, not a local cache
    final FirebaseDatabase chk = open();
    final Object? fin = await chk.reference().child(p).get();
    await dispose(chk);
    ledger.endRun(fin, attempted: clients * inc);
  }
  ledger.into(out);
  out.metric('total_ms', 'ms', total);
  out.extra['retries_per_commit'] = r3((calls - commits) / commits);
  out.extra['commits_per_s'] = r3(clients *
      inc /
      (total.reduce((double x, double y) => x + y) / total.length / 1000));
}
