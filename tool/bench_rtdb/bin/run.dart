// Orchestrator: seeds the emulator, runs every driver on every scenario through a counting proxy
// (one fresh driver process per cell; peak RSS reported by the driver, ps samples as a
// cross-check), checks the server state after write cells, and writes numbers.json and RESULTS.md.
//
//   dart run bin/run.dart --emulator-port=9410 --out=results/2026-11-22
//        [--drivers=rest,js,appsup,ours,ours_b] [--scenarios=name,name] [--rtt-override=0] [--quick] [--repeats=5] [--warm-iterations=200]
//        [--ours-b=PATH --ours-b-commit=REV]
// --ours-b (or BENCH_OURS_B) is a second build of the ours driver, run as driver `ours_b`;
// tool/bench_rtdb.sh builds it from the checkout in OURS_B_TREE. Normally started by
// tool/bench_rtdb.sh, which also starts and stops the emulator.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bench_rtdb/checks.dart';
import 'package:bench_rtdb/kit.dart';
import 'package:bench_rtdb/proxy.dart';
import 'package:bench_rtdb/report.dart';
import 'package:bench_rtdb/rss_sampler.dart';

late String here; // tool/bench_rtdb
late int emuPort;
late Scenarios sc;
const Duration cellTimeout = Duration(seconds: 150);

/// Version of the numbers.json layout. 2: rss_peak_mb is the driver's own process maximum (was the
/// larger of it and the ps samples), rss_ps_peak_mb added, p90/p99 absent below 20 values,
/// order_position per result.
const int schemaVersion = 2;
final Expectations expect = Expectations();

Future<String> sh(String cmd, List<String> args, {String? dir}) async {
  try {
    final ProcessResult r = await Process.run(cmd, args, workingDirectory: dir);
    return '${r.stdout}${r.stderr}'.trim();
  } on Object catch (e) {
    return 'n/a ($e)';
  }
}

Future<void> rest(String method, String path, [String? body]) async {
  // 503 while the emulator restarts a crashed namespace: retry for at most 40 s
  for (int attempt = 0;; attempt++) {
    try {
      await rest1(method, path, body);
      return;
    } on StateError catch (e) {
      if (!'$e'.contains('503') || attempt >= 40) rethrow;
      await Future<void>.delayed(const Duration(seconds: 1));
    }
  }
}

Future<void> rest1(String method, String path, [String? body]) async {
  final HttpClient c = HttpClient();
  final HttpClientRequest r = await c.openUrl(
      method,
      Uri.parse(
          'http://127.0.0.1:$emuPort/$path.json?ns=${sc.project}&print=silent'));
  if (body != null) {
    final List<int> b = utf8.encode(body);
    r.headers.contentLength = b.length;
    r.add(b);
  }
  final HttpClientResponse res = await r.close();
  await res.drain<void>();
  c.close(force: true);
  if (res.statusCode >= 300)
    throw StateError('$method $path -> ${res.statusCode}');
}

/// Re-applies rules.json (a crashed namespace comes back with default rules); the emulator takes
/// the admin token `owner`.
Future<void> putRules() async {
  final HttpClient c = HttpClient();
  for (int attempt = 0; attempt < 40; attempt++) {
    final HttpClientRequest r = await c.putUrl(Uri.parse(
        'http://127.0.0.1:$emuPort/.settings/rules.json?ns=${sc.project}'));
    r.headers.set('Authorization', 'Bearer owner');
    r.write(File('$here/rules.json').readAsStringSync());
    final HttpClientResponse res = await r.close();
    await res.drain<void>();
    if (res.statusCode == 200) break;
    await Future<void>.delayed(const Duration(seconds: 1));
  }
  c.close(force: true);
}

final Map<String, String> datasetSha = <String, String>{};

Future<void> seed(String name) async {
  final Map<String, Object?> d = sc.dataset(name);
  final String json = generateDataset(d);
  final File f = File('$here/build/dataset_${name}_${d['n']}.json')
    ..createSync(recursive: true);
  f.writeAsStringSync(json);
  datasetSha[name] =
      (await sh('shasum', <String>['-a', '256', f.path])).split(' ').first;
  expect.addDataset(sc, name, json);
  await rest('PUT', d['path']! as String, json);
}

