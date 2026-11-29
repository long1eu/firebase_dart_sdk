// Finds the files that `dart pub get` writes: in a package of its own they are in the package
// folder, in a pub workspace only at the workspace root. Tests run in the package folder.

import 'dart:io';

/// [relative] in the current directory or the closest parent that has it, for example
/// `pubspec.lock` or `.dart_tool/package_config.json`.
File findUp(String relative) {
  Directory dir = Directory.current.absolute;
  while (true) {
    final File file = File('${dir.path}/$relative');
    if (file.existsSync()) {
      return file;
    }
    final Directory parent = dir.parent;
    if (parent.path == dir.path) {
      throw StateError(
        'No $relative in ${Directory.current.path} or above: run `dart pub get`.',
      );
    }
    dir = parent;
  }
}
