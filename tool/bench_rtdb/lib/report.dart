// Aggregation of the per-repeat results into the summary of numbers.json, and RESULTS.md generated
// from it.
import 'dart:convert';

import 'package:bench_rtdb/kit.dart';

double _median(List<num> v) {
  final List<double> x = v.map((num e) => e.toDouble()).toList()..sort();
  if (x.isEmpty) return 0;
  return x.length.isOdd
      ? x[x.length ~/ 2]
      : (x[x.length ~/ 2 - 1] + x[x.length ~/ 2]) / 2;
}

double _min(List<num> v) =>
    v.reduce((num a, num b) => a < b ? a : b).toDouble();
double _max(List<num> v) =>
    v.reduce((num a, num b) => a > b ? a : b).toDouble();

/// One summary metric from the per-repeat metric maps [ms]: medians over the repeats of p50 (and
/// p90, p99, cv when the drivers reported them), the range of the per-run p50, and the minimum and
/// maximum of all values.
Map<String, Object?>? _aggregateMetric(List<Map<String, Object?>> ms) {
  List<num> col(String f) => <num>[
        for (final Map<String, Object?> x in ms)
          if (x[f] != null) x[f]! as num
      ];
  if (col('p50').isEmpty) return null;
  return <String, Object?>{
    'unit': ms.first['unit'],
    'p50': r3(_median(col('p50'))),
    'p50_min': r3(_min(col('p50'))),
    'p50_max': r3(_max(col('p50'))),
    if (col('p90').isNotEmpty) 'p90': r3(_median(col('p90'))),
    if (col('p99').isNotEmpty) 'p99': r3(_median(col('p99'))),
    'min': r3(_min(col('min'))),
    'max': r3(_max(col('max'))),
    'n': ms.first['n'],
    'cv': r3(_median(col('cv'))),
    'p50_per_repeat': col('p50'),
  };
}

Map<String, Object?> _aggregateMetrics(List<Map<String, Object?>> okc) {
  final Map<String, Object?> metrics = <String, Object?>{};
  for (final String m in (okc.first['metrics']! as Map<String, Object?>).keys) {
    final Map<String, Object?>? agg = _aggregateMetric(<Map<String, Object?>>[
      for (final Map<String, Object?> c in okc)
        if ((c['metrics']! as Map<String, Object?>)[m] != null)
          (c['metrics']! as Map<String, Object?>)[m]! as Map<String, Object?>
    ]);
    if (agg != null) metrics[m] = agg;
  }
  return metrics;
}

/// Fills the measured fields of summary [cell] from the successful results [okc] of all results
/// [cs].
void _aggregateOk(Map<String, Object?> cell, List<Map<String, Object?>> cs,
    List<Map<String, Object?>> okc) {
  List<num> each(String k) => <num>[
        for (final Map<String, Object?> c in okc)
          if (c[k] != null) c[k]! as num
      ];
  final int correct =
      okc.where((Map<String, Object?> c) => c['correct'] == true).length;
  cell['correct'] = correct == cs.length;
  cell['correct_runs'] = '$correct/${cs.length}';
  cell['ops_total'] = _median(each('ops_total')).round();
  cell['metrics'] = _aggregateMetrics(okc);
  final Map<String, Object?> proxy = <String, Object?>{};
  for (final String f in (okc.first['proxy']! as Map<String, Object?>).keys) {
    proxy[f] = _median(<num>[
      for (final Map<String, Object?> c in okc)
        (c['proxy']! as Map<String, Object?>)[f]! as num
    ]).round();
  }
  cell['proxy'] = proxy;
  cell['rss_peak_mb'] = r3(_median(each('rss_peak_mb')));
  cell['rss_peak_mb_max'] = r3(_max(each('rss_peak_mb')));
  if (each('rss_ps_peak_mb').isNotEmpty) {
    cell['rss_ps_peak_mb'] = r3(_median(each('rss_ps_peak_mb')));
  }
  cell['wall_s'] = r3(_median(each('wall_s')));
  cell['extra'] = okc.first['extra'];
  if ((okc.first['extra'] as Map<String, Object?>?)?['tx'] != null) {
    cell['tx_per_repeat'] = <Object?>[
      for (final Map<String, Object?> c in okc)
        (c['extra']! as Map<String, Object?>)['tx']
    ];
  }
  if (correct != cs.length) {
    cell['extra_per_repeat'] = <Object?>[
      for (final Map<String, Object?> c in cs) c['extra']
    ];
  }
}

