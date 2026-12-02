@TestOn('linux')
library;

import 'dart:io';

import 'package:test/test.dart';

import 'secure_auth_storage_integration_test.dart' show integrationVariable;

/// SecureAuthStorage without a session bus: the exception says unavailable.
/// The store-level cases are in secure_flow_store.
void main() {
  test(
    'without a session bus the error says unavailable',
    skip: Platform.environment[integrationVariable] == '1'
        ? null
        : 'set $integrationVariable=1 to run',
    () async {
      // A session bus address that does not exist makes libsecret fail to
      // connect, in a child process so this process keeps its bus.
      final ProcessResult result = await Process.run(
        Platform.resolvedExecutable,
        <String>['run', 'test/integration/linux_no_bus.dart'],
        environment: <String, String>{
          'DBUS_SESSION_BUS_ADDRESS': 'unix:path=/nonexistent/bus',
        },
      );
      expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
      expect('${result.stdout}', contains('isUnavailable=true'));
    },
  );
}
