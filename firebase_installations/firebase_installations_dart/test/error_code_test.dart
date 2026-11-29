// The typed view of the exception codes and the test constructors.
@TestOn('vm')
library;

import 'dart:io';

import 'package:firebase_installations_dart/firebase_installations_dart.dart';
import 'package:firebase_installations_dart/io.dart';
import 'package:firebase_installations_dart/src/exception.dart'
    show installationsError;
import 'package:test/test.dart';

import 'support/fakes.dart';

FirebaseInstallationsException _with(InstallationsErrorCode code) =>
    installationsError(code, 'm');

/// An exhaustive switch over the sealed family: it stops compiling when a subtype is added.
String _kind(FirebaseInstallationsException error) => switch (error) {
  InstallationsClientException() => 'client',
  InstallationsBadConfigException() => 'bad-config',
  InstallationsThrottledException() => 'throttled',
  InstallationsServiceException() => 'service',
};

void main() {
  group('InstallationsErrorCode', () {
    test(
      'every known code builds an exception that round-trips its string',
      () {
        for (final InstallationsErrorCode value
            in InstallationsErrorCode.values) {
          final FirebaseInstallationsException error = _with(value);
          expect(error.errorCode, value);
          expect(error.code, value.code);
          expect(InstallationsErrorCode.fromCode(value.code), value);
        }
      },
    );

    test('maps kebab case to camel case names', () {
      expect(
        InstallationsErrorCode.fromCode('bad-config'),
        InstallationsErrorCode.badConfig,
      );
      expect(
        InstallationsErrorCode.fromCode('too-many-requests'),
        InstallationsErrorCode.tooManyRequests,
      );
    });

    test('an unrecognised code is unknown', () {
      expect(
        InstallationsErrorCode.fromCode('new-code'),
        InstallationsErrorCode.unknown,
      );
      expect(
        InstallationsErrorCode.fromCode(''),
        InstallationsErrorCode.unknown,
      );
    });
  });

  group('the sealed family', () {
    test('each code builds the subtype that owns its fields', () {
      expect(_kind(_with(InstallationsErrorCode.invalidAppConfig)), 'client');
      expect(_kind(_with(InstallationsErrorCode.networkError)), 'client');
      expect(_kind(_with(InstallationsErrorCode.storageError)), 'client');
      expect(
        _kind(_with(InstallationsErrorCode.installationsClosed)),
        'client',
      );
      expect(_kind(_with(InstallationsErrorCode.badConfig)), 'bad-config');
      expect(_kind(_with(InstallationsErrorCode.tooManyRequests)), 'throttled');
      expect(
        _kind(_with(InstallationsErrorCode.installationNotFound)),
        'service',
      );
      expect(_kind(_with(InstallationsErrorCode.unavailable)), 'service');
      expect(_kind(_with(InstallationsErrorCode.invalidResponse)), 'service');
    });

    test('retryAfter and the server fields reach the subtype', () {
      final DateTime until = DateTime.utc(2026, 1, 2);
      final FirebaseInstallationsException error = installationsError(
        InstallationsErrorCode.tooManyRequests,
        'm',
        httpStatus: 429,
        serverStatus: 'RESOURCE_EXHAUSTED',
        retryAfter: until,
      );
      expect(error, isA<InstallationsThrottledException>());
      final InstallationsThrottledException throttled =
          error as InstallationsThrottledException;
      expect(throttled.retryAfter, until);
      expect(throttled.httpStatus, 429);
      expect(throttled.serverStatus, 'RESOURCE_EXHAUSTED');
      expect(throttled.toString(), contains('HTTP 429'));
    });

    test('bad-config and too-many-requests share InstallationsBackoffException '
        'and its retryAfter', () {
      final DateTime until = DateTime.utc(2026, 1, 2);
      for (final InstallationsErrorCode code in <InstallationsErrorCode>[
        InstallationsErrorCode.badConfig,
        InstallationsErrorCode.tooManyRequests,
      ]) {
        final FirebaseInstallationsException error = installationsError(
          code,
          'm',
          httpStatus: 400,
          retryAfter: until,
        );
        expect(error, isA<InstallationsBackoffException>(), reason: '$code');
        expect((error as InstallationsBackoffException).retryAfter, until);
      }
      expect(
        _with(InstallationsErrorCode.unavailable),
        isNot(isA<InstallationsBackoffException>()),
      );
    });

    test('a client error drops the server fields', () {
      final FirebaseInstallationsException error = installationsError(
        InstallationsErrorCode.storageError,
        'm',
        httpStatus: 500,
        retryAfter: DateTime.utc(2026),
      );
      expect(error, isA<InstallationsClientException>());
      expect(error.toString(), isNot(contains('HTTP')));
    });
  });

  group('test constructors', () {
    test('FirebaseInstallations.test takes the seams', () async {
      final FirebaseInstallations installations = FirebaseInstallations.test(
        newFisApp(),
        store: MemoryKeyValueStore(),
        clock: () => DateTime.utc(2026),
        random: () => 0.5,
        delay: (Duration duration) async {},
      );
      addTearDown(installations.close);
      expect(installations.headers, isEmpty);
    });

    test(
      'FileKeyValueStore.test takes the clock and the command runner',
      () async {
        final Directory dir = Directory.systemTemp.createTempSync(
          'fis_test_ctor_',
        );
        addTearDown(() => dir.deleteSync(recursive: true));
        final FileKeyValueStore store = FileKeyValueStore.test(
          dir.path,
          clock: () => DateTime.utc(2026),
        );
        addTearDown(store.close);
        await store.write('k', 'v');
        expect(await store.read('k'), 'v');
      },
    );
  });
}
