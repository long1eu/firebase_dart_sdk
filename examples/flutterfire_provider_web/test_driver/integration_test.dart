import 'package:integration_test/integration_test_driver.dart';

/// Prints the evidence lines of the tests (their report data), also when a test fails.
Future<void> main() => integrationDriver(
  writeResponseOnFailure: true,
  responseDataCallback: (Map<String, dynamic>? data) async {
    for (final Object? line
        in (data?['log'] as List<Object?>?) ?? <Object?>[]) {
      // ignore: avoid_print
      print('[provider-web] $line');
    }
  },
);