class Driver {
  Driver(this.name, this.command, this.args, this.dir);
  final String name;
  final String command;
  final List<String> args;
  final String? dir;
}

/// GET of [path] straight from the emulator (not through the proxy), decoded.
Future<Object?> restGet(String path) async {
  final HttpClient c = HttpClient();
  try {
    final HttpClientRequest q = await c.getUrl(
        Uri.parse('http://127.0.0.1:$emuPort/$path.json?ns=${sc.project}'));
    final HttpClientResponse res = await q.close();
    final String body = await utf8.decodeStream(res);
    if (res.statusCode != 200)
      throw StateError('GET $path -> ${res.statusCode}');
    return jsonDecode(body);
  } finally {
    c.close(force: true);
  }
}

Map<String, Object?> parseResult(Driver d, Map<String, Object?> s, String out,
    String err, int code, bool timedOut) {
  final String? line = const LineSplitter()
      .convert(out)
      .where((String l) => l.startsWith('{'))
      .lastOrNull;
  if (line != null) return jsonDecode(line) as Map<String, Object?>;
  return <String, Object?>{
    'driver': d.name,
    'scenario': s['name'],
    'status': timedOut ? 'timeout' : 'error',
    'error':
        'exit $code, no result line. stderr: ${err.split('\n').take(6).join(' | ')}',
  };
}

Future<Map<String, Object?>> runCell(
    Driver d, Map<String, Object?> s, int rtt, String scenariosFile) async {
  final CountingProxy proxy = await CountingProxy.start('127.0.0.1', emuPort,
      rtt: Duration(milliseconds: rtt));
  final Stopwatch wall = Stopwatch()..start();
  final Process p = await Process.start(
    d.command,
    <String>[
      ...d.args,
      '--scenario=${s['name']}',
      '--scenarios=$scenariosFile',
      '--endpoint=127.0.0.1:${proxy.port}'
    ],
    workingDirectory: d.dir,
  );
  final StringBuffer outBuf = StringBuffer(), errBuf = StringBuffer();
  final Future<void> o = p.stdout.transform(utf8.decoder).forEach(outBuf.write);
  final Future<void> e = p.stderr.transform(utf8.decoder).forEach(errBuf.write);
  final RssSampler sampler = await RssSampler.start(p.pid);
  bool timedOut = false;
  final int code = await p.exitCode.timeout(cellTimeout, onTimeout: () {
    timedOut = true;
    p.kill(ProcessSignal.sigkill);
    return -9;
  });
  final double psKb = await sampler.stop();
  await Future.wait(<Future<void>>[o, e])
      .timeout(const Duration(seconds: 5), onTimeout: () => <void>[]);
  final Map<String, Object?> counts = proxy.takeCounters();
  await proxy.close();
  final Map<String, Object?> res =
      parseResult(d, s, outBuf.toString(), errBuf.toString(), code, timedOut);
  res['driver'] = d.name;
  res['rtt_ms'] = rtt;
  res['wall_s'] = r3(wall.elapsedMilliseconds / 1000);
  // the process maximum the driver reports itself (ru_maxrss); ps samples every 100 ms as a
  // cross-check
  final num? own = res['rss_max_mb'] as num?;
  res['rss_ps_peak_mb'] = r3(psKb / 1024);
  res['rss_peak_mb'] = own ?? r3(psKb / 1024);
  res['rss_peak_source'] = own != null ? 'driver ru_maxrss' : 'ps samples';
  res['proxy'] = counts;
  return res;
}

Map<String, String> parseOptions(List<String> args) => <String, String>{
      for (final String a in args)
        if (a.startsWith('--'))
          a.substring(2).split('=').first:
              a.contains('=') ? a.substring(a.indexOf('=') + 1) : 'true',
    };

