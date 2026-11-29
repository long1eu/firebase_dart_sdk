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
      expect((await storage.ref('o').metadata()).fullPath, 'o');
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
