// Keeps the Dart snippets of the Installations and Remote Config READMEs and of the Remote Config guide
// compiling.
//
// Every ```dart block of those files is copied into test/readme/readme_snippets.dart, one function per
// block, and that file is analyzed (here, and by any `dart analyze`), so a snippet that no longer matches
// the API is an analyzer error. This test also fails when the file is out of date; regenerate it with
//
//     UPDATE_GOLDEN=1 dart test test/readme_snippets_test.dart
//
// and fix whatever `dart analyze test/readme` then reports, in the README or the guide.
//
// Rules for a snippet: `import` lines and top-level classes are hoisted out of the function; everything
// else is a statement and may use `await`. The names declared in [_context] (app, store, installations,
// remoteConfig) can be used without declaring them. A block fenced as ```dart flutter (or anything else
// than a bare ```dart) is skipped.
//
// Blocks are keyed by the Markdown heading above them, never by line, so that moving lines renames
// nothing: `README.md#offline-cache/2` is the second checked block under "## Offline cache" (the
// GitHub anchor of the heading; `top` above the first one). The generated Dart name is the prefix
// of the document plus anchor and number (`readme_offline_cache_2`); two blocks with the same name
// fail the test. See [_snippetKeys].
@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';

/// README path (relative to this package) to the prefix of its functions.
const Map<String, String> _readmes = <String, String>{
  'README.md': 'remoteConfigReadme',
  '../../firebase_installations/firebase_installations_dart/README.md':
      'installationsReadme',
  '../../docs/guides/remote_config.md': 'remoteConfigGuide',
};

const String _generated = 'test/readme/readme_snippets.dart';

/// What a snippet may assume to exist.
const String _context = '''
late FirebaseApp app;
late KeyValueStore store;
late FirebaseInstallations installations;
late FirebaseRemoteConfig remoteConfig;
''';

final RegExp _open = RegExp(r'^\s*```dart\s*$');
final RegExp _close = RegExp(r'^\s*```\s*$');
final RegExp _classStart = RegExp(r'^(abstract\s+|final\s+)?class\s');

String generate() {
  final Set<String> imports = <String>{
    "import 'dart:async';",
    "import 'package:firebase_app_dart/firebase_app_dart.dart';",
    "import 'package:firebase_installations_dart/firebase_installations_dart.dart';",
    "import 'package:firebase_remote_config_dart/firebase_remote_config_dart.dart';",
  };
  final List<String> declarations = <String>[];
  final List<String> functions = <String>[];
  final Map<String, String> names = <String, String>{};

  _readmes.forEach((String path, String prefix) {
    final List<String> lines = File(path).readAsLinesSync();
    final Map<int, String> keys = _snippetKeys(path, lines, _open);
    for (int i = 0; i < lines.length; i++) {
      if (!_open.hasMatch(lines[i])) {
        continue;
      }
      final String key = keys[i]!;
      final List<String> body = <String>[];
      for (i++; i < lines.length && !_close.hasMatch(lines[i]); i++) {
        final String line = lines[i];
        if (line.startsWith('import ')) {
          imports.add(line.trim());
        } else if (_classStart.hasMatch(line)) {
          for (; i < lines.length; i++) {
            declarations.add(lines[i]);
            if (lines[i] == '}') {
              break;
            }
          }
          declarations.add('');
        } else {
          body.add(line.isEmpty ? '' : '  $line');
        }
      }
      while (body.isNotEmpty && body.first.isEmpty) {
        body.removeAt(0);
      }
      while (body.isNotEmpty && body.last.isEmpty) {
        body.removeLast();
      }
      functions.add(
        <String>[
          '// $key',
          'Future<void> ${_snippetName(prefix, key, names)}() async {',
          ...body,
          '}',
          '',
        ].join('\n'),
      );
    }
  });

  final List<String> sortedImports = imports.toList()..sort();
  return <String>[
    '// GENERATED from the README files by test/readme_snippets_test.dart. Do not edit: change the',
    '// README and regenerate (see that file).',
    '//',
    '// This file is only analyzed, never run.',
    '',
    '// ignore_for_file: type=lint, unused_local_variable, unused_import, unnecessary_import',
    '// ignore_for_file: unused_element',
    '',
    ...sortedImports,
    '',
    _context,
    ...declarations,
    ...functions,
  ].join('\n');
}

