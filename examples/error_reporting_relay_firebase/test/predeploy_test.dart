// The hook that refuses a bare `firebase deploy`.
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

const String nonce = '0123456789abcdef0123456789abcdef';

void main() {
  late Directory temp;
  late File file;
  final String hook = File('tool/predeploy.dart').absolute.path;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('predeploy');
    file = File('${temp.path}/.deploy_nonce');
  });
  tearDown(() => temp.deleteSync(recursive: true));

  Future<int> run([String? value]) async => (await Process.run(
    Platform.resolvedExecutable,
    <String>[hook],
    workingDirectory: temp.path,
    environment: <String, String>{'RELAY_DEPLOY_NONCE': ?value},
  )).exitCode;

  test('firebase.json runs it first, for the one function', () {
    final Object? config = jsonDecode(File('firebase.json').readAsStringSync());
    final List<Object?> functions =
        (config! as Map<String, Object?>)['functions']! as List<Object?>;
    expect(functions, hasLength(1));
    expect((functions.single! as Map<String, Object?>)['predeploy'], <String>[
      'dart tool/predeploy.dart',
    ]);
  });

  test('a bare deploy is refused', () async {
    expect(await run(), 1);
    expect(await run(''), 1);
    expect(await run(nonce), 1);
  });

  test('the nonce is good once', () async {
    file.writeAsStringSync('$nonce\n');
    expect(await run(nonce), 0);
    expect(file.existsSync(), isFalse);
    expect(await run(nonce), 1);
  });

  test('a wrong or missing nonce is refused and used up', () async {
    for (final String? value in <String?>[null, '', nonce.substring(1)]) {
      file.writeAsStringSync(nonce);
      expect(await run(value), 1);
      expect(file.existsSync(), isFalse);
    }
  });

  test('an empty or short nonce is refused even when both agree', () async {
    for (final String value in <String>['', 'abc']) {
      file.writeAsStringSync(value);
      expect(await run(value), 1);
      expect(file.existsSync(), isFalse);
    }
  });

  test('an old nonce is refused', () async {
    file
      ..writeAsStringSync(nonce)
      ..setLastModifiedSync(
        DateTime.now().subtract(const Duration(minutes: 6)),
      );
    expect(await run(nonce), 1);
    expect(file.existsSync(), isFalse);
  });

  test('a link is refused', () async {
    File('${temp.path}/other').writeAsStringSync(nonce);
    Link(file.path).createSync('${temp.path}/other');
    expect(await run(nonce), 1);
  });
}
