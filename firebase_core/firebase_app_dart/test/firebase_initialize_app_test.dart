import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

const FirebaseOptions _options = FirebaseOptions(
  apiKey: 'key',
  appId: '1:1234567890:dart:test',
  projectId: 'project',
);

void main() {
  tearDown(() async {
    for (final FirebaseApp app in Firebase.apps) {
      await app.delete();
    }
  });

  group('Firebase.initializeApp', () {
    test('creates the default app, which Firebase.app returns', () async {
      final FirebaseApp app = await Firebase.initializeApp(options: _options);
      expect(app.name, defaultFirebaseAppName);
      expect(Firebase.app(), same(app));
      expect(FirebaseApp.instance, same(app));
      expect(Firebase.apps, <FirebaseApp>[app]);
    });

    test('returns the existing app for the same options or none', () async {
      final FirebaseApp app = await Firebase.initializeApp(
        name: 'named',
        options: _options,
      );
      expect(
        await Firebase.initializeApp(name: 'named', options: _options),
        same(app),
      );
      expect(await Firebase.initializeApp(name: 'named'), same(app));
    });

    test('rejects other options for an existing name', () async {
      await Firebase.initializeApp(options: _options);
      await expectLater(
        Firebase.initializeApp(options: _options.copyWith(projectId: 'other')),
        throwsA(
          isA<FirebaseException>().having(
            (FirebaseException e) => e.code,
            'code',
            'duplicate-app',
          ),
        ),
      );
    });

    test('needs options for a new app', () async {
      await expectLater(
        Firebase.initializeApp(name: 'new'),
        throwsA(
          isA<FirebaseException>().having(
            (FirebaseException e) => e.code,
            'code',
            'no-options',
          ),
        ),
      );
    });
  });

  group('FirebaseOptions', () {
    test('a JSON round trip keeps every value', () {
      const FirebaseOptions options = FirebaseOptions(
        apiKey: 'key',
        appId: '1:1234567890:dart:test',
        messagingSenderId: '1234567890',
        projectId: 'project',
        authDomain: 'project.firebaseapp.com',
        databaseURL: 'https://project.firebaseio.com',
        storageBucket: 'project.appspot.com',
        measurementId: 'G-1',
        trackingId: 'UA-1',
        deepLinkURLScheme: 'scheme',
        androidClientId: 'android',
        iosClientId: 'ios',
        iosBundleId: 'bundle',
        androidPackageName: 'com.example.app',
        androidCertSha1: 'abcdef0123456789abcdef0123456789abcdef01',
        appGroupId: 'group',
        dataCollectionEnabled: false,
      );
      expect(FirebaseOptions.fromJson(options.toJson()), options);
    });

    test('copyWith replaces only the given values', () {
      final FirebaseOptions copy = _options.copyWith(projectId: 'other');
      expect(copy.projectId, 'other');
      expect(copy.appId, _options.appId);
      expect(copy.apiKey, _options.apiKey);
    });
  });

  group('apiKeyHeaders', () {
    const String sha1 =
        'ab:cd:ef:01:23:45:67:89:ab:cd:ef:01:23:45:67:89:ab:cd:ef:01';
    const String hex = 'ABCDEF0123456789ABCDEF0123456789ABCDEF01';

    test('the Android pair and the bundle id', () {
      expect(_options.apiKeyHeaders, isEmpty);
      final FirebaseOptions android = _options.copyWith(
        androidPackageName: 'com.example.app_1',
        androidCertSha1: sha1,
      );
      expect(android.apiKeyHeaders, <String, String>{
        'X-Android-Package': 'com.example.app_1',
        'X-Android-Cert': hex,
      });
      expect(android, isNot(_options));
      expect(
        _options.copyWith(iosBundleId: 'com.example.app').apiKeyHeaders,
        <String, String>{'X-Ios-Bundle-Identifier': 'com.example.app'},
      );
    }, testOn: 'vm');

    test('setAndroidApp fills the pair of options without one', () {
      addTearDown(FirebaseOptions.resetAndroidApp);
      final String json = '${_options.toJson()}';
      FirebaseOptions.setAndroidApp(
        packageName: 'com.example.first',
        certSha1: hex,
      );
      FirebaseOptions.setAndroidApp(packageName: 'com.example', certSha1: sha1);
      for (final (String package, String cert, String field)
          in <(String, String, String)>[
            ('app', hex, 'packageName'),
            ('com.example.other', 'x', 'certSha1'),
          ]) {
        expect(
          () => FirebaseOptions.setAndroidApp(
            packageName: package,
            certSha1: cert,
          ),
          throwsA(
            isA<ArgumentError>().having(
              (ArgumentError e) => e.name,
              'name',
              field,
            ),
          ),
        );
      }
      expect(_options.apiKeyHeaders, <String, String>{
        'X-Android-Package': 'com.example',
        'X-Android-Cert': hex,
      });
      expect('${_options.toJson()}', json);
      expect(
        _options.copyWith(androidPackageName: 'com.example.own').apiKeyHeaders,
        isEmpty,
        reason: 'a half pair is not mixed with the other one',
      );
      expect(
        _options
            .copyWith(
              androidPackageName: 'com.example.own',
              androidCertSha1: hex,
            )
            .apiKeyHeaders['X-Android-Package'],
        'com.example.own',
      );
    }, testOn: 'vm');

    test('half of the Android pair, or a bad bundle id, sends nothing', () {
      expect(
        _options.copyWith(androidPackageName: 'com.example.app').apiKeyHeaders,
        isEmpty,
      );
      expect(_options.copyWith(androidCertSha1: hex).apiKeyHeaders, isEmpty);
      for (final String bad in <String>['', 'a b', 'a\r\nX: y', 'a\u0000']) {
        expect(_options.copyWith(iosBundleId: bad).apiKeyHeaders, isEmpty);
      }
    });

    test('nothing on the web', () {
      expect(
        _options
            .copyWith(
              iosBundleId: 'com.example.app',
              androidPackageName: 'com.example.app',
              androidCertSha1: hex,
            )
            .apiKeyHeaders,
        isEmpty,
      );
    }, testOn: 'browser || node');

    test('a malformed Android value is an ArgumentError naming the field', () {
      void refuses(String field, {String? package, String? cert}) {
        final Matcher error = throwsA(
          isA<ArgumentError>().having(
            (ArgumentError e) => e.name,
            'name',
            field,
          ),
        );
        final FirebaseOptions made = FirebaseOptions(
          apiKey: 'key',
          appId: 'app',
          androidPackageName: package,
          androidCertSha1: cert,
        );
        expect(() => FirebaseOptions.fromJson(made.toJson()), error);
        expect(
          () => _options.copyWith(
            androidPackageName: package,
            androidCertSha1: cert,
          ),
          error,
        );
        expect(() => FirebaseApp.withOptions(made, name: 'bad'), error);
        expect(() => made.apiKeyHeaders, error);
      }

      for (final String bad in <String>[
        '',
        'app',
        'com.example.app\r\nX: y',
        'com.example.app\n',
        'com.example.\u0000',
      ]) {
        refuses('androidPackageName', package: bad);
      }
      for (final String bad in <String>[
        '',
        hex.substring(1),
        '${hex}00',
        '$hex\n',
        'G${hex.substring(1)}',
        '$hex:',
      ]) {
        refuses('androidCertSha1', cert: bad);
      }
    });
  });

  test('FirebaseException is an Exception with the FlutterFire format', () {
    const FirebaseException e = FirebaseException(
      plugin: 'core',
      code: 'no-app',
      message: 'No app.',
    );
    expect(e, isA<Exception>());
    expect(e.toString(), '[core/no-app] No app.');
    expect(const FirebaseException(plugin: 'core').code, 'unknown');
  });
}
