// Creates a new product package from tool/templates/product_package.
//
//     dart tool/new_package.dart <product> [--dir <dir>] [--package <name>] [--plugin <name>]
//         [--name <Product Name>]
//
// <product> is the product in snake case, for example `remote_config`. The package is written to
// <dir>/<name> (relative to the repository root; default <dir> `firebase_<product>`, default <name>
// `firebase_<product>_dart`), and the stubs of the parity and decisions documents to
// docs/<product>_parity.md and docs/<product>_decisions.md. Nothing is overwritten, and nothing is
// written unless every file can be. Pure Dart, no dependencies: the template files end in `.tmpl`
// so that no tool reads them as Dart or YAML, and the placeholders are
//
//     __product__  the product in snake case          remote_config
//     __topic__    the product in kebab case (a pub topic)   remote-config
//     __Product__  the product in Pascal case         RemoteConfig
//     __Name__     the product name for people        Remote Config   (--name)
//     __package__  the package name                   firebase_remote_config_dart
//     __plugin__   the plugin name of exceptions      firebase_remote_config   (--plugin)
//     __dir__      the directory of the package       firebase_remote_config
//     __root__     the path from the package to the repository root   ../..
//     __year__     the current year                   2026
import 'dart:io';

const String _usageLine =
    'Usage: dart tool/new_package.dart <product> [--dir <dir>] [--package <name>] '
    '[--plugin <name>] [--name <Product Name>]';

final RegExp _productPattern = RegExp(r'^[a-z][a-z0-9]*(_[a-z0-9]+)*$');

/// What pub accepts as a package name.
final RegExp _pubName = RegExp(r'^[a-z_][a-z0-9_]*$');

/// A segment of --dir: nothing that YAML, a shell or Markdown reads specially, no `.` or `..`.
final RegExp _dirSegment = RegExp(r'^[A-Za-z0-9_][A-Za-z0-9_.-]*$');

/// The product name for people, as it goes into YAML, Markdown and doc comments.
final RegExp _namePattern = RegExp(r'^[A-Za-z0-9]+( [A-Za-z0-9]+)*$');

/// What pub.dev accepts as a topic: 2 to 32 characters, lower case letters, digits and single dashes, starting with
/// a letter and ending with a letter or a digit.
final RegExp _pubTopic = RegExp(r'^[a-z](?:[a-z0-9]|-(?!-))*[a-z0-9]$');

/// Dart's reserved words and built-in identifiers, which pub refuses as package names.
const Set<String> _reserved = <String>{
  'abstract',
  'as',
  'assert',
  'async',
  'await',
  'base',
  'break',
  'case',
  'catch',
  'class',
  'const',
  'continue',
  'covariant',
  'default',
  'deferred',
  'do',
  'dynamic',
  'else',
  'enum',
  'export',
  'extends',
  'extension',
  'external',
  'factory',
  'false',
  'final',
  'finally',
  'for',
  'function',
  'get',
  'hide',
  'if',
  'implements',
  'import',
  'in',
  'interface',
  'is',
  'late',
  'library',
  'mixin',
  'new',
  'null',
  'of',
  'on',
  'operator',
  'part',
  'required',
  'rethrow',
  'return',
  'sealed',
  'set',
  'show',
  'static',
  'super',
  'switch',
  'sync',
  'this',
  'throw',
  'true',
  'try',
  'type',
  'typedef',
  'var',
  'void',
  'when',
  'while',
  'with',
  'yield',
};

Never _usage(String problem) {
  stderr.writeln(problem);
  stderr.writeln(_usageLine);
  exit(64);
}

Never _fail(String problem) {
  stderr.writeln('error: $problem');
  stderr.writeln('Nothing was written.');
  exit(1);
}

String _pascal(String snake) => snake
    .split('_')
    .map((String w) => w.isEmpty ? w : '${w[0].toUpperCase()}${w.substring(1)}')
    .join();

String _title(String snake) => snake
    .split('_')
    .map((String w) => w.isEmpty ? w : '${w[0].toUpperCase()}${w.substring(1)}')
    .join(' ');

/// The names of the packages in the repository, from every pubspec.yaml under [root].
Set<String> _existingPackages(Directory root) {
  const Set<String> skip = <String>{
    '.dart_tool',
    'build',
    'node_modules',
    '.git',
    'ephemeral',
  };
  final Set<String> names = <String>{};
  void walk(Directory dir) {
    for (final FileSystemEntity e in dir.listSync(followLinks: false)) {
      final String base = e.uri.pathSegments.lastWhere(
        (String s) => s.isNotEmpty,
      );
      if (e is Directory) {
        if (!skip.contains(base) && !e.path.contains('tool/templates')) {
          walk(e);
        }
      } else if (e is File && base == 'pubspec.yaml') {
        final RegExpMatch? m = RegExp(
          r'^name:\s*(\S+)',
          multiLine: true,
        ).firstMatch(e.readAsStringSync());
        if (m != null) {
          names.add(m[1]!);
        }
      }
    }
  }

  walk(root);
  return names;
}

