import 'dart:convert';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

const FirebaseOptions _options = FirebaseOptions(
  apiKey: 'k',
  appId: '1:1:dart:a',
  projectId: 'p',
);

String _b64(String s) => base64Url.encode(utf8.encode(s)).replaceAll('=', '');

void main() {
  setUp(FirebaseApp.clearInstancesForTest);

  group('typed app exceptions', () {
    test('duplicate-app is a FirebaseException and a StateError', () {
      FirebaseApp.withOptions(_options);
      Object? error;
      try {
        FirebaseApp.withOptions(_options);
      } on Object catch (e) {
        error = e;
      }
      expect(error, isA<DuplicateAppException>());
      expect(error, isA<FirebaseException>());
      expect(error, isA<StateError>());
      expect((error! as FirebaseException).code, 'duplicate-app');
      expect((error as StateError).message, contains('already exists'));
    });

    test(
      'initializeApp with other options throws DuplicateAppException',
      () async {
        await Firebase.initializeApp(options: _options);
        await expectLater(
          Firebase.initializeApp(options: _options.copyWith(projectId: 'x')),
          throwsA(isA<DuplicateAppException>()),
        );
      },
    );

    test('no-app', () {
      expect(
        () => Firebase.app('none'),
        throwsA(
          isA<NoAppException>().having(
            (NoAppException e) => e.code,
            'code',
            'no-app',
          ),
        ),
      );
      expect(() => FirebaseApp.instance, throwsA(isA<NoAppException>()));
      expect(() => FirebaseApp.instance, throwsStateError);
    });

    test('app-deleted', () async {
      final FirebaseApp app = FirebaseApp.withOptions(_options);
      await app.delete();
      expect(
        () => app.name,
        throwsA(
          isA<AppDeletedException>()
              .having((AppDeletedException e) => e.code, 'code', 'app-deleted')
              .having((AppDeletedException e) => e.plugin, 'plugin', 'core'),
        ),
      );
      expect(() => app.options, throwsStateError);
    });
  });

  test('delete closes its streams after emitting', () async {
    final FirebaseApp app = FirebaseApp.withOptions(_options);
    final Future<List<String>> names = app.onDeleteApp.toList();
    final Future<List<bool>> changes = app.onDataCollectionChange.toList();
    await app.setAutomaticDataCollectionEnabled(false);
    await app.delete();
    expect(await names, <String>['[DEFAULT]']);
    expect(await changes, <bool>[false]);
  });

  test('a JWT payload whose length needs padding of one or two is parsed', () {
    for (final String name in <String>['a', 'ab', 'abc', 'abcd']) {
      final String token = '${_b64('{}')}.${_b64('{"name":"$name"}')}.sig';
      expect(GetTokenResult(token).claims['name'], name);
    }
  });

  test('a malformed JWT payload gives no claims', () {
    expect(GetTokenResult('a.b.c').claims, isEmpty);
    expect(GetTokenResult('a.A.c').claims, isEmpty);
  });

  test('AppCheckTokenResult has value equality', () {
    expect(const AppCheckTokenResult('t'), const AppCheckTokenResult('t'));
    expect(
      const AppCheckTokenResult('t').hashCode,
      const AppCheckTokenResult('t').hashCode,
    );
    expect(
      const AppCheckTokenResult('t'),
      isNot(const AppCheckTokenResult('u')),
    );
    expect(AppCheckTokenResult.failure('e'), AppCheckTokenResult.failure('e'));
    expect(
      AppCheckTokenResult.failure('e'),
      isNot(AppCheckTokenResult.failure('f')),
    );
  });
}