/// One cell per (scenario, driver, rtt): the median over the repeats of the per-run p50 (and of
/// p90, p99, cv, wire counts, RSS), plus the minimum and maximum of the per-run p50 across the
/// repeats.
List<Map<String, Object?>> aggregate(List<List<Map<String, Object?>>> reps) {
  final Map<String, List<Map<String, Object?>>> by =
      <String, List<Map<String, Object?>>>{};
  for (final List<Map<String, Object?>> rep in reps) {
    for (final Map<String, Object?> r in rep) {
      (by['${r['scenario']}|${r['driver']}|${r['rtt_ms']}'] ??=
              <Map<String, Object?>>[])
          .add(r);
    }
  }
  final List<Map<String, Object?>> out = <Map<String, Object?>>[];
  for (final List<Map<String, Object?>> cs in by.values) {
    final Map<String, Object?> first = cs.first;
    final List<Map<String, Object?>> okc =
        cs.where((Map<String, Object?> c) => c['status'] == 'ok').toList();
    final Map<String, Object?> cell = <String, Object?>{
      'scenario': first['scenario'],
      'driver': first['driver'],
      'rtt_ms': first['rtt_ms'],
      'repeats': cs.length,
      'status': okc.length == cs.length
          ? 'ok'
          : (okc.isEmpty
              ? '${first['status']}'
              : 'ok in ${okc.length}/${cs.length}'),
      if (okc.isEmpty) 'error': first['error'],
      'order_position_per_repeat': <Object?>[
        for (final Map<String, Object?> c in cs) c['order_position']
      ],
    };
    if (okc.isNotEmpty) _aggregateOk(cell, cs, okc);
    cell['retried_after_emulator_reset'] = cs
        .where((Map<String, Object?> c) =>
            c['retried_after_emulator_reset'] == true)
        .length;
    out.add(cell);
  }
  return out;
}

// ---- Markdown ----

String f(Object? v, [int digits = 1]) {
  if (v == null) return '-';
  if (v is num)
    return v.abs() >= 100 ? v.toStringAsFixed(0) : v.toStringAsFixed(digits);
  return '$v';
}

/// Drivers that compete for "winner": every driver but the REST floor.
bool _competes(Map<String, Object?> c) => c['driver'] != 'rest';

/// The verdict line for metric [m] at [rtt]: a winner only when its range of per-run p50 across the
/// repeats overlaps no other driver's range.
String? verdict(List<Map<String, Object?>> cells, String m, int rtt) {
  final List<(String, Map<String, Object?>)> xs =
      <(String, Map<String, Object?>)>[
    for (final Map<String, Object?> c in cells)
      if (_competes(c) &&
          c['rtt_ms'] == rtt &&
          (c['metrics'] as Map<String, Object?>?)?[m] != null)
        (
          '${c['driver']}',
          (c['metrics']! as Map<String, Object?>)[m]! as Map<String, Object?>
        )
  ];
  if (xs.length < 2) return null;
  final bool lowerBetter = xs.first.$2['unit'] == 'ms';
  num p50(Map<String, Object?> x) => x['p50']! as num;
  xs.sort(
      ((String, Map<String, Object?>) a, (String, Map<String, Object?>) b) =>
          lowerBetter
              ? p50(a.$2).compareTo(p50(b.$2))
              : p50(b.$2).compareTo(p50(a.$2)));
  final (String best, Map<String, Object?> bm) = xs.first;
  final List<String> overlap = <String>[
    for (final (String d, Map<String, Object?> x) in xs.skip(1))
      if ((x['p50_min']! as num) <= (bm['p50_max']! as num) &&
          (bm['p50_min']! as num) <= (x['p50_max']! as num))
        d
  ];
  return overlap.isEmpty
      ? 'rtt $rtt: winner $best (its p50 range overlaps no other driver\'s)'
      : 'rtt $rtt: no winner (p50 range of $best overlaps ${overlap.join(', ')})';
}

