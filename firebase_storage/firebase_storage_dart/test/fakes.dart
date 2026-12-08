import 'dart:async';
import 'dart:convert';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_storage_dart/firebase_storage_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import 'md5_stamp.dart';

int _appCount = 0;

/// A new app with a unique name; delete it in a tearDown.
FirebaseApp newApp({
  String? storageBucket = 'b',
  String appId = '1:123:dart:abc',
}) {
  return FirebaseApp.withOptions(
    FirebaseOptions(
      apiKey: 'key',
      appId: appId,
      projectId: 'demo-test',
      storageBucket: storageBucket,
    ),
    name: 'storage-test-${_appCount++}',
  );
}

/// An auth provider that hands out [tokens] in turn (the last one repeats) and records the `forceRefresh`
/// of each call. A null token means nobody is signed in.
class FakeAuth extends AuthTokenProvider {
  FakeAuth(this.tokens, {this.error});

  final List<String?> tokens;
  final Object? error;
  final List<bool> calls = <bool>[];

  @override
  Future<IdTokenResult> getAccessToken({required bool forceRefresh}) async {
    calls.add(forceRefresh);
    final Object? failure = error;
    if (failure != null) {
      return Future<Never>.error(failure);
    }
    final String? token =
        tokens[(calls.length - 1).clamp(0, tokens.length - 1)];
    if (token == null) {
      throw const FirebaseNoSignedInUserException('No user.');
    }
    return IdTokenResult(token);
  }

  @override
  String? get uid => null;

  @override
  Stream<AuthTokenChange> get onTokenChanged =>
      const Stream<AuthTokenChange>.empty();
}

/// An App Check provider with a fixed result, or one that throws [error].
class FakeAppCheck extends AppCheckTokenProvider {
  FakeAppCheck(this.result, {this.error});

  final AppCheckTokenResult result;
  final Object? error;
  final List<bool> calls = <bool>[];

  @override
  Future<AppCheckTokenResult> getToken({required bool forceRefresh}) async {
    calls.add(forceRefresh);
    final Object? failure = error;
    if (failure != null) {
      return Future<Never>.error(failure);
    }
    return result;
  }

  @override
  Stream<AppCheckTokenResult> get onTokenChanged =>
      const Stream<AppCheckTokenResult>.empty();
}

/// A fake clock whose [delay] advances it at once and records the waits.
class FakeTime {
  DateTime now = DateTime.utc(2026, 11, 21);
  final List<Duration> delays = <Duration>[];

  DateTime clock() => now;

  Future<void> delay(Duration duration) async {
    delays.add(duration);
    now = now.add(duration);
  }
}

/// The requests a [MockClient] received.
final class Recorded {
  Recorded(this.method, this.url, this.headers, this.bodyBytes);

  final String method;
  final Uri url;
  final Map<String, String> headers;
  final List<int> bodyBytes;

  String get body => utf8.decode(bodyBytes, allowMalformed: true);
}

/// A [FirebaseStorage] whose requests go to [handler] and are recorded in [requests]. The random number is
/// always 0.5 and the time is [time] (a new [FakeTime] by default).
///
/// With [stampMd5] (the default), the responses that complete an upload get the `md5Hash` of the data sent,
/// as production computes it ([Md5Stamper]), so that a handler can answer a fixed resource. Pass false to
/// answer exactly what [handler] returns (the tests of the hash check).
FirebaseStorage storageWith(
  FirebaseApp app,
  Future<http.Response> Function(Recorded request) handler, {
  List<Recorded>? requests,
  FakeTime? time,
  String? bucket,
  String? emulatorHost,
  String? mockUserToken,
  StorageRetryPolicy retry = const StorageRetryPolicy(),
  Duration requestTimeout = const Duration(minutes: 1),
  int? maxUploadChunkSize,
  int maxConcurrentUploads = 8,
  bool stampMd5 = true,
}) {
  final FakeTime clock = time ?? FakeTime();
  final Md5Stamper? stamper = stampMd5 ? Md5Stamper() : null;
  return FirebaseStorage.test(
    app,
    bucket: bucket,
    emulatorHost: emulatorHost,
    mockUserToken: mockUserToken,
    retry: retry,
    requestTimeout: requestTimeout,
    maxUploadChunkSize: maxUploadChunkSize,
    maxConcurrentUploads: maxConcurrentUploads,
    httpClient: MockClient((http.Request request) async {
      final Recorded recorded = Recorded(
        request.method,
        request.url,
        request.headers,
        request.bodyBytes,
      );
      requests?.add(recorded);
      if (stamper == null) {
        return handler(recorded);
      }
      stamper.request(request.url, request.headers, request.bodyBytes);
      final http.Response response = await handler(recorded);
      return http.Response.bytes(
        stamper.response(
          request.method,
          request.url,
          request.headers,
          request.bodyBytes,
          response.statusCode,
          response.headers,
          response.bodyBytes,
        ),
        response.statusCode,
        headers: <String, String>{
          for (final MapEntry<String, String> e in response.headers.entries)
            if (e.key.toLowerCase() != 'content-length') e.key: e.value,
        },
        reasonPhrase: response.reasonPhrase,
        request: request,
      );
    }),
    clock: clock.clock,
    random: () => 0.5,
    delay: clock.delay,
  );
}

/// The chunk cap that gives the chunked uploads of the web and of streams (256 KiB doubling to 16 MiB) on the
/// VM: the tests of the chunk protocol, after the JS SDK, use it.
const int chunkedUploads = 16 * 1024 * 1024;

/// [storageWith] with chunked uploads ([chunkedUploads]).
FirebaseStorage chunkedStorageWith(
  FirebaseApp app,
  Future<http.Response> Function(Recorded request) handler, {
  List<Recorded>? requests,
  FakeTime? time,
  String? bucket,
  String? emulatorHost,
  String? mockUserToken,
  StorageRetryPolicy retry = const StorageRetryPolicy(),
  Duration requestTimeout = const Duration(minutes: 1),
}) => storageWith(
  app,
  handler,
  requests: requests,
  time: time,
  bucket: bucket,
  emulatorHost: emulatorHost,
  mockUserToken: mockUserToken,
  retry: retry,
  requestTimeout: requestTimeout,
  maxUploadChunkSize: chunkedUploads,
);

/// A JSON response.
Future<http.Response> json(Object? body, {int status = 200}) async =>
    http.Response(
      jsonEncode(body),
      status,
      headers: <String, String>{'content-type': 'application/json'},
    );

/// The metadata resource of the JS SDK's requests test.
const Map<String, Object?> serverResource = <String, Object?>{
  'bucket': 'b',
  'generation': '1',
  'metageneration': '2',
  'name': 'foo/bar/baz.png',
  'size': '10',
  'timeCreated': '2026-11-20T10:00:00.000Z',
  'updated': '2026-11-21T11:30:00.500Z',
  'md5Hash': 'deadbeef',
  'cacheControl': 'max-age=604800',
  'contentDisposition': 'Attachment; filename=baz.png',
  'contentLanguage': 'en-US',
  'contentType': 'application/jason',
  'downloadTokens': 'a,b,c',
  'metadata': <String, Object?>{'foo': 'bar'},
};

/// Throws a [FirebaseStorageException] with [code].
Matcher throwsStorageCode(String code) => throwsA(
  isA<FirebaseStorageException>()
      .having((FirebaseStorageException e) => e.code, 'code', code)
      .having(
        (FirebaseStorageException e) => e.plugin,
        'plugin',
        'firebase_storage',
      ),
);
