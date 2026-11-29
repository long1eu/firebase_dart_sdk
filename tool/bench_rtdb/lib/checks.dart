// Correctness data for the orchestrator: the hashes a driver compares its reads with, and the
// server state a write cell must leave behind. Everything here runs outside the drivers' timed
// regions.
import 'dart:convert';

import 'package:bench_rtdb/kit.dart';

/// Hashes ([canonicalHash]) of the seeded datasets and of the expected answers of the query
/// scenarios.
class Expectations {
  /// Dataset name to the hash of its whole value.
  final Map<String, String> datasetHash = <String, String>{};

  /// Query scenario name to one hash per run (run r asks for `limit + r` children).
  final Map<String, List<String>> queryHashes = <String, List<String>>{};

  /// Computes the hashes of dataset [name] (JSON text [json]) and of every query scenario of [sc]
  /// on it, once.
  void addDataset(Scenarios sc, String name, String json) {
    if (datasetHash.containsKey(name)) return;
    final Map<String, Object?> data = jsonDecode(json) as Map<String, Object?>;
    datasetHash[name] = canonicalHash(data);
    for (final Map<String, Object?> s in sc.all) {
      final List<Object?> ds = (s['datasets'] as List<Object?>?) ?? <Object?>[];
      if (s['kind'] != 'query' || !ds.contains(name)) continue;
      queryHashes['${s['name']}'] = _queryHashes(
        data,
        s['child']! as String,
        s['limit']! as int,
        (s['warmup']! as int) + (s['runs']! as int),
      );
    }
  }

  /// Adds `expect_hash` or `expect_hashes` to the per-cell copy [cell] of a scenario.
  void annotate(Map<String, Object?> cell) {
    final String kind = '${cell['kind']}';
    final List<Object?> ds =
        (cell['datasets'] as List<Object?>?) ?? <Object?>[];
    if ((kind == 'snapshot' || kind == 'cold_connect') && ds.isNotEmpty) {
      cell['expect_hash'] = datasetHash[ds.first];
    } else if (kind == 'query') {
      cell['expect_hashes'] = queryHashes['${cell['name']}'];
    }
  }
}

/// orderByChild([child]).limitToLast(n): children ordered by the child's value, ties by key; the
/// last n.
List<String> _queryHashes(
    Map<String, Object?> data, String child, int limit, int count) {
  final List<MapEntry<String, Object?>> e = data.entries.toList()
    ..sort((MapEntry<String, Object?> a, MapEntry<String, Object?> b) {
      final num x = (a.value! as Map<String, Object?>)[child]! as num;
      final num y = (b.value! as Map<String, Object?>)[child]! as num;
      final int c = x.compareTo(y);
      return c != 0 ? c : a.key.compareTo(b.key);
    });
  return <String>[
    for (int r = 0; r < count; r++)
      canonicalHash(
          Map<String, Object?>.fromEntries(e.sublist(e.length - (limit + r)))),
  ];
}

/// The value a write scenario [s] leaves at its path: blocks `warm`, `seq` and `p<r>`, each holding
/// `payload(i)` under key `i`, or for `update_same` only the last payload under `x`.
Map<String, Object?> expectedWriteState(Map<String, Object?> s) {
  final String op = s['op']! as String;
  Map<String, Object?> block(int n) => op == 'update_same'
      ? <String, Object?>{'x': payload(n - 1)}
      : <String, Object?>{for (int i = 0; i < n; i++) '$i': payload(i)};
  final int warmup = s['warmup']! as int, seq = s['seq_ops']! as int;
  final int piped = s['pipelined_ops']! as int, runs = s['runs']! as int;
  return <String, Object?>{
    if (warmup > 0) 'warm': block(warmup),
    if (seq > 0) 'seq': block(seq),
    if (piped > 0)
      for (int r = 0; r < runs; r++) 'p$r': block(piped),
  };
}

/// Compares the server value [actual] at a write cell's path with [expectedWriteState]; null when
/// equal, otherwise what differs. Push keys are generated, so pushed children are keyed by their
/// `i` first.
String? checkWriteState(Map<String, Object?> s, Object? actual) {
  Object? got = actual;
  if (s['op'] == 'push' && actual is Map) {
    final Map<String, Object?> byI = <String, Object?>{};
    for (final MapEntry<Object?, Object?> blk in actual.entries) {
      final Map<Object?, Object?> children =
          blk.value! as Map<Object?, Object?>;
      final Map<String, Object?> m = <String, Object?>{
        for (final Object? v in children.values)
          '${(v! as Map<Object?, Object?>)['i']}': v,
      };
      if (m.length != children.length) {
        return 'push block ${blk.key}: ${children.length} children but ${m.length} distinct i';
      }
      byI['${blk.key}'] = m;
    }
    got = byI;
  }
  final String want = canonicalHash(expectedWriteState(s));
  final String have = canonicalHash(got);
  return want == have ? null : 'server state $have, expected $want';
}
