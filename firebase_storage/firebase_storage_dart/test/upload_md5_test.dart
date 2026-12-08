@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_storage_dart/firebase_storage_dart.dart';
import 'package:firebase_storage_dart/io.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import 'fakes.dart';
import 'upload_fakes.dart';

// Every upload hashes its data (MD5) as it sends it and compares the hash with the md5Hash of the
// metadata the server returns; a difference fails with invalid-checksum. The fakes here answer exactly what
// the test gives (stampMd5: false); FakeUploadServer computes the hash of the bytes it stored, as production.
void main() {
  const int kib = 1024;
  const int mib = 1024 * 1024;

  late FirebaseApp app;
  late FakeUploadServer server;
  late FakeTime time;
  late FirebaseStorage storage;

  String md5Of(List<int> data) => base64Encode(md5.convert(data).bytes);

  setUp(() {
    app = newApp();
    server = FakeUploadServer();
    time = FakeTime();
    storage = storageWith(
      app,
      server.handle,
      time: time,
      maxUploadChunkSize: chunkedUploads,
      stampMd5: false,
    );
  });

  tearDown(() async {
    storage.close();
    await app.delete();
  });

  Reference ref() => storage.ref('f');

  /// A storage that answers every request with [resource], as JSON.
  FirebaseStorage answering(
    Map<String, Object?> resource, {
    List<Recorded>? requests,
  }) {
    storage.close();
    return storage = storageWith(
      app,
      (_) => json(resource),
      requests: requests,
      stampMd5: false,
    );
  }

  Matcher invalidChecksum({String? computed, String? generation}) => throwsA(
    isA<FirebaseStorageChecksumException>()
        .having(
          (FirebaseStorageException e) => e.code,
          'code',
          'invalid-checksum',
        )
        .having(
          (FirebaseStorageException e) => e.errorCode,
          'errorCode',
          StorageErrorCode.invalidChecksum,
        )
        .having(
          (FirebaseStorageChecksumException e) => e.md5Hash,
          'md5Hash',
          computed ?? anything,
        )
        .having(
          (FirebaseStorageChecksumException e) => e.metadata.generation,
          'metadata.generation',
          generation ?? anything,
        ),
  );

  /// The bytes of [data] in events of [size].
  Stream<List<int>> eventsOfSize(Uint8List data, int size) async* {
    for (int i = 0; i < data.length; i += size) {
      yield data.sublist(i, i + size > data.length ? data.length : i + size);
    }
  }

  group('putData and putString', () {
    final Uint8List data = Uint8List.fromList(utf8.encode('hello'));
    const String hello = 'XUFAKrxLKna5cZ2REBfFkg==';

    test('the md5Hash of the data passes', () async {
      answering(<String, Object?>{'name': 'f', 'md5Hash': hello});
      expect((await ref().putData(data)).md5Hash, hello);
      expect((await ref().putString('hello')).md5Hash, hello);
    });

    test(
      'another md5Hash fails with invalid-checksum and the metadata, and nothing is deleted',
      () async {
        final List<Recorded> requests = <Recorded>[];
        answering(<String, Object?>{
          'name': 'f',
          'generation': '17',
          'md5Hash': 'deadbeef',
        }, requests: requests);
        await expectLater(
          ref().putData(data),
          invalidChecksum(computed: hello, generation: '17'),
        );
        await expectLater(ref().putString('hello'), invalidChecksum());
        expect(requests.map((Recorded r) => r.method), <String>[
          'POST',
          'POST',
        ]);
      },
    );

    test('no md5Hash fails closed with invalid-checksum', () async {
      answering(<String, Object?>{'name': 'f', 'generation': '3'});
      await expectLater(
        ref().putData(data),
        invalidChecksum(computed: hello, generation: '3'),
      );
    });

    test(
      'a SettableMetadata.md5Hash that is not that of the data fails with invalid-checksum',
      () async {
        answering(<String, Object?>{'name': 'f', 'md5Hash': hello});
        await expectLater(
          ref().putData(
            data,
            metadata: const SettableMetadata(md5Hash: 'nope'),
          ),
          invalidChecksum(computed: hello),
        );
        // The right one passes.
        await ref().putData(
          data,
          metadata: const SettableMetadata(md5Hash: hello),
        );
      },
    );

    test('the message names the object and both hashes', () async {
      answering(<String, Object?>{'name': 'f', 'md5Hash': 'deadbeef'});
      try {
        await ref().putData(data);
        fail('no exception');
      } on FirebaseStorageException catch (e) {
        expect(e.message, contains("'f'"));
        expect(e.message, contains('deadbeef'));
        expect(e.message, contains(hello));
      }
    });
  });

  group('one-shot task', () {
    test('a small startUpload passes and fails like putData', () async {
      final Uint8List data = patternBytes(10 * kib);
      await ref().startUpload(data).result;
      answering(<String, Object?>{'name': 'f', 'md5Hash': md5Of(data)});
      expect((await ref().startUpload(data).result).md5Hash, md5Of(data));
      answering(<String, Object?>{'name': 'f', 'md5Hash': 'deadbeef'});
      final UploadTask task = ref().startUpload(data);
      await expectLater(task.result, invalidChecksum(computed: md5Of(data)));
      expect(task.state, UploadState.error);
    });
  });

  group('chunked', () {
    test('a chunked upload passes', () async {
      final Uint8List data = patternBytes(2 * mib + 5);
      final FullMetadata metadata = await ref().startUpload(data).result;
      expect(metadata.md5Hash, md5Of(data));
      expect(server.chunks.length, greaterThan(2));
    });

    test('a chunk sent again after a partial failure is hashed once', () async {
      final Uint8List data = patternBytes(2 * mib);
      server.chunkHook = (int index, Recorded r) {
        if (index == 1) {
          // The server got 100 KiB of the second chunk, then failed: the retry sends an overlapping range.
          server.store(r.bodyBytes.sublist(0, 100 * kib));
          return http.Response('unavailable', 503);
        }
        if (index == 3) {
          // Nothing of this one arrived.
          return http.Response('unavailable', 503);
        }
        return null;
      };
      final FullMetadata metadata = await ref().startUpload(data).result;
      expect(server.received, data);
      expect(metadata.md5Hash, md5Of(data));
      expect(time.delays, hasLength(2));
    });

    test(
      'a retried chunk sent again from an earlier offset is hashed once',
      () async {
        final Uint8List data = patternBytes(1 * mib);
        int failures = 0;
        server.chunkHook = (int index, Recorded r) {
          // The second chunk fails twice, the second time after 10 bytes arrived.
          if (index == 1 || index == 2) {
            failures++;
            if (index == 2) {
              server.store(r.bodyBytes.sublist(0, 10));
            }
            return http.Response('unavailable', 503);
          }
          return null;
        };
        expect((await ref().startUpload(data).result).md5Hash, md5Of(data));
        expect(failures, 2);
      },
    );

    test(
      'bytes changed on the server fail with invalid-checksum; the session is not canceled',
      () async {
        final Uint8List data = patternBytes(1 * mib);
        server.chunkHook = (int index, Recorded r) {
          if (index == 1) {
            // The server stores the chunk with one byte flipped, and answers as usual.
            final Uint8List changed = Uint8List.fromList(r.bodyBytes);
            changed[7] ^= 0xff;
            server.store(changed);
            return http.Response(
              'OK',
              200,
              headers: <String, String>{'x-goog-upload-status': 'active'},
            );
          }
          return null;
        };
        final UploadTask task = ref().startUpload(data);
        await expectLater(
          task.result,
          invalidChecksum(computed: md5Of(data), generation: '1'),
        );
        expect(task.state, UploadState.error);
        expect(
          server.requests.map(
            (Recorded r) => r.headers['x-goog-upload-command'],
          ),
          isNot(contains('cancel')),
        );
        expect(
          server.requests.map((Recorded r) => r.method),
          isNot(contains('DELETE')),
        );
      },
    );

    test(
      'a wrong SettableMetadata.md5Hash fails with invalid-checksum after the upload',
      () async {
        final Uint8List data = patternBytes(1 * mib);
        await expectLater(
          ref()
              .startUpload(
                data,
                metadata: const SettableMetadata(md5Hash: 'deadbeef'),
              )
              .result,
          invalidChecksum(computed: md5Of(data)),
        );
        expect(server.received, data);
        expect(server.startMetadata['md5Hash'], 'deadbeef');
      },
    );

    test('a final resource without md5Hash fails closed', () async {
      final Uint8List data = patternBytes(1 * mib);
      server.chunkHook = (int index, Recorded r) {
        if (index == 2) {
          server
            ..store(r.bodyBytes)
            ..finalized = true;
          return http.Response(
            '{"name":"f","bucket":"b","size":"${data.length}"}',
            200,
            headers: <String, String>{'x-goog-upload-status': 'final'},
          );
        }
        return null;
      };
      await expectLater(
        ref().startUpload(data).result,
        invalidChecksum(computed: md5Of(data)),
      );
    });

    test('a paused and resumed upload passes', () async {
      final Uint8List data = patternBytes(1 * mib);
      late UploadTask task;
      server.chunkHook = (int index, Recorded r) {
        if (index == 1) {
          task.pause();
        }
        return null;
      };
      task = ref().startUpload(data);
      await task.progress.firstWhere(
        (UploadProgress p) => p.state == UploadState.paused,
      );
      expect(task.resume(), isTrue);
      expect((await task.result).md5Hash, md5Of(data));
    });
  });

  group('streams', () {
    test('a stream of known length passes', () async {
      final Uint8List data = patternBytes(1 * mib + 3);
      final FullMetadata metadata = await ref()
          .startStreamUpload(eventsOfSize(data, 70 * kib), length: data.length)
          .result;
      expect(metadata.md5Hash, md5Of(data));
    });

    test('a stream of unknown length, with a retried chunk, passes', () async {
      final Uint8List data = patternBytes(1 * mib + 3);
      server.chunkHook = (int index, Recorded r) {
        if (index == 1) {
          server.store(r.bodyBytes.sublist(0, 1000));
          return http.Response('unavailable', 503);
        }
        return null;
      };
      final FullMetadata metadata = await ref()
          .startStreamUpload(eventsOfSize(data, 70 * kib))
          .result;
      expect(server.received, data);
      expect(metadata.md5Hash, md5Of(data));
    });

    test('an empty stream has the MD5 of no bytes', () async {
      final FullMetadata metadata = await ref()
          .startStreamUpload(const Stream<List<int>>.empty())
          .result;
      expect(metadata.md5Hash, md5Of(const <int>[]));
    });

    test('a stream whose bytes change on the server fails', () async {
      final Uint8List data = patternBytes(600 * kib);
      server.chunkHook = (int index, Recorded r) {
        if (index == 0) {
          final Uint8List changed = Uint8List.fromList(r.bodyBytes);
          changed[0] ^= 1;
          server.store(changed);
          return http.Response(
            'OK',
            200,
            headers: <String, String>{'x-goog-upload-status': 'active'},
          );
        }
        return null;
      };
      await expectLater(
        ref().startStreamUpload(eventsOfSize(data, 64 * kib)).result,
        invalidChecksum(computed: md5Of(data)),
      );
    });
  });

  group('one streamed request (VM)', () {
    setUp(() {
      storage.close();
      storage = storageWith(app, server.handle, time: time, stampMd5: false);
    });

    test(
      'a request that broke after part of the body is resumed and passes',
      () async {
        final Uint8List data = patternBytes(3 * mib + 11);
        server.chunkHook = (int index, Recorded r) {
          if (index == 0) {
            // 1 MiB arrived, then the connection broke.
            server.store(r.bodyBytes.sublist(0, mib));
            throw http.ClientException('connection reset');
          }
          return null;
        };
        final FullMetadata metadata = await ref().startUpload(data).result;
        expect(server.chunks, hasLength(2));
        expect(server.chunks.last.headers['x-goog-upload-offset'], '$mib');
        expect(server.received, data);
        expect(metadata.md5Hash, md5Of(data));
      },
    );

    test('a file: passes, and a file changed during the upload fails', () async {
      final Directory dir = await Directory.systemTemp.createTemp('md5_test');
      addTearDown(() => dir.delete(recursive: true));
      final File file = File('${dir.path}/data.bin');
      final Uint8List data = patternBytes(2 * mib);
      file.writeAsBytesSync(data);
      server.chunkHook = (int index, Recorded r) {
        if (index == 0) {
          server.store(r.bodyBytes.sublist(0, 512 * kib));
          throw http.ClientException('connection reset');
        }
        return null;
      };
      expect((await ref().putFile(file).result).md5Hash, md5Of(data));

      // The file changes at 300 KiB after the first attempt sent it: the server keeps 256 KiB of the first
      // attempt and the changed rest of the second, which is not the data the task hashed.
      server = FakeUploadServer();
      storage.close();
      storage = storageWith(app, server.handle, time: time, stampMd5: false);
      server.chunkHook = (int index, Recorded r) {
        if (index == 0) {
          server.store(r.bodyBytes.sublist(0, 256 * kib));
          final Uint8List changed = Uint8List.fromList(data);
          changed[300 * kib] ^= 0xff;
          file.writeAsBytesSync(changed);
          throw http.ClientException('connection reset');
        }
        return null;
      };
      await expectLater(
        ref().putFile(file).result,
        invalidChecksum(computed: md5Of(data)),
      );
    });
  });

  group('existingSessionUri', () {
    final Uri session = Uri.parse(FakeUploadServer.sessionUrl);

    test(
      'bytes the session already has are read and hashed, not sent again',
      () async {
        final Uint8List data = patternBytes(1 * mib);
        server.store(data.sublist(0, 300 * kib));
        final FullMetadata metadata = await ref()
            .startUpload(data, existingSessionUri: session)
            .result;
        expect(
          server.chunks.first.headers['x-goog-upload-offset'],
          '${300 * kib}',
        );
        expect(metadata.md5Hash, md5Of(data));
      },
    );

    test('a stream: the bytes it skips are hashed', () async {
      final Uint8List data = patternBytes(1 * mib);
      server.store(data.sublist(0, 300 * kib + 7));
      final FullMetadata metadata = await ref()
          .startStreamUpload(
            eventsOfSize(data, 10 * kib),
            existingSessionUri: session,
          )
          .result;
      expect(
        server.chunks.first.headers['x-goog-upload-offset'],
        '${300 * kib + 7}',
      );
      expect(metadata.md5Hash, md5Of(data));
    });

    test('a finished session is checked against the data', () async {
      final Uint8List data = patternBytes(300 * kib);
      server
        ..store(data)
        ..finalized = true;
      expect(
        (await ref().startUpload(data, existingSessionUri: session).result)
            .md5Hash,
        md5Of(data),
      );
    });

    test(
      'a session that holds other bytes than the data fails with invalid-checksum',
      () async {
        final Uint8List data = patternBytes(1 * mib);
        final Uint8List other = Uint8List.fromList(data.sublist(0, 300 * kib));
        other[5] ^= 1;
        server.store(other);
        await expectLater(
          ref()
              .startStreamUpload(
                eventsOfSize(data, 64 * kib),
                existingSessionUri: session,
              )
              .result,
          invalidChecksum(computed: md5Of(data)),
        );
      },
    );
  });
}
