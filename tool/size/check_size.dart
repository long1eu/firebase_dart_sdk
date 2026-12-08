// Compiles the three sample applications next to this file to JavaScript and
// checks the result. Run it through tool/check_size.sh.
//
//   dart tool/size/check_size.dart <package_config.json> <output directory>
//
// For every application it prints the size of the JavaScript, raw and
// gzipped, and how much of it is code of cloud_firestore_dart. For the lite
// application it also checks, with the `--dump-info` output of the compiler,
//   - that no code of the local store, the sync engine, the remote store or
//     the WebChannel transport is in the program, nor any pipeline code, and
//   - that the program is within the budget below.
// The lite pipelines application (lite.dart and lite_pipelines.dart) gets the
// same check of its content, except for the pipeline code, and a budget of
// its own. The full application is checked against a budget of its own.
//
// Exits with 1 when a check fails.

import 'dart:convert';
import 'dart:io';

/// The budget of the lite application, in characters of JavaScript and in
/// bytes of its gzipped form. Measured with Dart 3.12.2: 415,850 and 128,303.
/// The numbers move with the Dart SDK (most of the program is the Dart
/// runtime), so CI runs this check with that SDK. Raise the budget
/// deliberately, with the new numbers in this comment and in docs/guides/lite.md.
const int liteBudget = 450000;
const int liteGzipBudget = 140000;

/// The budget of the full application (the main library), in the same units.
/// Measured with Dart 3.12.2 on main 1645e672: 651,311 and 199,005; again on
/// 2026-11-19 with the merge of unsent writes, the import of the JS SDK's
/// cache and the merge of a queue at start: 729,120 and 221,692. The
/// budget is those numbers plus about 10%, rounded up to a thousand, so that
/// the normal growth of the library passes and an accidental large
/// dependency (a second copy of the protos, a JS interop layer pulled in by
/// mistake) does not. Same rules as the lite budget: raise it deliberately,
/// with the new numbers in this comment.
const int fullBudget = 803000;
const int fullGzipBudget = 244000;

/// The budget of the lite pipelines application, in the same units. Measured
/// with Dart 3.12.2 when the entry point was added: 477,784 and 146,906
/// (the lite application then: 438,832 and 135,189). The budget is those
/// numbers plus about 10%, rounded up to a thousand.
/// Same rules as the lite budget.
const int litePipelinesBudget = 526000;
const int litePipelinesGzipBudget = 162000;

/// Libraries of the main library that a lite program must not contain code
/// of, as parts of their URI. This also holds for a program that imports
/// `lite_pipelines.dart`.
const List<String> forbiddenInLite = <String>[
  '/firestore/local/',
  '/firestore/core/sync_engine.dart',
  '/firestore/core/view.dart',
  '/firestore/core/event_manager.dart',
  '/firestore/core/firestore_client.dart',
  '/firestore/remote/remote_store.dart',
  '/firestore/remote/datastore/web/web_channel',
  '/firestore/bundle/',
  'package:sqlite3/',
];

/// Libraries that only `lite_pipelines.dart` brings in: a program that imports
/// only `lite.dart` must not contain code of them.
const List<String> pipelinesOnly = <String>[
  '/firestore/pipeline/',
  '/firestore/lite/pipeline.dart',
];

class Build {
  Build(this.name, this.size, this.gzipSize, this.libraries);

  final String name;
  final int size;
  final int gzipSize;

  /// The size of the code of each library in the program, by URI.
  final Map<String, int> libraries;

  int get packageSize => libraries.entries
      .where(
        (MapEntry<String, int> entry) =>
            entry.key.startsWith('package:cloud_firestore_dart/'),
      )
      .fold(0, (int sum, MapEntry<String, int> entry) => sum + entry.value);
}

Future<Build> build(String name, String packages, String out) async {
  final String source = File.fromUri(
    Platform.script.resolve('${name}_app.dart'),
  ).path;
  final String js = '$out/${name}_app.js';
  final ProcessResult result = await Process.run(
    Platform.resolvedExecutable,
    <String>[
      'compile',
      'js',
      '-O2',
      '--dump-info=json',
      '--packages=$packages',
      '-o',
      js,
      source,
    ],
  );
  if (result.exitCode != 0) {
    stderr.writeln(
      'Compiling $source failed:\n${result.stdout}${result.stderr}',
    );
    exit(2);
  }
  final List<int> bytes = File(js).readAsBytesSync();
  final Map<String, Object?> info =
      jsonDecode(File('$js.info.json').readAsStringSync())
          as Map<String, Object?>;
  final Map<String, Object?> libraries =
      (info['elements']! as Map<String, Object?>)['library']!
          as Map<String, Object?>;
  return Build(
    name,
    utf8.decode(bytes).length,
    gzip.encode(bytes).length,
    <String, int>{
      for (final Map<String, Object?> library
          in libraries.values.cast<Map<String, Object?>>())
        (library['canonicalUri'] ?? library['name'])! as String:
            library['size']! as int,
    },
  );
}

