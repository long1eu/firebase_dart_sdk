// An answer from another origin (a client that followed a redirect) is refused by the transport.
// Whatever its status, it is `invalid-response`, a recoverable failure in the backoff, and never a
// 24 h block, a reset, a FID conflict or a forgotten installation.
@TestOn('vm')
library;

import 'dart:convert';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart'
    show TransportException, TransportFailure;
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_installations_dart/firebase_installations_dart.dart';
import 'package:firebase_installations_dart/src/record.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import '../support/fis_sec_support.dart';

void main() {
  group('an answer from another origin', () {
    for (final int status in <int>[200, 400, 401, 403, 404, 409, 429]) {
      test(
        'create answered $status from another origin is invalid-response, a slow backoff, and '
        'keeps the record and its FID',
        () async {
          final _Rig rig = _Rig(
            (FisSecRequest r) => r.route == 'create'
                ? _foreign(status, jsonEncode(fisSecCreateJson()))
                : fisSecHappyHandler()(r),
          );
          final InstallationsServerException error = await fisSecFailure(
            rig.installations.getToken,
          );
          _expectRefused(error, status);
          expect(rig.client.of('create'), hasLength(1), reason: 'no new FID');
          final InstallationRecord? record = await rig.record();
          expect(record?.fid, fisSecFid);
          expect(record?.status, InstallationStatus.unregistered);

          await rig.expectSlowBackoff(rig.installations.getToken, 'create');
        },
      );
    }

    for (final int status in <int>[200, 400, 401, 403, 404, 409, 429]) {
      test(
        'generate answered $status from another origin is invalid-response, a slow backoff, and '
        'keeps the registered record',
        () async {
          final _Rig rig = _Rig(
            (FisSecRequest r) => r.route == 'generate'
                ? _foreign(status, jsonEncode(<String, Object?>{}))
                : fisSecHappyHandler()(r),
          );
          await rig.seedRegistered(expired: true);
          final InstallationsServerException error = await fisSecFailure(
            rig.installations.getToken,
          );
          _expectRefused(error, status);
          expect(rig.client.of('generate'), hasLength(1));
          expect(rig.client.of('create'), isEmpty, reason: 'no new FID');
          final InstallationRecord? record = await rig.record();
          expect(record?.fid, fisSecFid);
          expect(record?.status, InstallationStatus.registered);
          expect(record?.refreshToken, fisSecRefreshToken);

          await rig.expectSlowBackoff(rig.installations.getToken, 'generate');
          expect(rig.client.of('create'), isEmpty);
        },
      );
    }

    for (final int status in <int>[200, 400, 401, 403, 404, 409]) {
      test(
        'delete answered $status from another origin is invalid-response and keeps the record',
        () async {
          final _Rig rig = _Rig(
            (FisSecRequest r) => r.route == 'delete'
                ? _foreign(status, '{}')
                : fisSecHappyHandler()(r),
          );
          await rig.seedRegistered(expired: false);
          final InstallationsServerException error = await fisSecFailure(
            rig.installations.delete,
          );
          _expectRefused(error, status);
          expect(rig.client.of('delete'), hasLength(1), reason: 'no retry');
          final InstallationRecord? record = await rig.record();
          expect(record?.fid, fisSecFid);
          expect(record?.status, InstallationStatus.registered);
          expect(await rig.installations.getToken(), fisSecAuthToken);
          expect(rig.client.of('create'), isEmpty, reason: 'no new FID');
        },
      );
    }
  });

  group('an Error thrown by the HTTP client', () {
    final Map<String, Error Function()> errors = <String, Error Function()>{
      'StateError': () => StateError('client closed'),
      'ArgumentError': () => ArgumentError('bad request'),
      'AssertionError': () => AssertionError('broken client'),
    };
    for (final MapEntry<String, Error Function()> entry in errors.entries) {
      test(
        'an Error from the client (${entry.key}) is retried exactly once, then network-error',
        () async {
          final _Rig rig = _Rig((FisSecRequest r) => throw entry.value());
          final Object? error = await fisSecErrorOf(rig.installations.getToken);
          expect(error, isFisCode('network-error'));
          expect(
            (error! as FirebaseInstallationsException).cause,
            isA<TransportException>().having(
              (TransportException e) => e.failure,
              'failure',
              TransportFailure.network,
            ),
          );
          expect(rig.client.requests, hasLength(2));
        },
      );
    }
  });
}

void _expectRefused(InstallationsServerException error, int status) {
  expect(error, isFisCode('invalid-response'));
  expect(error.httpStatus, status, reason: 'the status is kept for the caller');
  expect(
    error.cause,
    isA<TransportException>().having(
      (TransportException e) => e.failure,
      'failure',
      TransportFailure.redirected,
    ),
  );
}

/// An installations instance with a clock the test moves, its client and its store.
final class _Rig {
  _Rig(FisSecHandler handler) : client = FisSecClient(handler) {
    installations = fisSecInstallations(
      app,
      store: store,
      client: client,
      clock: () => now,
    );
  }

  final FisSecClient client;
  final MemoryKeyValueStore store = MemoryKeyValueStore();
  final FirebaseApp app = fisSecApp();
  late final FirebaseInstallations installations;
  DateTime now = fisSecNow;

  Future<void> seedRegistered({required bool expired}) => store.write(
    fisSecRecordKey(app),
    fisSecRegisteredRecord(
      tokenCreatedAt: expired
          ? fisSecNow.subtract(const Duration(days: 30))
          : fisSecNow,
    ),
  );

  Future<InstallationRecord?> record() async =>
      InstallationRecord.tryParse(await store.read(fisSecRecordKey(app)));

  /// A slow backoff (the first recoverable failure: 2.5 s with random 0.5) refuses a call at once
  /// without sending, and allows one 3 s later. A 24 h block would refuse it too; a reset or no
  /// effect would send at once.
  Future<void> expectSlowBackoff(
    Future<Object?> Function() call,
    String route,
  ) async {
    final int sent = client.of(route).length;
    expect(await fisSecErrorOf(call), isFisCode('too-many-requests'));
    expect(client.of(route), hasLength(sent), reason: 'inside the window');
    now = now.add(const Duration(seconds: 3));
    await fisSecErrorOf(call);
    expect(client.of(route), hasLength(sent + 1), reason: 'after the window');
  }
}

http.StreamedResponse _foreign(int status, String body) =>
    _FromElsewhere(Stream<List<int>>.value(utf8.encode(body)), status);

/// A response that says it came from another origin, as a client that followed a redirect gives.
final class _FromElsewhere extends http.StreamedResponse
    implements http.BaseResponseWithUrl {
  _FromElsewhere(super.stream, super.statusCode);

  @override
  Uri get url => Uri.parse('https://evil.example/v1/projects/x/installations');
}
