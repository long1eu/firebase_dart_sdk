// A release round for the packages of this repository: see tool/README.md.
//
// The import is relative so that `dart tool/release_plan/bin/release_round.dart` runs without
// `dart pub get`; the library uses dart:io and dart:convert only.
import 'dart:io';

// ignore: avoid_relative_lib_imports
import '../lib/release_round.dart';

Future<void> main(List<String> args) async {
  exitCode = await runRound(args);
}