/// [text] with its import lines in the order of `List.sort`, the order in which the README
/// snippet test writes them: the golden then matches whatever the package name is.
String _sortImports(String text) {
  final List<String> lines = text.split('\n');
  final List<int> at = <int>[
    for (int i = 0; i < lines.length; i++)
      if (lines[i].startsWith('import ')) i,
  ];
  final List<String> sorted = <String>[for (final int i in at) lines[i]]
    ..sort();
  for (int k = 0; k < at.length; k++) {
    lines[at[k]] = sorted[k];
  }
  return lines.join('\n');
}

void main(List<String> args) {
  String? product;
  final Map<String, String> options = <String, String>{};
  const Set<String> known = <String>{
    '--dir',
    '--package',
    '--plugin',
    '--name',
  };
  for (int i = 0; i < args.length; i++) {
    final String a = args[i];
    if (known.contains(a)) {
      if (i + 1 >= args.length) {
        _usage('$a needs a value.');
      }
      if (options.containsKey(a)) {
        _usage('$a is given twice.');
      }
      options[a] = args[++i];
    } else if (a.startsWith('-') || product != null) {
      _usage('Unexpected argument: $a');
    } else {
      product = a;
    }
  }
  if (product == null) {
    _usage('Name the product, for example remote_config.');
  }
  if (!_productPattern.hasMatch(product)) {
    _usage('The product must be in snake case: $product');
  }

  // The pubspec's topics are `firebase`, the product in kebab case and `dart`.
  final String topic = product.replaceAll('_', '-');
  if (topic.length > 32 || !_pubTopic.hasMatch(topic)) {
    _usage(
      'The product must make a pub.dev topic (2 to 32 characters in kebab case): $topic',
    );
  }
  if (topic == 'firebase' || topic == 'dart') {
    _usage('The product would repeat the topic $topic of every package.');
  }

  final String plugin = options['--plugin'] ?? 'firebase_$product';
  if (!_pubName.hasMatch(plugin) || plugin.startsWith('_')) {
    _usage('--plugin must be in snake case: $plugin');
  }
  final String name = options['--name'] ?? _title(product);
  if (!_namePattern.hasMatch(name)) {
    _usage('--name may hold letters, digits and single spaces only: $name');
  }

  final String packageName = options['--package'] ?? 'firebase_${product}_dart';
  if (!_pubName.hasMatch(packageName)) {
    _usage(
      '--package must be a valid pub name (lower case letters, digits and _, not starting '
      'with a digit): $packageName',
    );
  }
  if (_reserved.contains(packageName)) {
    _usage('--package is a reserved word of Dart: $packageName');
  }

  final String rawDir = options['--dir'] ?? 'firebase_$product';
  if (rawDir.contains(r'\')) {
    _usage(r'--dir uses / between segments, not \: ' + rawDir);
  }
  final String packageDir = rawDir.replaceAll(RegExp(r'/+$'), '');
  if (packageDir.isEmpty || packageDir.startsWith('/')) {
    _usage('--dir must be a relative path inside the repository: $rawDir');
  }
  for (final String s in packageDir.split('/')) {
    if (s == '.' || s == '..') {
      _usage('--dir may not hold . or .. segments: $rawDir');
    }
    if (!_dirSegment.hasMatch(s)) {
      _usage(
        '--dir segments may hold letters, digits, _, - and . only (and not start with . '
        'or -): $rawDir',
      );
    }
  }

  final Directory root = File.fromUri(Platform.script).parent.parent;
  final Directory template = Directory(
    '${root.path}/tool/templates/product_package',
  );
  if (!template.existsSync()) {
    _fail('No template at ${template.path}.');
  }
  final File license = File('${root.path}/LICENSE');
  if (!license.existsSync()) {
    _fail(
      'No LICENSE at the repository root (${license.path}); every package ships a copy.',
    );
  }
  if (_existingPackages(root).contains(packageName)) {
    _usage('A package named $packageName exists in the repository already.');
  }

  final String relative = '$packageDir/$packageName';
  final String packagePath = '${root.path}/$relative';
  final String rootPath = List<String>.filled(
    relative.split('/').length,
    '..',
  ).join('/');
  final Map<String, String> placeholders = <String, String>{
    '__product__': product,
    '__topic__': topic,
    '__Product__': _pascal(product),
    '__Name__': name,
    '__package__': packageName,
    '__plugin__': plugin,
    '__dir__': packageDir,
    '__root__': rootPath,
    '__year__': '${DateTime.now().year}',
  };
  String fill(String s) {
    String out = s;
    placeholders.forEach((String k, String v) => out = out.replaceAll(k, v));
    return out;
  }

  // Collect first, write after.
  final Map<String, String> outputs = <String, String>{};
  final String base = template.path;
  for (final FileSystemEntity e in template.listSync(recursive: true)) {
    if (e is! File || !e.path.endsWith('.tmpl')) {
      continue;
    }
    String path = fill(e.path.substring(base.length + 1).replaceAll(r'\', '/'));
    path = path.substring(0, path.length - '.tmpl'.length);
    String text = fill(e.readAsStringSync());
    if (path == 'test/readme/readme_snippets.dart') {
      text = _sortImports(text);
    }
    if (path.startsWith('docs/')) {
      outputs['${root.path}/$path'] = text;
    } else {
      outputs['$packagePath/$path'] = text;
    }
  }
  outputs['$packagePath/LICENSE'] = license.readAsStringSync();

  // Refuse before writing: the package directory, or any path on the way to a file, that exists
  // as something else than a directory, and any file that exists.
  if (FileSystemEntity.typeSync(packagePath, followLinks: false) !=
      FileSystemEntityType.notFound) {
    _fail('$packagePath exists.');
  }
  for (final String path in outputs.keys) {
    if (FileSystemEntity.typeSync(path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      _fail('$path exists.');
    }
    final List<String> parts = path.substring(root.path.length + 1).split('/');
    for (int n = 1; n < parts.length; n++) {
      final String at = '${root.path}/${parts.sublist(0, n).join('/')}';
      final FileSystemEntityType type = FileSystemEntity.typeSync(at);
      if (type != FileSystemEntityType.notFound &&
          type != FileSystemEntityType.directory) {
        _fail('$at exists and is not a directory.');
      }
    }
  }

  // Write, and undo what was written when a write fails.
  final List<FileSystemEntity> created = <FileSystemEntity>[];
  try {
    for (final MapEntry<String, String> o in outputs.entries) {
      Directory dir = File(o.key).parent;
      final List<Directory> missing = <Directory>[];
      while (!dir.existsSync()) {
        missing.add(dir);
        dir = dir.parent;
      }
      for (final Directory d in missing.reversed) {
        d.createSync();
        created.add(d);
      }
      final File f = File(o.key);
      f.writeAsStringSync(o.value, flush: true);
      created.add(f);
    }
  } on FileSystemException catch (e) {
    for (final FileSystemEntity c in created.reversed) {
      try {
        c.deleteSync();
      } on FileSystemException {
        // Best effort.
      }
    }
    _fail('Could not write: $e');
  }

  final String pascal = _pascal(product);
  stdout.writeln(
    'Created $relative (${outputs.length - 2} files) with docs/${product}_parity.md and '
    'docs/${product}_decisions.md.',
  );
  stdout.writeln('''

What this script cannot do. The checklist with details is docs/contributing_a_product.md,
"Start from the template".
  1. tool/test_all.sh: add "$packageName|$relative|" to PACKAGES, and say what its tests need
     in the header comment and in the test_all.sh paragraph of tool/README.md.
  2. .github/workflows/ci.yml: add $packageName to the `others` leg of unit-legs and
     unit-stable-legs, and the format check and example/tool analysis steps if it has them.
     Describe what the package joins in the workflows/ci.yml paragraph of tool/README.md.
  3. The web (the README says it runs there): a browser job and a path filter in ci.yml (copy
     app-check-browser) that runs the whole test tree with -p chrome and -c dart2wasm (see
     dart_test.yaml), and the `dart tool/check_web_imports.dart $relative lib/$packageName.dart`
     step. A browser test server that writes test/browser/server_port.txt: add
     $relative/test/browser/server_port.txt to the root .gitignore next to the others.
  4. The root pubspec.yaml: add $relative to `workspace:` (the pubspec has
     `resolution: workspace`), then `dart pub get` at the root. The siblings it depends on
     resolve from the workspace; no pubspec_overrides.yaml.
  5. tool/public_api/bin/check_public_api.dart: add '$relative' to defaultPackages, then
     `dart tool/public_api/bin/check_public_api.dart --update`, which writes the package's
     findings into tool/public_api_allowlist.txt; commit that file (a new package should add
     no line: fix a finding instead).
  6. docs/${product}_parity.md and docs/${product}_decisions.md: fill them in from the official
     SDKs; add a row for $packageName to the package table of the root README.md (with guide,
     parity and decisions links) and its Status paragraph, and add its tab to the "Firebase
     Dart Parity" page.
  7. Indexes: the package table of AGENTS.md; llms.txt (its README, and its guide once it
     exists); docs/guides/README.md (the guide's entry).
  8. A guide docs/guides/$product.md: add it to `_readmes` of this package's
     test/readme_snippets_test.dart, to `_guidesCheckedElsewhere` (and its doc comment) in
     cloud_firestore/cloud_firestore_dart/test/unit/api/readme_snippets_test.dart, to the snippet
     sentence of AGENTS.md "Checks", and to the "compiled by the snippet tests of their own
     packages" sentence of docs/guides/README.md.
  9. The README snippet test: after changing the README run
     (cd $relative && dart pub get && UPDATE_GOLDEN=1 dart test test/readme_snippets_test.dart)
     and `dart analyze test/readme`.
 10. Run `dart pub get`, `dart format .` and `dart analyze --fatal-infos` in the new package.
 11. Replace the placeholder operation newRequestId and the codes of ${pascal}ErrorCode.
 12. Releasing: `publish_to: none` is in the pubspec. Remove it, and add the package to
     release.yml and publish.yml, only when the owner decides to publish.''');
}
