// Creates a new product package from tool/templates/product_package.
//
//     dart tool/new_package.dart <product> [--dir <dir>] [--package <name>]
//
// <product> is the product in snake case, for example `remote_config`. The package is written to
// <dir>/<name> (relative to the repository root; default <dir> `firebase_<product>`, default <name>
// `firebase_<product>_dart`), and the parity document stub to docs/<product>_parity.md. Nothing
// is overwritten. Pure Dart, no dependencies: the template files end in `.tmpl` so that no tool
// reads them as Dart or YAML, and the placeholders are
//
//     __product__  the product in snake case      remote_config
//     __Product__  the product in Pascal case     RemoteConfig
//     __package__  the package name               firebase_remote_config_dart
//     __plugin__   the plugin name of exceptions  firebase_remote_config
//     __dir__      the directory of the package   firebase_remote_config/firebase_remote_config_dart
//     __root__     the path from the package to the repository root   ../..
import 'dart:io';

final RegExp _productPattern = RegExp(r'^[a-z][a-z0-9]*(_[a-z0-9]+)*$');

Never _usage(String problem) {
  stderr.writeln(problem);
  stderr.writeln(
    'Usage: dart tool/new_package.dart <product> [--dir <dir>] [--package <name>]',
  );
  exit(64);
}

String _pascal(String snake) => snake
    .split('_')
    .map((String w) => w.isEmpty ? w : '${w[0].toUpperCase()}${w.substring(1)}')
    .join();

void main(List<String> args) {
  String? product;
  String? dir;
  String? package;
  for (int i = 0; i < args.length; i++) {
    final String a = args[i];
    if (a == '--dir' || a == '--package') {
      if (i + 1 >= args.length) {
        _usage('$a needs a value.');
      }
      if (a == '--dir') {
        dir = args[++i];
      } else {
        package = args[++i];
      }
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
  final String plugin = 'firebase_$product';
  final String packageName = package ?? '${plugin}_dart';
  final String packageDir = (dir ?? plugin).replaceAll(RegExp(r'/+$'), '');
  if (!_productPattern.hasMatch(packageName) ||
      packageDir.startsWith('/') ||
      packageDir
          .split('/')
          .any((String s) => s.isEmpty || s == '.' || s == '..')) {
    _usage('Invalid --dir or --package.');
  }

  final Directory root = File.fromUri(Platform.script).parent.parent;
  final Directory template = Directory(
    '${root.path}/tool/templates/product_package',
  );
  if (!template.existsSync()) {
    _usage('No template at ${template.path}.');
  }
  final String relative = '$packageDir/$packageName';
  final String rootPath = List<String>.filled(
    relative.split('/').length,
    '..',
  ).join('/');
  final Map<String, String> placeholders = <String, String>{
    '__product__': product,
    '__Product__': _pascal(product),
    '__package__': packageName,
    '__plugin__': plugin,
    '__dir__': packageDir,
    '__root__': rootPath,
  };
  String fill(String s) {
    String out = s;
    placeholders.forEach((String k, String v) => out = out.replaceAll(k, v));
    return out;
  }

  final Directory target = Directory('${root.path}/$relative');
  final File parity = File('${root.path}/docs/${product}_parity.md');
  if (target.existsSync() || parity.existsSync()) {
    _usage('${target.path} or ${parity.path} exists; nothing was written.');
  }

  // Collect first, write after: a failure leaves nothing behind.
  final Map<String, String> outputs = <String, String>{};
  final String base = template.path;
  for (final FileSystemEntity e in template.listSync(recursive: true)) {
    if (e is! File || !e.path.endsWith('.tmpl')) {
      continue;
    }
    String path = fill(e.path.substring(base.length + 1).replaceAll(r'\', '/'));
    path = path.substring(0, path.length - '.tmpl'.length);
    final String text = fill(e.readAsStringSync());
    if (path.startsWith('docs/')) {
      outputs[parity.path] = text;
    } else {
      outputs['${target.path}/$path'] = text;
    }
  }
  final File license = File('${root.path}/LICENSE');
  if (license.existsSync()) {
    outputs['${target.path}/LICENSE'] = license.readAsStringSync();
  }
  outputs['${target.path}/NOTICE'] =
      '$packageName\n'
      'Copyright 2026 Razvan Lung (long1eu) and contributors.\n\n'
      'This package is an unofficial client of the Firebase ${_pascal(product)} service.\n'
      'Its protocol behaviour follows the official Firebase SDKs (Apache License 2.0).\n';

  outputs.forEach((String path, String text) {
    final File f = File(path);
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(text);
  });

  stdout.writeln(
    'Created $relative (${outputs.length} files, with docs/${product}_parity.md).',
  );
  stdout.writeln('''

What this script cannot do. The checklist with details is docs/contributing_a_product.md,
"Start from the template".
  1. tool/test_all.sh: add "$packageName|$relative|" to PACKAGES.
  2. .github/workflows/ci.yml: add $packageName to the `others` leg of unit-legs and
     unit-stable-legs, and the format check and example/tool analysis steps if it has them.
  3. A web package: a browser job and a path filter in ci.yml (copy app-check-browser) and the
     `dart tool/check_web_imports.dart $relative lib/$packageName.dart` step.
  4. tool/public_api/bin/check_public_api.dart: add '$relative' to defaultPackages, then
     `dart tool/public_api/bin/check_public_api.dart --update` for its golden.
  5. docs/${product}_parity.md: fill in the rows from the official SDKs; add the document to
     docs/parity.md and add its tab to the "Firebase Dart Parity" page.
  6. The README snippet test: after changing the README run
     (cd $relative && dart pub get && UPDATE_GOLDEN=1 dart test test/readme_snippets_test.dart)
     to create test/readme/readme_snippets.dart.
  7. Run `dart format .` and `dart analyze --fatal-infos` in the new package, and `dart pub get`.
  8. Replace the placeholder operation newRequestId and the codes of ${_pascal(product)}ErrorCode.
  9. Releasing: `publish_to: none` is in the pubspec. Remove it, and add the package to
     release.yml and publish.yml, only when the owner decides to publish.''');
}
