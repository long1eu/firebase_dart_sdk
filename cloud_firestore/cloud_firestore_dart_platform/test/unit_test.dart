// Tests that need no emulator: registration, the Dart core, settings, the
// value codec and the error mapping.

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_firestore_dart/cloud_firestore_dart.dart' as fs;
import 'package:cloud_firestore_dart_platform/cloud_firestore_dart_platform.dart';
import 'package:cloud_firestore_platform_interface/cloud_firestore_platform_interface.dart'
    show
        FieldValueFactoryPlatform,
        FirebaseFirestorePlatform,
        WriteBatchPlatform;
import 'package:cloud_firestore_dart_platform/src/errors.dart';
import 'package:cloud_firestore_dart_platform/src/value_codec.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart'
    show FirebasePlatform;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

const FirebaseOptions _options = FirebaseOptions(
  apiKey: 'test-api-key',
  appId: '1:1:web:1',
  messagingSenderId: '1',
  projectId: 'demo-unit',
);

void main() {
  setUpAll(() {
    // Pretend to be on Linux, where registerWith also installs the Dart core.
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    CloudFirestoreDart.registerWith();
  });

  tearDownAll(() {
    debugDefaultTargetPlatformOverride = null;
  });

  group('registration', () {
    test(
      'registerWith on Linux installs the Firestore and core implementations',
      () {
        expect(CloudFirestoreDart.isRegistered, isTrue);
        expect(
          FirebaseFirestorePlatform.instance,
          isA<DartFirebaseFirestore>(),
        );
        expect(
          FieldValueFactoryPlatform.instance,
          isA<DartFieldValueFactory>(),
        );
        expect(FirebasePlatform.instance, isA<DartFirebaseCore>());
      },
    );

    test('FirebaseFirestore.instanceFor uses this package', () async {
      final FirebaseApp app = await Firebase.initializeApp(
        name: 'registration',
        options: _options,
      );
      final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
        app: app,
      );
      expect(firestore.collection('a').doc('b').path, 'a/b');
      expect(FieldValue.serverTimestamp(), isA<FieldValue>());
    });
  });

  group('instances', () {
    test('app and database names that join to the same text are different '
        'instances', () async {
      // 'a' + 'b|c' and 'a|b' + 'c': with the key 'app|database' the second
      // call returned the instance of the first app.
      final FirebaseApp app = await Firebase.initializeApp(
        name: 'join',
        options: _options,
      );
      final FirebaseApp other = await Firebase.initializeApp(
        name: 'join|b',
        options: _options,
      );
      // delegateFor is what cloud_firestore calls for each app and database.
      FirebaseFirestorePlatform instanceOf(FirebaseApp app, String database) =>
          // ignore: invalid_use_of_protected_member
          FirebaseFirestorePlatform.instance.delegateFor(
            app: app,
            databaseId: database,
          );
      final FirebaseFirestorePlatform first = instanceOf(app, 'b|c');
      final FirebaseFirestorePlatform second = instanceOf(other, 'c');
      expect(second, isNot(same(first)));
      expect((first.app.name, first.databaseId), ('join', 'b|c'));
      expect((second.app.name, second.databaseId), ('join|b', 'c'));
      expect(instanceOf(app, 'b|c'), same(first));
      expect(instanceOf(other, 'c'), same(second));
      await app.delete();
      await other.delete();
    });
  });

  group('DartFirebaseCore', () {
    test(
      'initializeApp needs options and refuses other options for a name',
      () async {
        await expectLater(
          Firebase.initializeApp(name: 'no-options'),
          throwsA(
            isA<FirebaseException>().having(
              (FirebaseException e) => e.code,
              'code',
              'no-options',
            ),
          ),
        );
        final FirebaseApp app = await Firebase.initializeApp(
          name: 'core',
          options: _options,
        );
        final FirebaseApp again = await Firebase.initializeApp(
          name: 'core',
          options: _options,
        );
        expect(again.name, app.name);
        await expectLater(
          Firebase.initializeApp(
            name: 'core',
            options: const FirebaseOptions(
              apiKey: 'other',
              appId: '1:1:web:1',
              messagingSenderId: '1',
              projectId: 'demo-unit',
            ),
          ),
          throwsA(
            isA<FirebaseException>().having(
              (FirebaseException e) => e.code,
              'code',
              'duplicate-app',
            ),
          ),
        );
        expect(Firebase.apps.map((FirebaseApp a) => a.name), contains('core'));
        await app.delete();
        expect(
          () => Firebase.app('core'),
          throwsA(
            isA<FirebaseException>().having(
              (FirebaseException e) => e.code,
              'code',
              'no-app',
            ),
          ),
        );
      },
    );

    test('maps the options to firebase_app_dart', () {
      final dart_app.FirebaseOptions options = dartOptionsOf(_options);
      expect(options.apiKey, 'test-api-key');
      expect(options.appId, '1:1:web:1');
      expect(options.messagingSenderId, '1');
      expect(options.projectId, 'demo-unit');
      expect(options.databaseURL, isNull);
    });
  });

  group('a deleted firebase_app_dart app', () {
    bool dartAppNamed(String name) => dart_app.Firebase.apps.any(
      (dart_app.FirebaseApp candidate) => candidate.name == name,
    );
    final Matcher noApp = isA<FirebaseException>()
        .having((FirebaseException e) => e.plugin, 'plugin', 'core')
        .having((FirebaseException e) => e.code, 'code', 'no-app');
    DartFirebaseFirestore platformOf(FirebaseApp app) =>
        DartFirebaseFirestore(app: app);

    test('deleted alone (by another package): the next use starts a new '
        'instance on a new firebase_app_dart app', () async {
      final FirebaseApp app = await Firebase.initializeApp(
        name: 'dart-app-deleted',
        options: _options,
      );
      final DartFirebaseFirestore platform = platformOf(app);
      final fs.FirebaseFirestore before = platform.delegate;
      await before.app.delete();
      expect(dartAppNamed(app.name), isFalse);

      final fs.FirebaseFirestore after = platform.delegate;
      expect(after, isNot(same(before)));
      expect(after.app, isNot(same(before.app)));
      expect(after.app.name, app.name);
      expect(dartAppNamed(app.name), isTrue);
      expect(DartFirebaseFirestore.forDelegate(after), same(platform));
      expect(DartFirebaseFirestore.forDelegate(before), isNull);
      await app.delete();
    });

    test('settings set after the deletion go to the new instance, not to '
        'the shut-down one', () async {
      final FirebaseApp app = await Firebase.initializeApp(
        name: 'dart-app-deleted-settings',
        options: _options,
      );
      final DartFirebaseFirestore platform = platformOf(app);
      final fs.FirebaseFirestore before = platform.delegate;
      final fs.Settings old = before.settings;
      await before.app.delete();

      const Settings settings = Settings(
        host: 'localhost:8081',
        sslEnabled: false,
        persistenceEnabled: false,
      );
      platform.settings = settings;
      expect(before.settings, old, reason: 'the shut-down one is untouched');

      final fs.FirebaseFirestore after = platform.delegate;
      expect(after, isNot(same(before)));
      expect(after.settings, DartFirebaseFirestore.dartSettingsOf(settings));
      expect(after.settings.host, 'localhost');
      expect(after.settings.port, 8081);
      await app.delete();
    });

    test('with the FlutterFire app deleted too: the next use throws '
        "firebase_core's no-app and starts nothing", () async {
      final FirebaseApp app = await Firebase.initializeApp(
        name: 'flutterfire-app-deleted',
        options: _options,
      );
      final DartFirebaseFirestore platform = platformOf(app);
      final fs.FirebaseFirestore before = platform.delegate;
      await app.delete();
      await before.app.delete().catchError((Object _) {});
      expect(dartAppNamed(app.name), isFalse);

      expect(() => platform.delegate, throwsA(noApp));
      await expectLater(platform.waitForPendingWrites(), throwsA(noApp));
      expect(dartAppNamed(app.name), isFalse);
    });

    test('with the FlutterFire app created again with other options: the '
        'next use throws a StateError', () async {
      final FirebaseApp app = await Firebase.initializeApp(
        name: 'flutterfire-app-recreated',
        options: _options,
      );
      final DartFirebaseFirestore platform = platformOf(app);
      final fs.FirebaseFirestore before = platform.delegate;
      await app.delete();
      await before.app.delete().catchError((Object _) {});
      final FirebaseApp again = await Firebase.initializeApp(
        name: app.name,
        options: const FirebaseOptions(
          apiKey: 'test-api-key',
          appId: '1:1:web:1',
          messagingSenderId: '1',
          projectId: 'demo-unit-other',
        ),
      );

      expect(() => platform.delegate, throwsStateError);
      expect(dartAppNamed(app.name), isFalse);
      await again.delete();
    });

    test('a batch opened before the deletion stays on its instance: the '
        'commit fails with failed-precondition', () async {
      final FirebaseApp app = await Firebase.initializeApp(
        name: 'dart-app-deleted-batch',
        options: _options,
      );
      final DartFirebaseFirestore platform = platformOf(app);
      final WriteBatchPlatform batch = platform.batch();
      await platform.delegate.app.delete();

      batch.set('c/d', <String, dynamic>{'a': 1});
      await expectLater(
        batch.commit(),
        throwsA(
          isA<FirebaseException>()
              .having(
                (FirebaseException e) => e.plugin,
                'plugin',
                'cloud_firestore',
              )
              .having(
                (FirebaseException e) => e.code,
                'code',
                'failed-precondition',
              ),
        ),
      );
      await app.delete();
    });
  });

  group('settings', () {
    test('host with a port, as useFirestoreEmulator sets it', () {
      final fs.Settings settings = DartFirebaseFirestore.dartSettingsOf(
        const Settings(host: '127.0.0.1:8144', sslEnabled: false),
      );
      expect(settings.host, '127.0.0.1');
      expect(settings.port, 8144);
      expect(settings.sslEnabled, isFalse);
    });

    test('defaults and unlimited cache', () {
      final fs.Settings settings = DartFirebaseFirestore.dartSettingsOf(
        const Settings(cacheSizeBytes: Settings.CACHE_SIZE_UNLIMITED),
      );
      expect(settings.host, fs.Settings.defaultHost);
      expect(settings.port, fs.Settings.defaultPort);
      expect(settings.sslEnabled, isTrue);
      expect(settings.cacheSizeBytes, fs.Settings.cacheSizeUnlimited);
    });

    test('a host without a port keeps the default port', () {
      final fs.Settings settings = DartFirebaseFirestore.dartSettingsOf(
        const Settings(host: 'firestore.example.com'),
      );
      expect(settings.host, 'firestore.example.com');
      expect(settings.port, fs.Settings.defaultPort);
    });
  });

  group('emulator host', () {
    (String, int) parse(String text) =>
        DartFirebaseFirestore.hostAndPortOf(text);

    // cloud_firestore's useFirestoreEmulator(host, 8080) sets the host
    // '$host:8080' on Android, iOS, macOS and Windows.
    for (final (String given, String host) in <(String, String)>[
      ('::1', '::1'),
      ('[::1]', '::1'),
      ('fe80::1', 'fe80::1'),
      ('[fe80::1]', 'fe80::1'),
      ('localhost', 'localhost'),
      ('127.0.0.1', '127.0.0.1'),
      ('emulator.example.test', 'emulator.example.test'),
    ]) {
      test('useFirestoreEmulator on a native platform: $given', () {
        expect(parse('$given:8080'), (host, 8080));
      });

      test('useEmulator, as cloud_firestore calls it on the web: $given', () {
        final DartFirebaseFirestore firestore = DartFirebaseFirestore()
          ..useEmulator(given, 8080);
        final fs.Settings settings = DartFirebaseFirestore.dartSettingsOf(
          firestore.settings,
        );
        expect((settings.host, settings.port), (host, 8080));
        expect(settings.sslEnabled, isFalse);
      });
    }

    test('an IPv6 host without a port keeps the default port', () {
      expect(parse('::1'), ('::1', 443));
      expect(parse('fe80::1'), ('fe80::1', 443));
      expect(parse('[fe80::1]'), ('fe80::1', 443));
      expect(parse('[0:0:0:0:0:0:0:1]:8080'), ('0:0:0:0:0:0:0:1', 8080));
      expect(parse('[FE80::1]:8080'), ('fe80::1', 8080));
    });

    test('a zone id is kept for the socket with TLS, and refused without TLS '
        'and on the web', () {
      expect(parse('fe80::1%en0'), ('fe80::1%en0', 443));
      expect(parse('fe80::1%en0:8080'), ('fe80::1%en0', 8080));
      expect(parse('[FE80::1%en0]:8080'), ('fe80::1%en0', 8080));
      expect(parse('[fe80::1%lo0]'), ('fe80::1%lo0', 443));
      // Without TLS the host must pass the emulator host rule of cloud_firestore_dart, which has no zone id.
      final DartFirebaseFirestore firestore = DartFirebaseFirestore();
      expect(
        () => firestore.useEmulator('fe80::1%en0', 8080),
        throwsArgumentError,
      );
      expect(firestore.settings.host, isNull);
      firestore.settings = const Settings(
        host: '[fe80::1%en0]:8080',
        sslEnabled: true,
      );
      final fs.Settings settings = DartFirebaseFirestore.dartSettingsOf(
        firestore.settings,
      );
      expect((settings.host, settings.port), ('fe80::1%en0', 8080));
      expect(settings.sslEnabled, isTrue);
      for (final String text in <String>[
        'fe80::1%en0',
        'fe80::1%en0:8080',
        '[fe80::1%en0]:8080',
      ]) {
        expect(
          () => DartFirebaseFirestore.hostAndPortOf(text, web: true),
          throwsArgumentError,
          reason: text,
        );
      }
      expect(DartFirebaseFirestore.hostAndPortOf('[fe80::1]:8080', web: true), (
        'fe80::1',
        8080,
      ));
      for (final String text in <String>[
        'fe80::1%',
        '[fe80::1%]:8080',
        '[fe80::1%en:0]:8080',
        '::1%25%en0',
      ]) {
        expect(() => parse(text), throwsArgumentError, reason: text);
      }
    });

    test('a URL-encoded zone is refused, a numeric zone 25 is kept', () {
      for (final String text in <String>[
        'fe80::1%25en0',
        'fe80::1%25en0:8080',
        '[fe80::1%25en0]:8080',
        '[fe80::1%25lo0]',
      ]) {
        try {
          parse(text);
          fail('accepted: $text');
        } on ArgumentError catch (e) {
          expect(e.message, contains('write the zone without %25'));
          expect(e.toString(), isNot(contains('en0')), reason: text);
          expect(e.toString(), isNot(contains('lo0')), reason: text);
        }
      }
      expect(parse('[fe80::1%25]:8080'), ('fe80::1%25', 8080));
      expect(parse('fe80::1%25'), ('fe80::1%25', 443));
      expect(parse('[fe80::1%251]'), ('fe80::1%251', 443));
      expect(parse('[fe80::1%2en0]'), ('fe80::1%2en0', 443));
    });

    test('an IPv4-mapped IPv6 address is an IPv6 address', () {
      expect(parse('::ffff:1.2.3.4'), ('::ffff:1.2.3.4', 443));
      expect(parse('[::ffff:1.2.3.4]:8080'), ('::ffff:1.2.3.4', 8080));
      expect(parse('::ffff:1.2.3.4:8080'), ('::ffff:1.2.3.4', 8080));
    });

    test('useEmulator refuses port 0 and a port above 65535', () {
      for (final String host in <String>['localhost', '::1', '[::1]']) {
        for (final int port in <int>[0, 65536]) {
          expect(
            () => DartFirebaseFirestore().useEmulator(host, port),
            throwsArgumentError,
            reason: '$host $port',
          );
        }
      }
    });

    test('a portless bare IPv6 host reads its last group as the port', () {
      expect(parse('2001:db8::1:2'), ('2001:db8::1', 2));
      expect(parse('[2001:db8::1:2]'), ('2001:db8::1:2', 443));
    });

    test('characters that could change the server are refused', () {
      for (final String text in <String>[
        'user@evil:8080',
        ' localhost:8080',
        'localhost :8080',
        'localhost:8080 ',
        'a/b:8080',
        'a?b:8080',
        'a#b:8080',
        r'a\b:8080',
        '+localhost:8080',
        '[::1]:8080/x',
        'fe80::1%en\t0',
        'localhost\n',
      ]) {
        try {
          parse(text);
          fail('accepted: $text');
        } on ArgumentError catch (e) {
          expect(e.invalidValue, isNull, reason: text);
          expect(e.toString(), isNot(contains(text)), reason: text);
        }
      }
      expect(
        () => DartFirebaseFirestore().settings = const Settings(
          host: 'user@evil:8080',
        ),
        throwsArgumentError,
      );
    });

    test('NUL and the other control characters are refused, as by Settings of '
        'cloud_firestore_dart', () {
      for (final String host in <String>[
        'firestore.googleapis.com\x00x',
        '\x00localhost',
        'local\x01host',
        'localhost\x1b[0m',
        'localhost\x1f',
        'localhost\x7f',
        'localhost\x80',
        'localhost\x9f',
        '[::1\x00]',
        'fe80::1%en\x000',
      ]) {
        for (final void Function() use in <void Function()>[
          () => parse(host),
          () => parse('$host:8080'),
          () => DartFirebaseFirestore.hostAndPortOf(host, web: true),
          () => DartFirebaseFirestore().useEmulator(host, 8080),
          () => DartFirebaseFirestore().settings = Settings(host: host),
          () => DartFirebaseFirestore.dartSettingsOf(
            Settings(host: '$host:8080', sslEnabled: false),
          ),
        ]) {
          try {
            use();
            fail('accepted: ${host.codeUnits}');
          } on ArgumentError catch (e) {
            expect(e.invalidValue, isNull, reason: '${host.codeUnits}');
            expect(e.toString(), isNot(contains(host)));
            expect(e.toString(), isNot(contains('googleapis')));
          }
        }
        // The same answer as the rule it mirrors.
        expect(() => fs.Settings(host: host), throwsArgumentError);
      }
      expect(parse('local~host:8080'), ('local~host', 8080));
    });

    test('a port inside the host is refused', () {
      for (final String host in <String>[
        'localhost:8080',
        '127.0.0.1:8080',
        '[::1]:8080',
      ]) {
        expect(
          () => DartFirebaseFirestore().useEmulator(host, 8080),
          throwsArgumentError,
          reason: host,
        );
        expect(() => parse('$host:8080'), throwsArgumentError, reason: host);
      }
    });

    test('other bad hosts are refused, also by the settings setter', () {
      for (final String text in <String>[
        'localhost:0',
        'localhost:65536',
        'localhost:port',
        ':8080',
        '[localhost]:8080',
        '[127.0.0.1]',
        '[::1',
        '[::1]8080',
        '[::1]:',
        '[::1]:0',
        '1:2:3:4:5:6:7:8:9:10',
        'gg::1',
      ]) {
        expect(() => parse(text), throwsArgumentError, reason: text);
      }
      final DartFirebaseFirestore firestore = DartFirebaseFirestore();
      expect(
        () => firestore.settings = const Settings(host: 'fe80::1%:8080'),
        throwsArgumentError,
      );
      expect(firestore.settings.host, isNull);
    });
  });

  group('value codec', () {
    test('encodes the platform interface types', () {
      final Uint8List bytes = Uint8List.fromList(<int>[1, 2, 3]);
      final Object? encoded = ValueCodec.encode(<String, Object?>{
        'timestamp': Timestamp(10, 20),
        'date': DateTime.utc(2026, 11, 16),
        'geo': const GeoPoint(1.5, -2.5),
        'blob': Blob(bytes),
        'vector': const VectorValue(<double>[0.5, 1]),
        'list': <Object?>[1, 'two', null],
        'nested': <String, Object?>{'a': true},
      });
      expect(encoded, <String, Object?>{
        'timestamp': const fs.Timestamp(10, 20),
        'date': fs.Timestamp.fromDate(DateTime.utc(2026, 11, 16)),
        'geo': fs.GeoPoint(1.5, -2.5),
        'blob': fs.Blob(bytes),
        'vector': fs.VectorValue(<double>[0.5, 1]),
        'list': <Object?>[1, 'two', null],
        'nested': <String, Object?>{'a': true},
      });
    });

    test('rejects types Firestore cannot store', () {
      expect(() => ValueCodec.encode(Object()), throwsArgumentError);
      expect(
        () => ValueCodec.encode(<Object, Object?>{1: 'a'}),
        throwsArgumentError,
      );
    });

    test(
      'encodes FieldValue sentinels to cloud_firestore_dart FieldValues',
      () {
        expect(ValueCodec.encode(FieldValue.delete()), isA<fs.FieldValue>());
        expect(
          ValueCodec.encode(FieldValue.increment(2)),
          isA<fs.FieldValue>(),
        );
        expect(
          ValueCodec.encode(FieldValue.arrayUnion(<Object?>[Timestamp(1, 2)])),
          isA<fs.FieldValue>(),
        );
      },
    );

    test('field paths', () {
      expect(
        ValueCodec.encodeField(FieldPath(const <String>['a.b', 'c'])),
        fs.FieldPath(<String>['a.b', 'c']),
      );
      expect(
        ValueCodec.encodeField(FieldPath.documentId),
        fs.FieldPath.documentId,
      );
    });
  });

  group('errors', () {
    test(
      'FirestoreException becomes the FirebaseException of firebase_core',
      () {
        final Object converted = convertError(
          fs.FirestoreException(
            errorCode: fs.FirestoreErrorCode.notFound,
            message: 'gone',
          ),
        );
        expect(
          converted,
          isA<FirebaseException>()
              .having(
                (FirebaseException e) => e.plugin,
                'plugin',
                'cloud_firestore',
              )
              .having((FirebaseException e) => e.code, 'code', 'not-found')
              .having((FirebaseException e) => e.message, 'message', 'gone'),
        );
      },
    );

    test('every code keeps the FlutterFire string', () {
      for (final fs.FirestoreErrorCode code in fs.FirestoreErrorCode.values) {
        final Object converted = convertError(
          fs.FirestoreException(errorCode: code, message: 'm'),
        );
        expect((converted as FirebaseException).code, code.code);
      }
      expect(fs.FirestoreErrorCode.values.map((c) => c.code).toList(), <String>[
        'ok',
        'cancelled',
        'unknown',
        'invalid-argument',
        'deadline-exceeded',
        'not-found',
        'already-exists',
        'permission-denied',
        'resource-exhausted',
        'failed-precondition',
        'aborted',
        'out-of-range',
        'unimplemented',
        'internal',
        'unavailable',
        'data-loss',
        'unauthenticated',
      ]);
    });
  });

  group('not implemented', () {
    test('pipelines throw UnimplementedError', () {
      final DartFirebaseFirestore platform = DartFirebaseFirestore();
      expect(
        () => platform.pipeline(<Map<String, dynamic>>[]),
        throwsUnimplementedError,
      );
    });
  });
}
