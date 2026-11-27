// GC time inside each stage of stages_100k.dart, from a VM timeline of the same run:
//
//   DART_VM_OPTIONS=--timeline_streams=all,--timeline_recorder=file:/tmp/stages.trace.json \
//     ../build/stages_100k ../build/dataset_flat_100k_100000.json 7 /tmp/stages.windows.json
//   dart run bin/gc_by_stage.dart /tmp/stages.trace.json /tmp/stages.windows.json
//
// DART_VM_OPTIONS splits flags on commas, so one stream list cannot be given: `all` records the
// GC and Dart streams (and more; the recording adds some overhead to the stage times).
//
// Counted as GC: the stop-the-world operations of the isolate group on any thread
// (CollectNewGeneration, CollectOldGeneration, StartConcurrentMarking), and the GC work the main
// isolate's own thread does while it allocates (IncrementalMarkWithSizeBudget, Sweep). Concurrent
// marking and sweeping on helper threads is not counted (it does not stop the client). The main
// thread is the one that recorded the 'stages_100k main' instant. Overlapping spans are merged.
import 'dart:convert';
import 'dart:io';

const Set<String> _stopTheWorld = <String>{
  'CollectNewGeneration',
  'CollectOldGeneration',
  'StartConcurrentMarking',
};
const Set<String> _onMutator = <String>{
  'IncrementalMarkWithSizeBudget',
  'Sweep',
};

void main(List<String> args) {
  if (args.length != 2) {
    stderr.writeln('usage: gc_by_stage <trace.json> <windows.json>');
    exit(64);
  }
  final List<Map<String, Object?>> events = _events(
    File(args[0]).readAsStringSync(),
  );
  final Map<String, Object?> w =
      jsonDecode(File(args[1]).readAsStringSync()) as Map<String, Object?>;
  final int warmup = w['warmup']! as int;
  final Object? mainTid = events
      .where((Map<String, Object?> e) => e['name'] == 'stages_100k main')
      .map((Map<String, Object?> e) => e['tid'])
      .firstOrNull;
  if (mainTid == null) {
    stderr.writeln('no "stages_100k main" instant: record the Dart stream too');
    exit(1);
  }
  final List<List<int>> gc = _merge(_gcSpans(events, mainTid));
  final Map<String, List<double>> byStage = <String, List<double>>{};
  final Map<String, List<double>> stageMs = <String, List<double>>{};
  for (final Object? row in w['windows']! as List<Object?>) {
    final List<Object?> r = row! as List<Object?>;
    final String name = r[0]! as String;
    final int start = r[1]! as int, end = r[2]! as int;
    int inside = 0;
    for (final List<int> g in gc) {
      final int a = g[0] > start ? g[0] : start, b = g[1] < end ? g[1] : end;
      if (b > a) {
        inside += b - a;
      }
    }
    (byStage[name] ??= <double>[]).add(inside / 1000);
    (stageMs[name] ??= <double>[]).add((end - start) / 1000);
  }
  stdout.writeln(
    '${'stage'.padRight(60)} ${'stage ms'.padLeft(9)} ${'GC ms'.padLeft(7)}  (medians, '
    '${gc.length} GC spans in the trace)',
  );
  for (final String name in byStage.keys) {
    stdout.writeln(
      '${name.padRight(60)} ${_median(stageMs[name]!, warmup).padLeft(9)} '
      '${_median(byStage[name]!, warmup).padLeft(7)}',
    );
  }
}

String _median(List<double> all, int warmup) {
  final List<double> v = (all.length > warmup ? all.sublist(warmup) : all)
    ..sort();
  return v[v.length ~/ 2].toStringAsFixed(1);
}

/// The events of a Chrome trace file (an array, or an object with `traceEvents`). A file cut short
/// at the end is read up to its last complete event.
List<Map<String, Object?>> _events(String text) {
  Object? decoded;
  try {
    decoded = jsonDecode(text);
  } on FormatException {
    final int cut = text.lastIndexOf('},');
    decoded = jsonDecode('${text.substring(0, cut + 1)}]');
  }
  final Object? list = decoded is Map<String, Object?>
      ? decoded['traceEvents']
      : decoded;
  return <Map<String, Object?>>[
    for (final Object? e in list! as List<Object?>)
      if (e is Map<String, Object?>) e,
  ];
}

/// The outermost counted GC spans per thread, as [start, end] in microseconds.
List<List<int>> _gcSpans(List<Map<String, Object?>> events, Object mainTid) {
  final List<List<int>> spans = <List<int>>[];
  final Map<Object?, List<int>> open = <Object?, List<int>>{};
  for (final Map<String, Object?> e in events) {
    if (e['cat'] != 'GC') {
      continue;
    }
    final String name = e['name']! as String;
    final Object? tid = e['tid'];
    final bool counted =
        _stopTheWorld.contains(name) ||
        (tid == mainTid && _onMutator.contains(name));
    final int ts = (e['ts']! as num).toInt();
    switch (e['ph']) {
      case 'X':
        if (counted) {
          spans.add(<int>[ts, ts + (e['dur']! as num).toInt()]);
        }
      case 'B':
        // Depth over all GC spans of the thread, so a counted span nested in another is merged.
        final List<int> stack = open[tid] ??= <int>[];
        stack.add(counted ? ts : -1);
      case 'E':
        final List<int>? stack = open[tid];
        if (stack == null || stack.isEmpty) {
          continue;
        }
        final int start = stack.removeLast();
        if (start >= 0) {
          spans.add(<int>[start, ts]);
        }
    }
  }
  return spans;
}

List<List<int>> _merge(List<List<int>> spans) {
  spans.sort((List<int> a, List<int> b) => a[0].compareTo(b[0]));
  final List<List<int>> out = <List<int>>[];
  for (final List<int> s in spans) {
    if (out.isNotEmpty && s[0] <= out.last[1]) {
      if (s[1] > out.last[1]) {
        out.last[1] = s[1];
      }
    } else {
      out.add(<int>[s[0], s[1]]);
    }
  }
  return out;
}
