@TestOn('linux')
library;

import 'dart:io';

import 'package:secure_flow_store/secure_flow_store.dart';
import 'package:test/test.dart';

import 'store_contract.dart';

/// The Secret Service of the session, through libsecret. Needs
/// libsecret-1-0, a D-Bus session bus and an unlocked keyring; see the
/// README for a headless run with dbus-run-session and gnome-keyring-daemon.
void main() {
  group('Linux Secret Service', skip: integrationSkip(), () {
    defineStoreContract(
      open: (String service) => SecretStore.platform(service: service),
      inspect: (String service, String account, String secret) async {
        // secret-tool (libsecret-tools) is optional: it proves the item has
        // the attributes the README names.
        final ProcessResult result;
        try {
          result = await Process.run('secret-tool', <String>[
            'lookup',
            'service',
            service,
            'account',
            account,
          ]);
        } on ProcessException {
          printOnFailure(
            'secret-tool is not installed; attributes not checked',
          );
          return;
        }
        expect(result.exitCode, 0, reason: '${result.stderr}');
        expect('${result.stdout}'.trim(), secret);
      },
    );

    test('without a session bus the store is unavailable', () async {
      // A session bus address that does not exist makes libsecret fail to
      // connect (g-io-error-quark 1), in a child process so this process
      // keeps its bus.
      final ProcessResult result = await Process.run(
        Platform.resolvedExecutable,
        <String>['run', 'test/integration/linux_no_bus.dart'],
        environment: <String, String>{
          'DBUS_SESSION_BUS_ADDRESS': 'unix:path=/nonexistent/bus',
        },
      );
      expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
      print(result.stdout);
      expect('${result.stdout}', contains('failure=unavailable'));
      expect('${result.stdout}', contains('probe=unavailable'));
    });

    test(
      'without a bus address or a display the store is unavailable',
      () async {
        // No DBUS_SESSION_BUS_ADDRESS, no XDG_RUNTIME_DIR, no DISPLAY: GLib
        // cannot autolaunch a bus (g-io-error-quark 0).
        final Map<String, String> environment = <String, String>{
          for (final String name in <String>['PATH', 'HOME', 'PUB_CACHE'])
            if (Platform.environment[name] != null)
              name: Platform.environment[name]!,
        };
        final ProcessResult result = await Process.run(
          Platform.resolvedExecutable,
          <String>['run', 'test/integration/linux_no_bus.dart'],
          environment: environment,
          includeParentEnvironment: false,
        );
        expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
        print(result.stdout);
        expect('${result.stdout}', contains('failure=unavailable'));
        expect('${result.stdout}', contains('probe=unavailable'));
      },
    );

    test('a bus without a Secret Service is unavailable', () async {
      // A session bus of its own with no service directories: nothing owns
      // org.freedesktop.secrets and nothing can be started for it.
      final Directory dir = await Directory.systemTemp.createTemp('sfs_bus');
      addTearDown(() => dir.delete(recursive: true));
      final File config = File('${dir.path}/session.conf')
        ..writeAsStringSync('''
<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <type>session</type>
  <listen>unix:dir=${dir.path}</listen>
  <auth>EXTERNAL</auth>
  <policy context="default">
    <allow send_destination="*" eavesdrop="true"/>
    <allow eavesdrop="true"/>
    <allow own="*"/>
  </policy>
</busconfig>
''');
      final ProcessResult result =
          await Process.run('dbus-run-session', <String>[
            '--config-file=${config.path}',
            '--',
            Platform.resolvedExecutable,
            'run',
            'test/integration/linux_no_bus.dart',
          ]);
      expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
      print(result.stdout);
      expect('${result.stdout}', contains('failure=unavailable'));
      expect('${result.stdout}', contains('SecretService.absent'));
      expect('${result.stdout}', contains('probe=unavailable'));
    });
  });
}