/// rest, js, appsup, ours, and ours_b when a second build of the ours driver is given.
List<Driver> allDrivers(Map<String, String> o) {
  final String? b = o['ours-b'] ?? Platform.environment['BENCH_OURS_B'];
  if (b != null && !File(b).existsSync()) {
    stderr.writeln(
        'ours_b executable $b does not exist; build it with tool/bench_rtdb/build_ours_b.sh');
    exit(64);
  }
  return <Driver>[
    Driver('rest', '$here/build/driver_rest', <String>[], null),
    Driver('js', 'node', <String>['driver.mjs'], '$here/js'),
    Driver('appsup', '$here/build/driver_appsup', <String>[], null),
    Driver('ours', '$here/build/driver_ours', <String>[], null),
    if (b != null) Driver('ours_b', b, <String>[], null),
  ];
}

/// Dart drivers run ahead of time compiled; ours_b arrives prebuilt.
Future<void> compileDrivers(Set<String> wantDrivers) async {
  for (final String n in <String>['rest', 'appsup', 'ours']) {
    if (!wantDrivers.contains(n)) continue;
    final bool own = n != 'rest';
    final String dir = own ? '$here/$n' : here;
    final String src = own ? 'bin/driver.dart' : 'bin/driver_$n.dart';
    final String r = await sh(
        'dart', <String>['compile', 'exe', src, '-o', '$here/build/driver_$n'],
        dir: dir);
    if (!File('$here/build/driver_$n').existsSync()) {
      stderr.writeln('compile of $n failed:\n$r');
      wantDrivers.remove(n);
      compileFailures[n] = r
          .split('\n')
          .where((String l) => l.trim().isNotEmpty)
          .take(12)
          .join('\n');
    }
  }
}

/// The order of the drivers in every cell of repeat [rep]: rotated by one every second repeat,
/// reversed on odd repeats. Two drivers run A,B / B,A / B,A / A,B / A,B; of four, each pair swaps
/// order every repeat.
List<Driver> driverOrder(List<Driver> active, int rep) {
  final int k = (rep ~/ 2) % active.length;
  final List<Driver> rot = <Driver>[...active.skip(k), ...active.take(k)];
  return rep.isOdd ? rot.reversed.toList() : rot;
}

/// --warm-iterations=N sets the warm-up of the scenarios marked `warm_variant`.
void applyWarmIterations(Map<String, String> o) {
  final String? n = o['warm-iterations'];
  if (n == null) return;
  for (final Map<String, Object?> s in sc.all) {
    if (s['warm_variant'] == true) s['warmup'] = int.parse(n);
  }
}

