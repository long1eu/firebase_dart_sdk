// Release planning for the packages of this repository: see tool/README.md.
//
// The import is relative so that `dart tool/release_plan/bin/release_plan.dart` runs without
// `dart pub get` (publish.yml runs it that way); the library uses dart:io and dart:convert only.
import 'dart:io';

// ignore: avoid_relative_lib_imports
import '../lib/release_plan.dart';

Future<void> main(List<String> args) async {
  exitCode = await run(args);
}