void _writeEnvironment(StringBuffer b, Map<String, Object?> h) {
  b.writeln('## Environment\n');
  b.writeln('| Key | Value |\n|---|---|');
  for (final String k in <String>[
    'machine_model',
    'cpu',
    'cores',
    'ram_gb',
    'os',
    'power',
    'low_power_mode',
    'thermal',
    'dart',
    'dart_mode',
    'node',
    'java',
    'firebase_tools',
    'database_emulator_jar',
    'js_sdk',
    'appsup_firebase_dart',
    'git_commit',
    'git_dirty',
    'ours_b',
    'warm_iterations',
    'project',
    'schema_version',
  ]) {
    if (h[k] == null) continue;
    b.writeln('| $k | ${('${h[k]}').replaceAll('|', '/')} |');
  }
  b.writeln('| emulator ports | ${h['emulator_ports']} |');
  final Map<String, Object?> sha = h['dataset_sha256']! as Map<String, Object?>;
  b.writeln(
      '| dataset sha256 | ${sha.entries.map((MapEntry<String, Object?> e) => '${e.key} '
          '${('${e.value}').substring(0, 12)}').join(', ')} |');
  final List<Object?> orders =
      (h['driver_order_per_repeat'] as List<Object?>?) ?? <Object?>[];
  for (int i = 0; i < orders.length; i++) {
    b.writeln(
        '| driver order, repeat ${i + 1} | ${(orders[i]! as List<Object?>).join(', ')} |');
  }
  b.writeln();
  final Map<String, Object?> cf =
      h['compile_failures']! as Map<String, Object?>;
  if (cf.isNotEmpty) {
    b.writeln('## Drivers that did not build\n');
    cf.forEach((String k, Object? v) => b.writeln('`$k`:\n\n```\n$v\n```\n'));
  }
}

void _writeIntro(StringBuffer b, Map<String, Object?> h) {
  final Object? n = h['repeats'];
  b.writeln('# Realtime Database benchmark baseline (${h['date']})\n');
  b.writeln(
      'Generated by `tool/bench_rtdb.sh`; the same data is in `numbers.json`. All numbers are '
      'measured on '
      'the local emulator through a counting proxy: client-side cost and wire counts are '
      'meaningful, '
      'server-side and network behaviour is not (see the last section). The whole suite ran $n '
      'times, each '
      'from a fresh emulator process; a cell shows the median over the repeats of the per-run p50, '
      'with the '
      'minimum and maximum of the p50 across repeats. One machine, one day.\n');
  b.writeln(
      'Method: the order of the drivers in each cell is rotated by one every second repeat and '
      'reversed '
      'on odd repeats (table below), so no driver always runs first after a heavy cell. p90 and '
      'p99 are shown '
      'only for runs of at least $minPercentileN values; below that, min, median, max and n. A '
      '"winner" is '
      'named only when the p50 ranges across repeats do not overlap (the REST floor does not '
      'compete). Peak '
      'RSS is the process maximum each driver reports itself (Dart `ProcessInfo.maxRss`, Node '
      '`process.resourceUsage().maxRSS`); the `ps` column samples every 100 ms as a cross-check; '
      '"over '
      'baseline" subtracts the driver\'s `baseline` cell (runtime and library loaded, no client). '
      '"correct" counts runs whose reads matched the dataset hash (snapshot, connect, query), '
      'whose server '
      'state after the timed region matched the expected writes (write cells), or whose '
      'transaction ledger '
      'matched.\n');
}

void _writeMetricTables(StringBuffer b, List<Map<String, Object?>> cells) {
  final Set<String> metricNames = <String>{
    for (final Map<String, Object?> c in cells)
      ...((c['metrics'] as Map<String, Object?>?) ?? <String, Object?>{}).keys
  };
  final List<int> rtts = <int>{
    for (final Map<String, Object?> c in cells) c['rtt_ms']! as int
  }.toList();
  for (final String m in metricNames) {
    b.writeln('**$m**\n');
    b.writeln(
        '| driver | rtt ms | p50 (median of repeats) | p50 min | p50 max | min | max | p90 | p99 | '
        'n per run | cv | correct |\n|---|---|---|---|---|---|---|---|---|---|---|---|');
    for (final Map<String, Object?> c in cells) {
      final Map<String, Object?>? mm =
          (c['metrics'] as Map<String, Object?>?)?[m] as Map<String, Object?>?;
      if (mm == null) continue;
      b.writeln(
          '| ${c['driver']} | ${c['rtt_ms']} | ${f(mm['p50'], 2)} | ${f(mm['p50_min'], 2)} | '
          '${f(mm['p50_max'], 2)} | ${f(mm['min'], 2)} | ${f(mm['max'], 2)} | ${f(mm['p90'], 2)} | '
          '${f(mm['p99'], 2)} | ${mm['n']} | ${f(mm['cv'], 2)} | ${c['correct_runs']} |');
    }
    b.writeln();
    for (final int rtt in rtts) {
      final String? v = verdict(cells, m, rtt);
      if (v != null) b.writeln('- $v');
    }
    b.writeln();
  }
}

