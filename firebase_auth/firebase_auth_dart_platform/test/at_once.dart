// The `test` of the files whose simulated browser answers at once.

import 'package:flutter_test/flutter_test.dart' as t;

import '../../firebase_auth_providers_dart/test/launch.dart';

/// `test` of `package:flutter_test`, with the body run by [answeringAtOnce]. A file whose simulated
/// browser answers at once imports this library and hides the `test` of `package:flutter_test`:
/// every run its tests start then takes an answer at once. The setting lives in the zone of each
/// test body, so nothing of it is left for another file, test or run.
void test(
  Object description,
  dynamic Function() body, {
  String? testOn,
  t.Timeout? timeout,
  dynamic skip,
  dynamic tags,
  Map<String, dynamic>? onPlatform,
  int? retry,
}) => t.test(
  description,
  () => answeringAtOnce(body),
  testOn: testOn,
  timeout: timeout,
  skip: skip,
  tags: tags,
  onPlatform: onPlatform,
  retry: retry,
);
