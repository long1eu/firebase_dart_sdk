// Nothing here needs a database.

import 'dart:convert';
import 'dart:io';

import 'package:rtdb_server_shelf/database_from_env.dart';
import 'package:rtdb_server_shelf/listen_address.dart';
import 'package:rtdb_server_shelf/notes_api.dart';
import 'package:test/test.dart';

void main() {
  test('limit defaults, bounds and rejects', () {
    expect(parseLimit(null), defaultLimit);
    expect(parseLimit('5'), 5);
    expect(parseLimit('0'), isNull);
    expect(parseLimit('${maxLimit + 1}'), isNull);
    expect(parseLimit('x'), isNull);
  });

  test('bodies must be JSON objects', () {
    expect(parseObject('{"a":1}'), <String, Object?>{'a': 1});
    expect(parseObject('[1]'), isNull);
    expect(parseObject('nope'), isNull);
  });

  test('server-sent event framing', () {
    expect(
      sseEvent('value', <String, Object?>{'a': 1}),
      'event: value\ndata: {"a":1}\n\n',
    );
  });

  test('the environment must name a backend', () {
    expect(
      () => databaseFromEnvironment(environment: <String, String>{}),
      throwsA(isA<ConfigurationError>()),
    );
    expect(
      () => databaseFromEnvironment(
        environment: <String, String>{'FIREBASE_DATABASE_EMULATOR_HOST': 'x'},
      ),
      throwsA(isA<ConfigurationError>()),
    );
  });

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
        'FIREBASE_DATABASE_EMULATOR_HOST': '127.0.0.1:1',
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
}
