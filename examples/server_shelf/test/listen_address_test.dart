// Where the two programs listen. Needs no emulator.

import 'dart:convert';
import 'dart:io';

import 'package:server_shelf/listen_address.dart';
import 'package:test/test.dart';

void main() {
  test('listens on loopback unless HOST or K_SERVICE says otherwise', () {
    Object address(Map<String, String> env) => listenAddress(environment: env);
    const Map<String, String> cloudRun = <String, String>{'K_SERVICE': 'api'};
    expect(address(<String, String>{}), InternetAddress.loopbackIPv4);
    expect(
      address(<String, String>{'HOST': '', 'K_SERVICE': ''}),
      InternetAddress.loopbackIPv4,
    );
    expect(address(cloudRun), InternetAddress.anyIPv4);
    expect(address(<String, String>{'HOST': '0.0.0.0'}), '0.0.0.0');
    expect(
      address(<String, String>{...cloudRun, 'HOST': '127.0.0.1'}),
      '127.0.0.1',
    );
  });

  test('bin/server.dart prints the loopback address it listens on', () async {
    final Process server = await Process.start(
      Platform.resolvedExecutable,
      <String>['bin/server.dart'],
      environment: <String, String>{
        // Nothing listens there, and nothing here needs it.
        'FIRESTORE_EMULATOR_HOST': '127.0.0.1:1',
        'PORT': '0',
        // As if unset, whatever the machine has.
        'HOST': '',
        'K_SERVICE': '',
      },
    );
    addTearDown(() => server.kill(ProcessSignal.sigkill));
    final String line = await server.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .firstWhere((String line) => line.startsWith('Listening'))
        .timeout(const Duration(seconds: 60));
    expect(line, matches(r'^Listening on http://127\.0\.0\.1:\d+$'));
  });

  test(
    'bin/file_server.dart prints the loopback address it listens on',
    () async {
      final Process server = await Process.start(
        Platform.resolvedExecutable,
        <String>['bin/file_server.dart'],
        environment: <String, String>{
          // Nothing listens there, and nothing here needs it.
          'FIREBASE_STORAGE_EMULATOR_HOST': '127.0.0.1:1',
          'PORT': '0',
          // As if unset, whatever the machine has.
          'HOST': '',
          'K_SERVICE': '',
        },
      );
      addTearDown(() => server.kill(ProcessSignal.sigkill));
      final String line = await server.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .firstWhere((String line) => line.startsWith('Listening'))
          .timeout(const Duration(seconds: 60));
      expect(line, matches(r'^Listening on http://127\.0\.0\.1:\d+$'));
    },
  );
}