Future<void> main(List<String> args) async {
  final Map<String, String> o = parseOptions(args);
  here = File.fromUri(Platform.script).parent.parent.path;
  emuPort = int.parse(o['emulator-port'] ?? '9410');
  sc = Scenarios.load('$here/scenarios.json');
  applyWarmIterations(o);
  final String date = DateTime.now().toIso8601String().substring(0, 10);
  final Directory outDir = Directory(o['out'] ?? '$here/results/$date')
    ..createSync(recursive: true);
  final List<Driver> all = allDrivers(o);
  final Set<String> wantDrivers =
      (o['drivers'] ?? all.map((Driver d) => d.name).join(','))
          .split(',')
          .toSet();
  final Set<String> unknown =
      wantDrivers.difference(all.map((Driver d) => d.name).toSet());
  if (unknown.isNotEmpty) {
    stderr.writeln(
        'unknown drivers $unknown (ours_b needs --ours-b=PATH or BENCH_OURS_B)');
    exit(64);
  }
  final Set<String>? wantScenarios = o['scenarios']?.split(',').toSet();
  await compileDrivers(wantDrivers);
  final List<Driver> active =
      all.where((Driver d) => wantDrivers.contains(d.name)).toList();

  final int repeats = int.parse(o['repeats'] ?? '5');
  final List<List<Map<String, Object?>>> perRepeat =
      <List<Map<String, Object?>>>[];
  final List<List<String>> orders = <List<String>>[];
  // Built before the suite, so a header that cannot be read fails in the first minute.
  final Map<String, Object?> header = await buildHeader(date);
  final File partial = File('${outDir.path}/partial_per_repeat.json');
  for (int rep = 0; rep < repeats; rep++) {
    stdout.writeln('=== repeat ${rep + 1} of $repeats ===');
    // every repeat starts from a fresh emulator process (empty namespace, cold JVM)
    if (rep > 0) await restartEmulator();
    cellNo = 0;
    seeded.clear();
    final List<Driver> order = driverOrder(active, rep);
    orders.add(order.map((Driver d) => d.name).toList());
    perRepeat
        .add(await runSuite(order, wantScenarios, o, o['quick'] == 'true'));
    // Each finished repeat is kept on disk, so a later failure does not lose the run.
    partial.writeAsStringSync(jsonEncode(<String, Object?>{
      'header': header,
      'driver_order_per_repeat': orders,
      'per_repeat': perRepeat,
    }));
  }

  header['schema_version'] = schemaVersion;
  header['dataset_sha256'] = datasetSha;
  header['compile_failures'] = compileFailures;
  header['emulator_data_resets'] = reseeds;
  header['repeats'] = repeats;
  header['driver_order_per_repeat'] = orders;
  header['warm_iterations'] = o['warm-iterations'] ?? 'scenarios.json';
  if (active.any((Driver d) => d.name == 'ours_b')) {
    header['ours_b'] = <String, Object?>{
      // Relative to the harness, so a result file carries no local path.
      'executable': _relativeToHarness(
          all.firstWhere((Driver d) => d.name == 'ours_b').command),
      'commit': o['ours-b-commit'] ??
          Platform.environment['BENCH_OURS_B_COMMIT'] ??
          'unknown',
    };
  }
  final Map<String, Object?> doc = <String, Object?>{
    'header': header,
    'summary': aggregate(perRepeat),
    'per_repeat': perRepeat
  };
  File('${outDir.path}/numbers.json')
      .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(doc));
  File('${outDir.path}/RESULTS.md').writeAsStringSync(renderMarkdown(doc, sc));
  if (partial.existsSync()) partial.deleteSync();
  stdout.writeln('wrote ${outDir.path}/numbers.json and RESULTS.md');
  exit(0);
}

Future<void> restartEmulator() async {
  await sh('$here/stop_emulator.sh', <String>['$emuPort']);
  final String r = await sh('$here/start_emulator.sh', <String>['$emuPort']);
  stdout.writeln(r.split('\n').last);
}

Future<void> seedAll(bool quick) async {
  // Seed the read-only datasets once; warm the emulator JVM.
  stdout.writeln('seeding...');
  await rest('DELETE', '');
  await putRules();
  for (final String ds in <String>[
    'tiny',
    'flat_1k',
    'flat_10k',
    'flat_100k'
  ]) {
    if (quick && ds == 'flat_100k') continue;
    await seed(ds);
    seeded.add(ds);
  }
  for (int i = 0; i < 200; i++) {
    await rest('PUT', 'bench/warm/$i', '{"a":$i}');
  }
}

Future<List<Map<String, Object?>>> runSuite(List<Driver> order,
    Set<String>? wantScenarios, Map<String, String> o, bool quick) async {
  await seedAll(quick);
  final List<Map<String, Object?>> results = <Map<String, Object?>>[];
  for (final Map<String, Object?> s in sc.all) {
    if (wantScenarios != null && !wantScenarios.contains(s['name'])) continue;
    if (quick && '${s['name']}'.endsWith('100k')) continue;
    final List<int> rtts = o.containsKey('rtt-override')
        ? <int>[int.parse(o['rtt-override']!)]
        : (s['rtts'] as List<Object?>?)?.cast<int>() ?? <int>[0];
    for (final int rtt in rtts) {
      for (int i = 0; i < order.length; i++) {
        final Map<String, Object?> r = await runOneCell(s, rtt, order[i]);
        r['order_position'] = i;
        results.add(r);
      }
    }
  }
  return results;
}

