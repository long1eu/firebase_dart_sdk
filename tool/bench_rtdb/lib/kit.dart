// Shared by the Dart programs: statistics, the dataset generator and loader, the scenario file and
// the one-JSON-line result every driver prints.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

/// Fewest values for which p90 and p99 are reported; with fewer, p99 is the maximum or next to it.
const int minPercentileN = 20;

/// p50 (linear interpolation), min, max, n and the coefficient of variation of [values]; p90 and
/// p99 too when there are at least [minPercentileN] values.
Map<String, Object?> stats(List<num> values) {
  if (values.isEmpty) return <String, Object?>{'n': 0};
  final List<double> v = values.map((num e) => e.toDouble()).toList()..sort();
  double q(double p) {
    final double pos = (v.length - 1) * p;
    final int lo = pos.floor(), hi = pos.ceil();
    return v[lo] + (v[hi] - v[lo]) * (pos - lo);
  }

  final double mean = v.reduce((double a, double b) => a + b) / v.length;
  final double varSum =
      v.fold(0.0, (double a, double b) => a + (b - mean) * (b - mean));
  final double sd = v.length > 1 ? math.sqrt(varSum / (v.length - 1)) : 0;
  return <String, Object?>{
    'n': v.length,
    'p50': r3(q(0.5)),
    if (v.length >= minPercentileN) 'p90': r3(q(0.9)),
    if (v.length >= minPercentileN) 'p99': r3(q(0.99)),
    'min': r3(v.first),
    'max': r3(v.last),
    'mean': r3(mean),
    'cv': mean == 0 ? 0 : r3(sd / mean),
  };
}

double r3(double x) => (x * 1000).round() / 1000;

/// The 100-byte-ish write payload, built identically by every driver from the operation index.
Map<String, Object?> payload(int i) => <String, Object?>{
      'i': i,
      'name': 'item-$i',
      'pad': ''.padRight(70, 'x'),
    };

/// Deterministic generator (xorshift32); not `dart:math` Random, whose sequence is not specified.
class Rng {
  Rng(int seed) : _s = seed == 0 ? 1 : seed & 0xffffffff;
  int _s;
  int next() {
    _s ^= (_s << 13) & 0xffffffff;
    _s ^= _s >> 17;
    _s ^= (_s << 5) & 0xffffffff;
    return _s & 0xffffffff;
  }
}

/// JSON text of a dataset described in scenarios.json.
String generateDataset(Map<String, Object?> d) {
  final String gen = d['generator']! as String;
  final int n = d['n']! as int;
  if (gen == 'tiny')
    return jsonEncode(<String, Object?>{'v': ''.padRight(90, 't')});
  final Rng r = Rng(d['seed']! as int);
  const String alpha = 'abcdefghijklmnopqrstuvwxyz';
  String word(int len) => String.fromCharCodes(
      List<int>.generate(len, (_) => alpha.codeUnitAt(r.next() % 26)));
  final Map<String, Object?> out = <String, Object?>{};
  for (int i = 0; i < n; i++) {
    out['k${i.toString().padLeft(7, '0')}'] = <String, Object?>{
      'name': word(20),
      'i': i,
      'score': (r.next() % 1000000) / 1000.0,
      'active': r.next() % 2 == 0,
      'meta': <String, Object?>{'a': r.next() % 100, 'b': word(5)},
      'tag': word(8),
    };
  }
  return jsonEncode(out);
}

/// FNV-1a (32 bit) over a canonical text of [value]: maps with keys sorted by code unit, lists as
/// maps with index keys, integral numbers without a fraction, other numbers in their shortest form.
/// Returns `fnv1a32:<hex>:<length of the canonical text>`. js/driver.mjs has the same function, so
/// a value read by any driver can be compared with the dataset without keeping a second copy of it
/// in memory.
String canonicalHash(Object? value) {
  final _Fnv h = _Fnv();
  _canon(value, h);
  return 'fnv1a32:${h.h.toRadixString(16).padLeft(8, '0')}:${h.n}';
}

class _Fnv {
  int h = 0x811c9dc5, n = 0;
  void add(String s) {
    for (int i = 0; i < s.length; i++) {
      h = ((h ^ s.codeUnitAt(i)) * 0x01000193) & 0xffffffff;
    }
    n += s.length;
  }
}

String _canonNumber(num v) {
  if (v is int) return '$v';
  if (v.isFinite && v == v.truncateToDouble() && v.abs() < 9007199254740992) {
    return '${v.toInt()}';
  }
  return '$v';
}

void _canon(Object? v, _Fnv h) {
  if (v == null) {
    h.add('n');
  } else if (v is bool) {
    h.add(v ? 't' : 'f');
  } else if (v is num) {
    h.add('d${_canonNumber(v)};');
  } else if (v is String) {
    h
      ..add('s${v.length}:')
      ..add(v);
  } else if (v is List) {
    _canonMap(
        <String, Object?>{for (int i = 0; i < v.length; i++) '$i': v[i]}, h);
  } else if (v is Map) {
    _canonMap(<String, Object?>{
      for (final MapEntry<Object?, Object?> e in v.entries) '${e.key}': e.value
    }, h);
  } else {
    throw ArgumentError('canonicalHash cannot hash ${v.runtimeType}');
  }
}

void _canonMap(Map<String, Object?> m, _Fnv h) {
  h.add('{');
  for (final String k in m.keys.toList()..sort()) {
    h
      ..add('s${k.length}:')
      ..add(k);
    _canon(m[k], h);
  }
  h.add('}');
}