String thousands(int value) => value.toString().replaceAllMapped(
  RegExp(r'\B(?=(\d{3})+$)'),
  (Match match) => ',',
);

Future<void> main(List<String> arguments) async {
  if (arguments.length != 2) {
    stderr.writeln(
      'Usage: dart tool/size/check_size.dart <package_config.json> <out dir>',
    );
    exit(2);
  }
  Directory(arguments[1]).createSync(recursive: true);
  final Build lite = await build('lite', arguments[0], arguments[1]);
  final Build litePipelines = await build(
    'lite_pipelines',
    arguments[0],
    arguments[1],
  );
  final Build full = await build('full', arguments[0], arguments[1]);

  print('Dart ${Platform.version.split(' ').first}, dart compile js -O2');
  print(
    'app               JavaScript    gzipped    of it cloud_firestore_dart',
  );
  for (final Build build in <Build>[lite, litePipelines, full]) {
    print(
      '${build.name.padRight(17)} '
      '${thousands(build.size).padLeft(10)} '
      '${thousands(build.gzipSize).padLeft(10)} '
      '${thousands(build.packageSize).padLeft(10)}',
    );
  }

  final List<String> failures = <String>[];
  List<String> unexpectedIn(Build build, List<String> forbidden) => <String>[
    for (final MapEntry<String, int> library in build.libraries.entries)
      if (library.value > 0 && forbidden.any(library.key.contains))
        '${library.key} (${library.value})',
  ]..sort();
  final List<String> unexpected = unexpectedIn(lite, <String>[
    ...forbiddenInLite,
    ...pipelinesOnly,
  ]);
  if (unexpected.isEmpty) {
    print(
      'lite: no code of the local store, the sync engine, the remote store, '
      'WebChannel or the pipelines',
    );
  } else {
    failures.add(
      'The lite application contains code that Firestore Lite must not pull '
      'in:\n  ${unexpected.join('\n  ')}',
    );
  }
  final List<String> unexpectedWithPipelines = unexpectedIn(
    litePipelines,
    forbiddenInLite,
  );
  if (unexpectedWithPipelines.isEmpty) {
    print(
      'lite_pipelines: no code of the local store, the sync engine, the '
      'remote store or WebChannel',
    );
  } else {
    failures.add(
      'The lite pipelines application contains code that Firestore Lite must '
      'not pull in:\n  ${unexpectedWithPipelines.join('\n  ')}',
    );
  }
  // The pipeline check of the lite application is only worth something while
  // it sees the pipeline code where it is.
  if (unexpectedIn(litePipelines, pipelinesOnly).isEmpty) {
    failures.add(
      'The lite pipelines application has no pipeline code: the dump-info '
      'check no longer sees what it is looking for.',
    );
  }
  // The check of the dump is only worth something while it can tell the two
  // programs apart.
  if (!full.libraries.entries.any(
    (MapEntry<String, int> library) =>
        library.value > 0 && library.key.contains('/firestore/local/'),
  )) {
    failures.add(
      'The full application has no code of the local store: the dump-info '
      'check no longer sees what it is looking for.',
    );
  }
  if (lite.size > liteBudget) {
    failures.add(
      'The lite application is ${thousands(lite.size)} characters of '
      'JavaScript, over the budget of ${thousands(liteBudget)}.',
    );
  }
  if (lite.gzipSize > liteGzipBudget) {
    failures.add(
      'The lite application is ${thousands(lite.gzipSize)} bytes gzipped, '
      'over the budget of ${thousands(liteGzipBudget)}.',
    );
  }
  if (litePipelines.size > litePipelinesBudget) {
    failures.add(
      'The lite pipelines application is ${thousands(litePipelines.size)} '
      'characters of JavaScript, over the budget of '
      '${thousands(litePipelinesBudget)}.',
    );
  }
  if (litePipelines.gzipSize > litePipelinesGzipBudget) {
    failures.add(
      'The lite pipelines application is ${thousands(litePipelines.gzipSize)} '
      'bytes gzipped, over the budget of '
      '${thousands(litePipelinesGzipBudget)}.',
    );
  }
  if (full.size > fullBudget) {
    failures.add(
      'The full application is ${thousands(full.size)} characters of '
      'JavaScript, over the budget of ${thousands(fullBudget)}.',
    );
  }
  if (full.gzipSize > fullGzipBudget) {
    failures.add(
      'The full application is ${thousands(full.gzipSize)} bytes gzipped, '
      'over the budget of ${thousands(fullGzipBudget)}.',
    );
  }
  if (failures.isEmpty) {
    print(
      'lite: within the budget of ${thousands(liteBudget)} '
      '(${thousands(liteGzipBudget)} gzipped)',
    );
    print(
      'lite_pipelines: within the budget of '
      '${thousands(litePipelinesBudget)} '
      '(${thousands(litePipelinesGzipBudget)} gzipped)',
    );
    print(
      'full: within the budget of ${thousands(fullBudget)} '
      '(${thousands(fullGzipBudget)} gzipped)',
    );
    return;
  }
  failures.forEach(stderr.writeln);
  exit(1);
}