/// A per-cell copy of scenario [s]: a path of its own for writing scenarios (deleting big subtrees
/// crashed the emulator's namespace once, see the report), a fresh feed for child events, and the
/// expected hashes.
Future<Map<String, Object?>> prepareCell(Map<String, Object?> s) async {
  final Map<String, Object?> cell = <String, Object?>{...s};
  final String kind = '${s['kind']}';
  if (kind == 'write' || kind == 'transaction')
    cell['path'] = '${s['path']}/c${cellNo++}';
  if (kind == 'child_events') {
    final String p = 'bench/feed_c${cellNo++}';
    cell['path'] = p;
    await rest('PUT', p, generateDataset(sc.dataset('feed')));
  }
  expect.annotate(cell);
  File('$here/build/cell_scenarios.json')
      .writeAsStringSync(jsonEncode(<String, Object?>{
    ...sc.json,
    'scenarios': <Object?>[cell]
  }));
  return cell;
}

/// After a write cell, outside every timer: the server state at the cell's path must equal the
/// writes made.
Future<void> verifyWrites(
    Map<String, Object?> cell, Map<String, Object?> r) async {
  if (cell['kind'] != 'write' || r['status'] != 'ok') return;
  String? bad;
  try {
    bad = checkWriteState(cell, await restGet('${cell['path']}'));
  } on Object catch (e) {
    bad = 'could not read the server state: $e';
  }
  r['server_state_checked'] = true;
  if (bad != null) {
    r['correct'] = false;
    final Map<String, Object?> extra =
        (r['extra'] as Map<String, Object?>?) ?? <String, Object?>{};
    r['extra'] = extra..['server_state'] = bad;
  }
}

Future<Map<String, Object?>> runOneCell(
    Map<String, Object?> s, int rtt, Driver d) async {
  final String file = '$here/build/cell_scenarios.json';
  await ensureSeeded();
  Map<String, Object?> cell = await prepareCell(s);
  stdout.write('${s['name']} rtt=$rtt ${d.name} ... ');
  Map<String, Object?> r = await runCell(d, cell, rtt, file);
  if (await ensureSeeded()) {
    // the emulator crashed a namespace during this cell (its data is gone): the cell is not valid,
    // run it again
    stdout.write('emulator reset during cell, retrying ... ');
    cell = await prepareCell(s);
    r = await runCell(d, cell, rtt, file);
    r['retried_after_emulator_reset'] = true;
    if (await ensureSeeded()) r['status'] = 'emulator_crash';
  }
  await verifyWrites(cell, r);
  stdout.writeln(
      '${r['status']}${r['correct'] == false ? ' NOT CORRECT' : ''} (${r['wall_s']}s)');
  return r;
}

final Map<String, String> compileFailures = <String, String>{};
int cellNo = 0;
int reseeds = 0;
final List<String> seeded = <String>[];

/// The emulator forgets its data when a namespace crashes and restarts; re-seed when that happened.
Future<bool> ensureSeeded() async {
  final HttpClient c = HttpClient();
  try {
    final HttpClientRequest q = await c.getUrl(Uri.parse(
        'http://127.0.0.1:$emuPort/bench/tiny.json?ns=${sc.project}&shallow=true'));
    final HttpClientResponse res = await q.close();
    final String body = await utf8.decodeStream(res);
    if (res.statusCode == 200 && body != 'null') return false;
  } on Object {
    // fall through to the re-seed
  } finally {
    c.close(force: true);
  }
  reseeds++;
  stdout.writeln('emulator lost its data; re-seeding (#$reseeds)');
  await putRules();
  for (final String ds in seeded) {
    await seed(ds);
  }
  return true;
}

Future<Map<String, Object?>> buildHeader(String date) async {
  final String repo = Directory(here).parent.parent.path;
  return <String, Object?>{
    'date': date,
    ...Platform.isLinux ? await _linuxMachine() : await _macMachine(),
    'dart': Platform.version.split(' (').first,
    'dart_mode': 'AOT (dart compile exe) for the Dart drivers',
    'node': await sh('node', <String>['--version']),
    'firebase_tools': await sh(_cli(), <String>['--version']),
    'database_emulator_jar': (await sh('ls', <String>[
      '${Platform.environment['HOME']}/.cache/firebase/emulators'
    ]))
        .split('\n')
        .where((String l) => l.contains('database'))
        .join(','),
    'js_sdk': _jsVersions(),
    'appsup_firebase_dart': _appsupVersion(),
    'java': (await sh('java', <String>['-version'])).split('\n').first,
    'git_commit':
        await sh('git', <String>['rev-parse', '--short', 'HEAD'], dir: repo),
    'git_dirty': (await sh(
            'git',
            <String>[
              'status',
              '--short',
              '--',
              'tool/bench_rtdb',
              'tool/bench_rtdb.sh'
            ],
            dir: repo))
        .isNotEmpty,
    'emulator_ports': <String, int>{
      'database': emuPort,
      'hub': emuPort + 100,
      'logging': emuPort + 200
    },
    'project': sc.project,
    'proxy':
        'every cell goes through the counting proxy (rtt 0 = no added delay)',
  };
}