void _writeWireTable(StringBuffer b, List<Map<String, Object?>> cells,
    Map<String, double> baseline) {
  b.writeln(
      '**Wire (counting proxy, whole process lifetime incl. connect and warm-up; per op = / '
      'ops_total; '
      'medians over the repeats) and memory**\n');
  b.writeln(
      '| driver | rtt ms | status | ops | conns | HTTP req/op | c2s msg/op | s2c msg/op | s2c '
      'frames/op | '
      'c2s KB/op | s2c KB/op | peak RSS MB (median, max) | ps peak MB | over baseline MB | wall s '
      '|\n'
      '|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|');
  for (final Map<String, Object?> c in cells) {
    final Map<String, Object?> p =
        (c['proxy'] as Map<String, Object?>?) ?? <String, Object?>{};
    final int ops = (c['ops_total'] as int?) ?? 0;
    String per(String k, [double div = 1]) =>
        ops == 0 || p[k] == null ? '-' : f((p[k]! as int) / ops / div, 2);
    final String err =
        ('${c['error']}').replaceAll('|', '/').replaceAll('\n', ' ');
    final String shortErr = err.substring(0, err.length.clamp(0, 140));
    final String status =
        '${c['status']}${c['status'] == 'ok' ? '' : ' ($shortErr)'}';
    final double? base = baseline['${c['driver']}'];
    final Object? rss = c['rss_peak_mb'];
    final String over =
        base == null || rss == null ? '-' : f((rss as num) - base);
    b.writeln(
        '| ${c['driver']} | ${c['rtt_ms']} | $status | $ops | ${p['connections'] ?? '-'} | '
        '${per('http_requests')} | ${per('c2s_ws_messages')} | ${per('s2c_ws_messages')} | '
        '${per('s2c_ws_frames')} | ${per('c2s_bytes', 1024)} | ${per('s2c_bytes', 1024)} | '
        '${f(rss)}, ${f(c['rss_peak_mb_max'])} | ${f(c['rss_ps_peak_mb'])} | $over | '
        '${c['wall_s']} |');
  }
  b.writeln();
}

void _writeTransactions(
    StringBuffer b, List<Map<String, Object?>> cells, Map<String, Object?> s) {
  b.writeln(
      '**Transaction outcomes (every repeat; counted over its ${s['runs']} runs of ${s['clients']} '
      'clients x ${s['increments_per_client']} increments; correct = final server value equals '
      'committed '
      'count in every run)**\n');
  b.writeln(
      '| driver | rtt ms | repeat | attempted | committed | failed (by code) | aborted | final '
      'values per '
      'run | expected (committed) per run | correct |\n|---|---|---|---|---|---|---|---|---|---|');
  for (final Map<String, Object?> c in cells) {
    final List<Object?> reps =
        (c['tx_per_repeat'] as List<Object?>?) ?? <Object?>[];
    for (int i = 0; i < reps.length; i++) {
      final Map<String, Object?> t = reps[i]! as Map<String, Object?>;
      final List<Map<String, Object?>> rr =
          (t['runs']! as List<Object?>).cast<Map<String, Object?>>();
      final bool ok = rr.every(
          (Map<String, Object?> x) => x['final_equals_committed'] == true);
      b.writeln(
          '| ${c['driver']} | ${c['rtt_ms']} | ${i + 1} | ${t['attempted']} | ${t['committed']} | '
          '${jsonEncode(t['failed'])} | ${t['aborted']} | '
          '${rr.map((Map<String, Object?> x) => x['final_value']).join(', ')} | '
          '${rr.map((Map<String, Object?> x) => x['expected_final_value']).join(', ')} | '
          '${ok ? 'yes' : 'NO'} |');
    }
  }
  b.writeln();
}

void _writeScenario(StringBuffer b, String sn, List<Map<String, Object?>> rs,
    Scenarios sc, Map<String, Object?> h, Map<String, double> baseline) {
  final List<Map<String, Object?>> cells =
      rs.where((Map<String, Object?> r) => r['scenario'] == sn).toList();
  final Map<String, Object?> s = sc.byName(sn);
  b.writeln('## $sn\n');
  b.writeln(
      'Kind `${s['kind']}`${s['op'] != null ? ', op `${s['op']}`' : ''}, ${s['runs']} runs after '
      '${s['warmup']} warm-up, in each of ${h['repeats']} '
      'repeats.${s['note'] != null ? ' ${s['note']}.' : ''}\n');
  _writeMetricTables(b, cells);
  _writeWireTable(b, cells, baseline);
  final List<String> extras = <String>[
    for (final Map<String, Object?> c in cells)
      if ((c['extra'] as Map<String, Object?>?)?.isNotEmpty ?? false)
        '${c['driver']}@${c['rtt_ms']}: '
            '${jsonEncode(c['correct'] == false ? c['extra_per_repeat'] : c['extra'])}'
  ];
  if (extras.isNotEmpty) b.writeln('Extra: ${extras.join('; ')}\n');
  if (s['kind'] == 'transaction') _writeTransactions(b, cells, s);
}