void main() {
  final String? missing = _readmes.keys.cast<String?>().firstWhere(
    (String? path) => !File(path!).existsSync(),
    orElse: () => null,
  );
  final Object skip = missing == null
      ? false
      : 'Needs a repository checkout: $missing is not part of the published package.';

  test('test/readme/readme_snippets.dart matches the READMEs', () {
    final File generated = File(_generated);
    final String actual = generate();
    if (Platform.environment['UPDATE_GOLDEN'] == '1') {
      generated.writeAsStringSync(actual);
      return;
    }
    expect(
      generated.existsSync(),
      isTrue,
      reason: 'Missing $_generated. Run with UPDATE_GOLDEN=1.',
    );
    expect(
      generated.readAsStringSync(),
      actual,
      reason:
          'A README snippet changed. Regenerate with UPDATE_GOLDEN=1 dart test '
          'test/readme_snippets_test.dart, then run `dart analyze test/readme`.',
    );
  }, skip: skip);

  test(
    'the README snippets compile against the current API',
    () async {
      final ProcessResult result = await Process.run(
        Platform.resolvedExecutable,
        <String>['analyze', 'test/readme'],
      );
      expect(
        result.exitCode,
        0,
        reason:
            'A README snippet does not compile; fix it in the README and regenerate.\n'
            '${result.stdout}\n${result.stderr}',
      );
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test('the READMEs and the guide have Dart snippets to check', () {
    final String actual = generate();
    expect(
      RegExp(
        r'^Future<void> remoteConfigReadme',
        multiLine: true,
      ).allMatches(actual),
      hasLength(greaterThanOrEqualTo(4)),
    );
    expect(
      RegExp(
        r'^Future<void> installationsReadme',
        multiLine: true,
      ).allMatches(actual),
      hasLength(greaterThanOrEqualTo(4)),
    );
    expect(
      RegExp(
        r'^Future<void> remoteConfigGuide',
        multiLine: true,
      ).allMatches(actual),
      hasLength(greaterThanOrEqualTo(8)),
    );
  }, skip: skip);
}

final RegExp _headingLine = RegExp(r'^ {0,3}#{1,6}\s+(.*?)(\s+#+)?\s*$');
final RegExp _anyFence = RegExp(r'^\s*(```|~~~)');

/// The key of each block of [lines] (the Markdown file at [path]) whose opening fence matches
/// [open], by the index of that fence.
Map<int, String> _snippetKeys(String path, List<String> lines, RegExp open) {
  final Map<int, String> keys = <int, String>{};
  final Map<String, int> anchors = <String, int>{};
  String anchor = 'top';
  int block = 0;
  for (int i = 0; i < lines.length; i++) {
    final RegExpMatch? fence = _anyFence.firstMatch(lines[i]);
    if (fence != null) {
      if (open.hasMatch(lines[i])) {
        keys[i] = '$path#$anchor/${++block}';
      }
      final RegExp close = RegExp('^\\s*${fence[1]}\\s*\$');
      for (i++; i < lines.length && !close.hasMatch(lines[i]); i++) {}
      continue;
    }
    final RegExpMatch? heading = _headingLine.firstMatch(lines[i]);
    if (heading != null) {
      final String slug = _slug(heading[1]!);
      final int seen = anchors[slug] ?? 0;
      anchors[slug] = seen + 1;
      anchor = seen == 0 ? slug : '$slug-$seen';
      block = 0;
    }
  }
  return keys;
}

/// [heading] turned into an anchor the way GitHub does it.
String _slug(String heading) => heading
    .replaceAllMapped(RegExp(r'!?\[([^\]]*)\]\([^)]*\)'), (Match m) => m[1]!)
    .replaceAll(RegExp('<[^>]*>'), '')
    .toLowerCase()
    .replaceAll(RegExp(r'[^\p{L}\p{N}\p{M}\p{Pc} -]', unicode: true), '')
    .replaceAll(' ', '-');

/// The Dart name of the block [key] of the document with [prefix], recorded in [names] (name to
/// key); a second block with the same name is an error.
String _snippetName(String prefix, String key, Map<String, String> names) {
  final String local = key.substring(key.indexOf('#') + 1);
  final String name = '${prefix}_${local.replaceAll(RegExp('[^A-Za-z0-9]'), '_')}';
  final String? other = names[name];
  if (other != null) {
    throw StateError(
      'The snippets $other and $key are both named $name; rename a heading so that they differ.',
    );
  }
  names[name] = key;
  return name;
}
