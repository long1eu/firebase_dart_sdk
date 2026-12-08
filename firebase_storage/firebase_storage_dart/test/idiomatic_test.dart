import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_storage_dart/firebase_storage_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import 'fakes.dart';

void main() {
  group('StorageErrorCode', () {
    test('maps every code the package throws', () {
      const Map<String, StorageErrorCode> expected = <String, StorageErrorCode>{
        'object-not-found': StorageErrorCode.objectNotFound,
        'unauthenticated': StorageErrorCode.unauthenticated,
        'unauthorized-app': StorageErrorCode.unauthorizedApp,
        'unauthorized': StorageErrorCode.unauthorized,
        'quota-exceeded': StorageErrorCode.quotaExceeded,
        'retry-limit-exceeded': StorageErrorCode.retryLimitExceeded,
        'canceled': StorageErrorCode.canceled,
        'invalid-argument': StorageErrorCode.invalidArgument,
        'invalid-format': StorageErrorCode.invalidFormat,
        'invalid-url': StorageErrorCode.invalidUrl,
        'invalid-root-operation': StorageErrorCode.invalidRootOperation,
        'no-download-url': StorageErrorCode.noDownloadUrl,
        'download-size-exceeded': StorageErrorCode.downloadSizeExceeded,
        'server-file-wrong-size': StorageErrorCode.serverFileWrongSize,
        'internal-error': StorageErrorCode.internalError,
        'object-changed': StorageErrorCode.objectChanged,
        'invalid-checksum': StorageErrorCode.invalidChecksum,
        'unknown': StorageErrorCode.unknown,
      };
      expected.forEach((String code, StorageErrorCode value) {
        expect(StorageErrorCode.fromCode(code), value);
        expect(value.code, code);
        expect(
          FirebaseStorageException(code: code, message: 'm').errorCode,
          value,
        );
      });
      expect(expected.length, StorageErrorCode.values.length);
    });

    test('an unknown string maps to unknown and code is kept', () {
      const FirebaseStorageException e = FirebaseStorageException(
        code: 'something-new',
        message: 'm',
      );
      expect(e.errorCode, StorageErrorCode.unknown);
      expect(e.code, 'something-new');
    });
  });

  group('FirebaseStorage.test', () {
    test('takes the clock, random and delay seams', () {
      final FirebaseStorage storage = FirebaseStorage.test(
        newApp(),
        clock: () => DateTime.utc(2020),
        random: () => 0.5,
        delay: (Duration d) async {},
      );
      addTearDown(storage.close);
      expect(storage.bucket, 'b');
    });

    test('the main constructor forwards the deprecated seams', () async {
      int requests = 0;
      int clockCalls = 0;
      int randomCalls = 0;
      final List<Duration> delays = <Duration>[];
      final FirebaseStorage storage = FirebaseStorage(
        newApp(),
        httpClient: MockClient((http.Request request) async {
          requests++;
          return requests == 1
              ? http.Response('', 503)
              : http.Response('{"name":"o"}', 200);
        }),
        // ignore: deprecated_member_use_from_same_package
        clock: () {
          clockCalls++;
          return DateTime.utc(2020);
        },
        // ignore: deprecated_member_use_from_same_package
        random: () {
          randomCalls++;
          return 0.5;
        },
        // ignore: deprecated_member_use_from_same_package
        delay: (Duration d) async => delays.add(d),
      );
      addTearDown(storage.close);
      expect((await storage.ref('o').getMetadata()).fullPath, 'o');
      expect(requests, 2);
      expect(delays, hasLength(1));
      expect(clockCalls, greaterThan(0));
      expect(randomCalls, greaterThan(0));
    });

    test('the main constructor still works and rounds the chunk size', () {
      final FirebaseStorage storage = FirebaseStorage(
        newApp(),
        maxUploadChunkSize: 300 * 1024,
      );
      addTearDown(storage.close);
      expect(storage.maxUploadChunkSize, 256 * 1024);
    });
  });

  group('FirebaseStorage equality', () {
    test(
      'equal on app, bucket and server; the other settings do not count',
      () {
        final FirebaseApp app = newApp();
        final FirebaseApp other = newApp();
        final List<FirebaseStorage> made = <FirebaseStorage>[];
        FirebaseStorage make(
          FirebaseApp app, {
          String? bucket,
          String? emulatorHost,
          StorageRetryPolicy retry = const StorageRetryPolicy(),
        }) {
          final FirebaseStorage storage = FirebaseStorage(
            app,
            bucket: bucket,
            emulatorHost: emulatorHost,
            retry: retry,
          );
          made.add(storage);
          return storage;
        }

        addTearDown(() async {
          for (final FirebaseStorage storage in made) {
            storage.close();
          }
          await app.delete();
          await other.delete();
        });

        final FirebaseStorage a = make(app);
        final FirebaseStorage b = make(
          app,
          bucket: 'gs://b',
          retry: const StorageRetryPolicy(operation: Duration(seconds: 5)),
        );
        expect(a, b);
        expect(a.hashCode, b.hashCode);
        expect(<FirebaseStorage>{a, b}, hasLength(1));
        expect(a, isNot(make(app, bucket: 'other')));
        expect(a, isNot(make(other)));
        expect(a, isNot(make(app, emulatorHost: '127.0.0.1:9199')));
        expect(
          make(app, emulatorHost: 'LOCALHOST:9199'),
          make(app, emulatorHost: 'localhost:9199'),
        );
        expect(
          make(app, emulatorHost: 'localhost:9199').hashCode,
          make(app, emulatorHost: 'LOCALHOST:9199').hashCode,
        );
      },
    );
  });

  group('Cloud Workstations emulator', () {
    test(
      'a host ending in .cloudworkstations.dev is reached over https',
      () async {
        final FirebaseApp app = newApp();
        final List<Recorded> requests = <Recorded>[];
        final FirebaseStorage storage = storageWith(
          app,
          (Recorded r) => json(<String, Object?>{'name': 'o', 'bucket': 'b'}),
          requests: requests,
          emulatorHost: '9199-ws.cluster-x.Cloudworkstations.Dev:443',
          mockUserToken: 'owner',
        );
        addTearDown(() async {
          storage.close();
          await app.delete();
        });
        await storage.ref('o').getMetadata();
        expect(requests.single.url.scheme, 'https');
        expect(
          requests.single.url.host,
          '9199-ws.cluster-x.cloudworkstations.dev',
        );
        expect(requests.single.url.port, 443);
        expect(requests.single.headers['authorization'], 'Firebase owner');
        expect(
          storage
              .refFromUrl(
                'https://9199-ws.cluster-x.cloudworkstations.dev:443/v0/b/b/o/a',
              )
              .fullPath,
          'a',
        );
      },
    );

    test('a host with an empty label is refused, as the transport does', () {
      final FirebaseApp app = newApp();
      addTearDown(app.delete);
      for (final String host in <String>[
        'a.cloudworkstations.dev.:443',
        '.a.cloudworkstations.dev:443',
        'a..cloudworkstations.dev:443',
        'localhost.:9199',
      ]) {
        expect(
          () => FirebaseStorage(app, emulatorHost: host),
          throwsArgumentError,
          reason: host,
        );
      }
      final FirebaseStorage ok = FirebaseStorage(
        app,
        emulatorHost: '[::1]:9199',
      );
      ok.close();
    });

    test('other emulator hosts stay on http', () async {
      for (final String host in <String>[
        '127.0.0.1:9199',
        'cloudworkstations.dev:9199',
        'a.cloudworkstations.dev.example.com:9199',
        'acloudworkstations.dev:9199',
      ]) {
        final FirebaseApp app = newApp();
        final List<Recorded> requests = <Recorded>[];
        final FirebaseStorage storage = storageWith(
          app,
          (Recorded r) => json(<String, Object?>{'name': 'o', 'bucket': 'b'}),
          requests: requests,
          emulatorHost: host,
        );
        await storage.ref('o').getMetadata();
        expect(requests.single.url.scheme, 'http', reason: host);
        storage.close();
        await app.delete();
      }
    });
  });

  group('ListResult', () {
    test('compares by content', () {
      final FirebaseStorage storage = FirebaseStorage(newApp());
      addTearDown(storage.close);
      ListResult make() => ListResult(
        items: <Reference>[storage.ref('a')],
        prefixes: <Reference>[storage.ref('p')],
        nextPageToken: 't',
      );
      expect(make(), make());
      expect(make().hashCode, make().hashCode);
      expect(
        make(),
        isNot(
          ListResult(
            items: <Reference>[storage.ref('b')],
            prefixes: <Reference>[storage.ref('p')],
            nextPageToken: 't',
          ),
        ),
      );
      expect(
        make(),
        isNot(
          ListResult(
            items: <Reference>[storage.ref('a')],
            prefixes: <Reference>[storage.ref('p')],
          ),
        ),
      );
    });
  });
}