void _writeRoundTrips(
    StringBuffer b, List<Map<String, Object?>> rs, List<String> order) {
  b.writeln('## Round trips per operation (derived from the delay proxy)\n');
  b.writeln(
      '(p50 at rtt 50 ms minus p50 at rtt 0) / 50 ms: the number of network round trips on the '
      'critical '
      'path of one operation. A TCP handshake is not delayed by the proxy, so the connect scenario '
      'counts the '
      'HTTP upgrade and protocol handshake only.\n');
  b.writeln(
      '| scenario | metric | driver | p50 @0 | p50 @50 | round trips |\n|---|---|---|---|---|---|');
  for (final String sn in order) {
    for (final Map<String, Object?> c50 in rs.where(
        (Map<String, Object?> r) => r['scenario'] == sn && r['rtt_ms'] == 50)) {
      final Map<String, Object?> c0 = rs.firstWhere(
          (Map<String, Object?> r) =>
              r['scenario'] == sn &&
              r['rtt_ms'] == 0 &&
              r['driver'] == c50['driver'],
          orElse: () => <String, Object?>{});
      for (final String m
          in ((c50['metrics'] as Map<String, Object?>?) ?? <String, Object?>{})
              .keys) {
        final Map<String, Object?>? a = (c0['metrics']
            as Map<String, Object?>?)?[m] as Map<String, Object?>?;
        final Map<String, Object?> z = (c50['metrics']!
            as Map<String, Object?>)[m]! as Map<String, Object?>;
        if (a == null || z['unit'] != 'ms') continue;
        b.writeln(
            '| $sn | $m | ${c50['driver']} | ${f(a['p50'], 2)} | ${f(z['p50'], 2)} | '
            '${f(((z['p50']! as num) - (a['p50']! as num)) / 50, 1)} |');
      }
    }
  }
}

const String _limits = '''

## What the emulator cannot show

- **Ack latency.** The emulator acknowledges a write after a loopback round trip (about 0.05 ms) and with no
  replication; production acks take tens to hundreds of milliseconds, replicated across a region. The delay proxy
  shows only how many round trips an operation needs, not what they cost.
- **Reconnect timing.** Not measured here: backoff, detection of a dead link, re-listen and replay time depend on
  the real network and on server-side connection handling (and on the `s` host redirect message), none of which exist
  on the emulator.
- **TLS.** All connections are plain `ws://` and `http://` on loopback: no handshake, certificate, or encryption
  cost, and no HTTP/2 or load-balancer behaviour.
- **Server query and rules cost.** Rules are open (`.read`/`.write` true), so rule evaluation costs nothing; the
  emulator executes queries in a single Java process with an in-memory index declared in `rules.json`, so
  `orderByChild`/`limitToLast` timings say nothing about the production index, its limits, or `orderByChild`
  without an index (which production reports as a client-side-filter warning).
- **Scale and quotas.** One tenant, no throttling (about 1,000 writes per second sustained in production), no
  connection cap, no 16 MB write limit enforcement, no multi-region behaviour.
- **Shared machine.** The emulator (JVM), the proxy, and the driver run on one machine, so CPU contention is part
  of every number; the proxy runs in the orchestrator process (the `ps` sampler in an isolate of its own).
- **Persistence.** Disk persistence scenarios (startup from cache, write-path cost) are not part of this baseline.
''';

/// RESULTS.md from numbers.json [doc]; [sc] gives each scenario's settings.
String renderMarkdown(Map<String, Object?> doc, Scenarios sc) {
  final Map<String, Object?> h = doc['header']! as Map<String, Object?>;
  final List<Map<String, Object?>> rs =
      (doc['summary']! as List<Object?>).cast<Map<String, Object?>>();
  final StringBuffer b = StringBuffer();
  _writeIntro(b, h);
  _writeEnvironment(b, h);
  final Map<String, double> baseline = <String, double>{
    for (final Map<String, Object?> c in rs)
      if (c['scenario'] == 'baseline' && c['rss_peak_mb'] != null)
        '${c['driver']}': (c['rss_peak_mb']! as num).toDouble()
  };
  final List<String> order = <String>[];
  for (final Map<String, Object?> r in rs) {
    if (!order.contains(r['scenario'])) order.add('${r['scenario']}');
  }
  for (final String sn in order) {
    _writeScenario(b, sn, rs, sc, h, baseline);
  }
  _writeRoundTrips(b, rs, order);
  b.write(_limits);
  return b.toString();
}
