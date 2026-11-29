// replaceFile: the rename over the cache file. On Windows a rename over a file that is open fails
// with ERROR_ACCESS_DENIED or ERROR_SHARING_VIOLATION; it is tried again for 250 ms at most. Other
// failures, and every failure elsewhere, are thrown at once. The tests with a held file run only on
// Windows, where the problem exists (`testOn`, so other platforms count no skipped test).

@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:secure_flow/secure_flow.dart';
import 'package:secure_flow/src/replace_file_io.dart';
import 'package:test/test.dart';

FileSystemException _osFailure(int code) => FileSystemException(
  'Cannot rename file',
  'a.tmp',
  OSError('os failure', code),
);

/// A rename that fails with each of [failures] in turn, then succeeds.
final class _Rename {
  _Rename(this.failures);

  final List<Object> failures;
  int attempts = 0;

  Future<File> call(File source, String target) async {
    attempts++;
    if (failures.isNotEmpty) {
      Error.throwWithStackTrace(failures.removeAt(0), StackTrace.current);
    }
    return File(target);
  }
}

void main() {
  group('replaceFile with a fake rename', () {
    late List<Duration> waits;

    setUp(() => waits = <Duration>[]);

    Future<void> replace(_Rename rename, {required bool windows}) =>
        replaceFile(
          File('a.tmp'),
          'a',
          rename: rename.call,
          delay: (Duration d) async => waits.add(d),
          windows: windows,
        );

    test(
      'on Windows, a file in use is tried again until the rename succeeds',
      () async {
        final _Rename rename = _Rename(<Object>[_osFailure(5), _osFailure(32)]);
        await replace(rename, windows: true);
        expect(rename.attempts, 3);
        expect(waits, const <Duration>[
          Duration(milliseconds: 10),
          Duration(milliseconds: 20),
        ]);
      },
    );

    test(
      'on Windows, a file that stays in use fails after 250 ms of waits',
      () async {
        final _Rename rename = _Rename(<Object>[
          for (int i = 0; i < 10; i++) _osFailure(i.isEven ? 5 : 32),
        ]);
        await expectLater(
          replace(rename, windows: true),
          throwsA(
            isA<FileSystemException>().having(
              (FileSystemException e) => e.osError?.errorCode,
              'code',
              32,
            ),
          ),
        );
        expect(rename.attempts, 6);
        expect(waits, windowsRenameRetryDelays);
        expect(
          waits.fold<Duration>(
            Duration.zero,
            (Duration a, Duration b) => a + b,
          ),
          const Duration(milliseconds: 250),
        );
      },
    );

    test('on Windows, another failure is thrown at once', () async {
      for (final Object failure in <Object>[
        _osFailure(3),
        const FileSystemException('no OS error'),
        StateError('not a file system error'),
      ]) {
        waits.clear();
        final _Rename rename = _Rename(<Object>[failure]);
        await expectLater(
          replace(rename, windows: true),
          throwsA(same(failure)),
        );
        expect(rename.attempts, 1);
        expect(waits, isEmpty);
      }
    });

    test('elsewhere, codes 5 and 32 are thrown at once (EIO, EPIPE)', () async {
      for (final int code in <int>[5, 32]) {
        final _Rename rename = _Rename(<Object>[_osFailure(code)]);
        await expectLater(
          replace(rename, windows: false),
          throwsA(isA<FileSystemException>()),
        );
        expect(rename.attempts, 1);
        expect(waits, isEmpty);
      }
    });
  });

  group('retryWhileInUse', () {
    test('on Windows, a delete of a file in use is tried again', () async {
      final List<Duration> waits = <Duration>[];
      int attempts = 0;
      final String result = await retryWhileInUse<String>(
        () async {
          attempts++;
          if (attempts < 3) {
            throw _osFailure(32);
          }
          return 'deleted';
        },
        delay: (Duration d) async => waits.add(d),
        windows: true,
      );
      expect(result, 'deleted');
      expect(attempts, 3);
      expect(waits, windowsRenameRetryDelays.take(2));
    });

    test('elsewhere, it runs once', () async {
      int attempts = 0;
      await expectLater(
        retryWhileInUse<void>(() async {
          attempts++;
          throw _osFailure(32);
        }, windows: false),
        throwsA(isA<FileSystemException>()),
      );
      expect(attempts, 1);
    });
  });

  group('replaceFile on disk', () {
    late Directory directory;
    late String path;

    setUp(() {
      directory = Directory.systemTemp.createTempSync('secure_flow_replace_');
      path = '${directory.path}/target.json';
      File(path).writeAsStringSync('old');
    });
    tearDown(() => directory.deleteSync(recursive: true));

    test('replaces the target', () async {
      final File source = File('${directory.path}/source.tmp')
        ..writeAsStringSync('new');
      await replaceFile(source, path);
      expect(File(path).readAsStringSync(), 'new');
      expect(source.existsSync(), isFalse);
    });

    test(
      'a target held open for 50 ms is replaced once it is closed',
      () async {
        final File source = File('${directory.path}/source.tmp')
          ..writeAsStringSync('new');
        final RandomAccessFile held = File(path).openSync();
        final Timer release = Timer(
          const Duration(milliseconds: 50),
          held.closeSync,
        );
        try {
          await replaceFile(source, path);
        } finally {
          release.cancel();
          try {
            held.closeSync();
          } on FileSystemException {
            // Closed by the timer.
          }
        }
        expect(File(path).readAsStringSync(), 'new');
      },
      testOn: 'windows',
    );

    test(
      'a cache write over a file held open throws, keeps the old file and leaves no temporary file',
      () async {
        final Uri issuer = Uri.parse('https://accounts.example.com');
        final OidcCacheEntry entry = OidcCacheEntry(
          issuer: issuer,
          document: jsonEncode(<String, Object?>{'issuer': issuer.toString()}),
          receivedAt: DateTime.utc(2026, 11, 29),
          headers: const <String, String>{},
        );
        final RandomAccessFile held = File(path).openSync();
        final Stopwatch elapsed = Stopwatch()..start();
        try {
          await expectLater(
            FileOidcConfigurationCache(path).write(entry),
            throwsA(isA<FileSystemException>()),
          );
        } finally {
          held.closeSync();
        }
        // The retries ran, and gave up within the budget (plus the file system's own time).
        expect(
          elapsed.elapsed,
          greaterThanOrEqualTo(const Duration(milliseconds: 250)),
        );
        expect(elapsed.elapsed, lessThan(const Duration(seconds: 2)));
        expect(File(path).readAsStringSync(), 'old');
        expect(
          directory.listSync().map(
            (FileSystemEntity e) => e.uri.pathSegments.last,
          ),
          <String>['target.json'],
        );
      },
      testOn: 'windows',
    );
  });
}