class Scenarios {
  Scenarios(this.json);
  final Map<String, Object?> json;
  String get project => json['project']! as String;
  Map<String, Object?> dataset(String name) =>
      (json['datasets']! as Map<String, Object?>)[name]!
          as Map<String, Object?>;
  List<Map<String, Object?>> get all =>
      ((json['scenarios']! as List<Object?>).cast<Map<String, Object?>>());
  Map<String, Object?> byName(String name) =>
      all.firstWhere((Map<String, Object?> s) => s['name'] == name);
  static Scenarios load(String path) => Scenarios(
      jsonDecode(File(path).readAsStringSync()) as Map<String, Object?>);
}

/// Command line of every driver: --scenario=NAME --scenarios=FILE --endpoint=HOST:PORT
/// [--project=ID].
class DriverArgs {
  DriverArgs(List<String> args) {
    for (final String a in args) {
      final int eq = a.indexOf('=');
      if (a.startsWith('--') && eq > 0)
        _m[a.substring(2, eq)] = a.substring(eq + 1);
    }
  }
  final Map<String, String> _m = <String, String>{};
  String get scenario =>
      _m['scenario'] ?? (throw ArgumentError('--scenario is required'));
  String get endpoint =>
      _m['endpoint'] ??
      (throw ArgumentError('--endpoint=host:port is required'));
  String get host => endpoint.split(':').first;
  int get port => int.parse(endpoint.split(':').last);
  String get scenariosFile =>
      _m['scenarios'] ?? (throw ArgumentError('--scenarios is required'));
  String? get project => _m['project'];
}

/// Collects the metrics of one run of one scenario and prints the result line.
class DriverResult {
  DriverResult(this.driver, this.version, this.scenario);
  final String driver, version, scenario;
  final Map<String, Map<String, Object?>> metrics =
      <String, Map<String, Object?>>{};
  final Map<String, Object?> extra = <String, Object?>{};
  int opsTotal = 0;
  bool correct = true;
  String status = 'ok';
  String? error;

  void metric(String name, String unit, List<num> values) {
    metrics[name] = <String, Object?>{
      'unit': unit,
      ...stats(values),
      'values': values.length <= 50
          ? values.map((num e) => r3(e.toDouble())).toList()
          : null,
    };
  }

  /// Compares [value] with [want] (a [canonicalHash] the orchestrator computed from the dataset).
  /// Call it outside every timer. A null [want] means the scenario has nothing to compare.
  void checkData(String label, Object? value, Object? want) {
    if (want == null) return;
    extra['data_checked'] = ((extra['data_checked'] as int?) ?? 0) + 1;
    final String got = canonicalHash(value);
    if (got != want) {
      correct = false;
      extra['data_mismatch'] ??= '$label: got $got, want $want';
    }
  }

  void print_() {
    // ignore: avoid_print
    print(jsonEncode(<String, Object?>{
      'driver': driver,
      'version': version,
      'scenario': scenario,
      'status': status,
      if (error != null) 'error': error,
      'ops_total': opsTotal,
      'correct': correct,
      'metrics': metrics,
      'extra': extra,
      'rss_end_mb': r3(ProcessInfo.currentRss / 1048576),
      // ru_maxrss of this process, in bytes from dart:io
      'rss_max_mb': r3(ProcessInfo.maxRss / 1048576),
    }));
  }
}

/// Outcome of every transaction of a transaction scenario, per run: how many committed, how many
/// were aborted by the updater, how many failed (by error code), and the counter's value on the
/// server at the end. A run is correct only when that final value equals the number of committed
/// transactions.
class TxLedger {
  final List<Map<String, Object?>> runs = <Map<String, Object?>>[];
  int _committed = 0, _aborted = 0;
  Map<String, int> _failed = <String, int>{};

  void startRun() {
    _committed = 0;
    _aborted = 0;
    _failed = <String, int>{};
  }

  void committed() => _committed++;
  void aborted() => _aborted++;
  void failed(String code) => _failed[code] = (_failed[code] ?? 0) + 1;

  /// [finalValue] is read from the server after the run; [initial] is the value the run started
  /// from.
  void endRun(Object? finalValue, {int initial = 0, int attempted = 0}) {
    runs.add(<String, Object?>{
      'attempted': attempted,
      'committed': _committed,
      'aborted': _aborted,
      'failed': _failed,
      'failed_total': _failed.values.fold<int>(0, (int a, int b) => a + b),
      'final_value': finalValue,
      'expected_final_value': initial + _committed,
      'final_equals_committed': finalValue == initial + _committed,
    });
  }

  /// Stores the ledger in `out.extra['tx']` and sets `out.correct`.
  void into(DriverResult out) {
    int sum(String k) =>
        runs.fold(0, (int a, Map<String, Object?> r) => a + (r[k]! as int));
    final Map<String, int> failed = <String, int>{};
    for (final Map<String, Object?> r in runs) {
      (r['failed']! as Map<String, int>)
          .forEach((String k, int v) => failed[k] = (failed[k] ?? 0) + v);
    }
    out.extra['tx'] = <String, Object?>{
      'attempted': sum('attempted'),
      'committed': sum('committed'),
      'aborted': sum('aborted'),
      'failed': failed,
      'runs': runs,
    };
    out.correct = runs
        .every((Map<String, Object?> r) => r['final_equals_committed'] == true);
  }
}
