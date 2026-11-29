// Departure 7 of docs/data_connect_decisions.md: the 16 MiB success cap and the 16 KiB error
// cap, and refused redirects on REST. The REST transport is plain Dart, so these run on the VM and
// in a browser. The gRPC side of the 16 MiB cap is grpc_depth_test.dart's (an in-process server).
import 'dart:convert';
import 'dart:typed_data';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart/src/transport/rest/rest_transport.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:test/test.dart';

import '../support/fake_tokens.dart';
import '../support/mock_rest.dart';

const ConnectorConfig _connector = ConnectorConfig(
  location: 'us-central1',
  serviceId: 'items',
  connector: 'default',
);

const int _mebibyte = 1024 * 1024;
const int _errorCap = 16 * 1024;

DataConnect _rest(MockRestClient client) {
  final FirebaseApp app = newTestApp();
  installAuth(app, FakeAuthProvider());
  return DataConnect.test(
    app,
    connector: _connector,
    httpClient: client,
    transportFactory: RestTransport.new,
  );
}

TypeMatcher<DataConnectException> _isCode(String code) =>
    isA<DataConnectException>().having((e) => e.code, 'code', code);

/// A success body of exactly [length] bytes: `{"data":{"s":"aaa…"}}`.
Uint8List _successBody(int length) {
  const String head = '{"data":{"s":"';
  const String tail = '"}}';
  final Uint8List body = Uint8List(length)..fillRange(0, length, 0x61);
  body.setAll(0, ascii.encode(head));
  body.setAll(length - tail.length, ascii.encode(tail));
  return body;
}

/// An endless body of [chunk]-byte pieces; [pulled] counts the bytes handed out.
final class _EndlessBody {
  _EndlessBody(this.chunk);

  final int chunk;
  int pulled = 0;

  Stream<List<int>> get stream async* {
    final List<int> piece = List<int>.filled(chunk, 0x61);
    while (true) {
      pulled += chunk;
      yield piece;
    }
  }
}

void main() {
  test('the cap is 16 MiB', () {
    expect(maxResponseBytes, 16 * _mebibyte);
  });

  group('2xx bodies: 16 MiB', () {
    test('a body of exactly 16 MiB is read', () async {
      final MockRestClient client = MockRestClient()
        ..bytes(200, _successBody(maxResponseBytes));
      final DataConnect dc = _rest(client);
      addTearDown(dc.close);

      final Map<String, Object?> data = await dc.executeQuery('ListItems');
      expect((data['s']! as String).length, maxResponseBytes - 17);
    });

    test('a body of 16 MiB + 1 is invalid-response', () async {
      final MockRestClient client = MockRestClient()
        ..bytes(200, _successBody(maxResponseBytes + 1));
      final DataConnect dc = _rest(client);
      addTearDown(dc.close);

      await expectLater(
        dc.executeQuery('ListItems'),
        throwsA(_isCode('invalid-response')),
      );
    });

    test('an endless body is abandoned at the cap', () async {
      final _EndlessBody body = _EndlessBody(_mebibyte);
      final MockRestClient client = MockRestClient()..stream(200, body.stream);
      final DataConnect dc = _rest(client);
      addTearDown(dc.close);

      await expectLater(
        dc.executeQuery('ListItems'),
        throwsA(_isCode('invalid-response')),
      );
      expect(body.pulled, lessThanOrEqualTo(maxResponseBytes + 2 * _mebibyte));
      expect(client.requests, hasLength(1));
    });
  });

  group('non-2xx bodies: 16 KiB', () {
    test('an endless error body is cut and keeps its status', () async {
      final _EndlessBody body = _EndlessBody(1024);
      final MockRestClient client = MockRestClient()..stream(503, body.stream);
      final DataConnect dc = _rest(client);
      addTearDown(dc.close);

      await expectLater(
        dc.executeQuery('ListItems'),
        throwsA(
          _isCode(
            'unavailable',
          ).having((e) => e.serverMessage, 'serverMessage', isNull),
        ),
      );
      expect(body.pulled, lessThanOrEqualTo(_errorCap + 2 * 1024));
    });
  });

  group('redirects refused on REST', () {
    test('requests do not follow redirects', () async {
      final MockRestClient client = MockRestClient();
      final DataConnect dc = _rest(client);
      addTearDown(dc.close);

      await dc.executeQuery('ListItems');
      await dc.executeMutation('CreateItem');
      for (final RecordedRequest request in client.requests) {
        expect(request.followRedirects, isFalse);
      }
    });

    for (final int status in <int>[301, 302, 303, 307, 308]) {
      test(
        'a $status is unavailable and its target is not requested',
        () async {
          final MockRestClient client = MockRestClient()
            ..redirect(Uri.parse('https://elsewhere.test/'), status: status)
            ..json(200, <String, Object?>{'data': <String, Object?>{}});
          final DataConnect dc = _rest(client);
          addTearDown(dc.close);

          await expectLater(
            dc.executeQuery('ListItems'),
            throwsA(_isCode('unavailable')),
          );
          expect(client.requests, hasLength(1));
          expect(client.pending, 1);
        },
      );
    }

    test(
      'a response from another origin (a followed redirect) is refused',
      () async {
        final MockRestClient client = MockRestClient()
          ..json(200, <String, Object?>{
            'data': <String, Object?>{'n': 1},
          }, url: Uri.parse('https://elsewhere.test/v1/x'));
        final DataConnect dc = _rest(client);
        addTearDown(dc.close);

        await expectLater(
          dc.executeQuery('ListItems'),
          throwsA(_isCode('unavailable')),
        );
      },
    );

    test('a redirect is never retried as an Auth refusal', () async {
      final MockRestClient client = MockRestClient()
        ..redirect(Uri.parse('https://elsewhere.test/'))
        ..json(200, <String, Object?>{'data': <String, Object?>{}});
      final DataConnect dc = _rest(client);
      addTearDown(dc.close);

      await expectLater(
        dc.executeMutation('CreateItem'),
        throwsA(_isCode('unavailable')),
      );
      expect(client.requests, hasLength(1));
    });
  });
}
