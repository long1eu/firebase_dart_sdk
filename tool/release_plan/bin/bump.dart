// Sets the next version of the changed packages in the working tree: see tool/README.md.
//
// The import is relative so that `dart tool/release_plan/bin/bump.dart` runs without
// `dart pub get`; the library uses dart:io and dart:convert only.
import 'dart:io';

// ignore: avoid_relative_lib_imports
import '../lib/bump.dart';

Future<void> main(List<String> args) async {
  exitCode = await runBump(args);
}