Future<Map<String, Object?>> _macMachine() async => <String, Object?>{
      'machine_model': await sh('sysctl', <String>['-n', 'hw.model']),
      'cpu': await sh('sysctl', <String>['-n', 'machdep.cpu.brand_string']),
      'cores': await sh('sysctl', <String>['-n', 'hw.ncpu']),
      'ram_gb':
          int.parse(await sh('sysctl', <String>['-n', 'hw.memsize'])) ~/
              (1 << 30),
      'os': 'macOS ${await sh('sw_vers', <String>['-productVersion'])}',
      'thermal': (await sh('pmset', <String>['-g', 'therm']))
          .split('\n')
          .take(3)
          .join(' / '),
      'power': (await sh('pmset', <String>['-g', 'batt'])).split('\n').first,
      // Low Power Mode about halves every number; runs in different modes are not comparable.
      'low_power_mode': RegExp(r'lowpowermode\s+(\d)')
              .firstMatch(await sh('pmset', <String>['-g']))
              ?.group(1) ??
          'unknown',
    };

/// The same fields on Linux; a container reports its own cores and memory limit where it has them.
Future<Map<String, Object?>> _linuxMachine() async {
  String field(String file, String key) {
    try {
      for (final String line in File(file).readAsLinesSync()) {
        if (line.startsWith(key)) {
          final String value = line.substring(line.indexOf(RegExp('[:=]')) + 1);
          return value.trim().replaceAll('"', '');
        }
      }
    } on FileSystemException {
      return 'n/a';
    }
    return 'n/a';
  }

  final String memKb = field('/proc/meminfo', 'MemTotal').split(' ').first;
  return <String, Object?>{
    'machine_model': await sh('systemd-detect-virt', <String>[]),
    'cpu': field('/proc/cpuinfo', 'model name'),
    'cores': await sh('nproc', <String>[]),
    'ram_gb': (int.tryParse(memKb) ?? 0) ~/ (1 << 20),
    'os': '${field('/etc/os-release', 'PRETTY_NAME')}, '
        'kernel ${await sh('uname', <String>['-r'])}',
    'thermal': 'n/a on Linux',
    'power': 'n/a on Linux',
    'low_power_mode': 'n/a on Linux',
  };
}

String _cli() {
  final String emu = Platform.environment['EMULATOR_DIR'] ?? '$here/.emulator';
  final File f = File('$emu/firebase_cli_path'); // written by start_emulator.sh
  return f.existsSync()
      ? f.readAsStringSync().trim()
      : (Platform.environment['FIREBASE_CLI'] ?? 'firebase');
}

String _jsVersions() {
  String v(String p) => (jsonDecode(
          File('$here/js/node_modules/$p/package.json').readAsStringSync())
      as Map<String, Object?>)['version']! as String;
  return 'firebase ${v('firebase')}, @firebase/database ${v('@firebase/database')}';
}

String _appsupVersion() {
  final Match? m = RegExp(
          r'firebase_dart:\s+dependency: "direct main"\s+description:[\s\S]*?version: "([^"]+)"')
      .firstMatch(File('$here/appsup/pubspec.lock').readAsStringSync());
  return 'firebase_dart ${m?.group(1)}';
}

String _relativeToHarness(String path) => path.startsWith('$here/')
    ? path.substring(here.length + 1)
    : File(path).uri.pathSegments.last;
