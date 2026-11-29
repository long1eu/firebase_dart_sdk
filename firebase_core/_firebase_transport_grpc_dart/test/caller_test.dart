@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:_firebase_transport_dart/testing.dart';
import 'package:_firebase_transport_grpc_dart/_firebase_transport_grpc_dart.dart';
import 'package:grpc/grpc.dart';
import 'package:protobuf/well_known_types/google/protobuf/wrappers.pb.dart';
import 'package:test/test.dart';

/// Not a real token.
const String fakeAuthToken = 'FAKE-CALLER-AUTH-TOKEN';

/// Not a real token.
const String fakeAppCheckToken = 'FAKE-CALLER-APPCHECK-TOKEN';

const RpcMethod<StringValue, StringValue> echo =
    RpcMethod<StringValue, StringValue>('/test.Caller/Echo', StringValue.new);

const RpcMethod<StringValue, StringValue> hang =
    RpcMethod<StringValue, StringValue>('/test.Caller/Hang', StringValue.new);

/// Echoes each request and records the metadata of every call; `Hang` never answers.
final class _CallerService extends Service {
  _CallerService() {
    $addMethod(
      ServiceMethod<StringValue, StringValue>(
        'Echo',
        (ServiceCall call, Stream<StringValue> requests) {
          metadata.add(Map<String, String>.of(call.clientMetadata!));
          return requests;
        },
        true,
        true,
        StringValue.fromBuffer,
        (StringValue value) => value.writeToBuffer(),
      ),
    );
    $addMethod(
      ServiceMethod<StringValue, StringValue>(
        'Hang',
        (ServiceCall call, Stream<StringValue> requests) {
          metadata.add(Map<String, String>.of(call.clientMetadata!));
          return _hanging.stream;
        },
        true,
        true,
        StringValue.fromBuffer,
        (StringValue value) => value.writeToBuffer(),
      ),
    );
  }

  final StreamController<StringValue> _hanging =
      StreamController<StringValue>.broadcast();

  /// The client metadata of every call that reached the server, in order.
  final List<Map<String, String>> metadata = <Map<String, String>>[];

  Future<void> close() => _hanging.close();

  @override
  String get $name => 'test.Caller';
}

void main() {
  late Server server;
  late _CallerService service;
  late GrpcCaller caller;

  setUp(() async {
    service = _CallerService();
    server = Server.create(services: <Service>[service]);
    await server.serve(address: InternetAddress.loopbackIPv4, port: 0);
    caller = GrpcCaller(
      GrpcTarget(host: '127.0.0.1', port: server.port!, secure: false),
      options: GrpcChannelOptions(maxInboundMessageBytes: 1 << 20),
    );
  });

  tearDown(() async {
    await caller.shutdown();
    await service.close();
    await server.shutdown();
  });

  RequestTokens tokens({Uri? origin}) => fakeRequestTokens(
    origin: origin ?? caller.target.origin,
    authToken: fakeAuthToken,
    appCheckToken: fakeAppCheckToken,
  );

  ResponseStream<StringValue> start(
    RequestTokens tokens, {
    RpcMethod<StringValue, StringValue> method = echo,
    Map<String, String> headers = const <String, String>{},
    AuthHeaderStyle auth = AuthHeaderStyle.firebaseAuthToken,
    Duration timeout = const Duration(seconds: 20),
  }) {
    return caller.startCall(
      method,
      Stream<StringValue>.value(StringValue(value: 'hello')),
      tokens: tokens,
      auth: auth,
      headers: headers,
      timeout: timeout,
    );
  }

  /// Makes one call that must succeed, so that a check of the server's records sees every call
  /// started before it.
  Future<void> callThrough() async {
    final List<StringValue> responses = await start(tokens()).toList();
    expect(responses.single.value, 'hello');
  }

  group('origin check', () {
    test('the tokens of the target origin are sent as metadata', () async {
      final List<StringValue> responses = await start(tokens()).toList();

      expect(responses.single.value, 'hello');
      expect(service.metadata, hasLength(1));
      expect(service.metadata.single['x-firebase-auth-token'], fakeAuthToken);
      expect(service.metadata.single['x-firebase-appcheck'], fakeAppCheckToken);
    });

    test('tokens fetched for another host throw a StateError and nothing is '
        'sent', () async {
      final RequestTokens other = tokens(
        origin: Uri.parse('https://other.example.test'),
      );

      expect(() => start(other), throwsStateError);

      await callThrough();
      expect(service.metadata, hasLength(1));
    });

    test(
      'tokens fetched for the same host over https throw a StateError',
      () async {
        final Uri origin = caller.target.origin.replace(scheme: 'https');

        expect(() => start(tokens(origin: origin)), throwsStateError);

        await callThrough();
        expect(service.metadata, hasLength(1));
      },
    );

    test('tokens fetched for another port throw a StateError and nothing is '
        'sent', () async {
      final Uri origin = caller.target.origin.replace(
        port: caller.target.port == 1 ? 2 : caller.target.port - 1,
      );

      expect(() => start(tokens(origin: origin)), throwsStateError);

      await callThrough();
      expect(service.metadata, hasLength(1));
    });

    test('the target origin is http for plaintext and https for TLS', () {
      expect(
        GrpcTarget(host: 'h.example.test', port: 9399, secure: false).origin,
        Uri.parse('http://h.example.test:9399'),
      );
      expect(
        GrpcTarget(host: 'h.example.test', port: 443, secure: true).origin,
        Uri(scheme: 'https', host: 'h.example.test', port: 443),
      );
    });
  });

  group('single use', () {
    test('the same tokens a second time throw a StateError and only the first '
        'call is sent', () async {
      final RequestTokens once = tokens();
      final List<StringValue> responses = await start(once).toList();
      expect(responses, hasLength(1));

      expect(() => start(once), throwsStateError);

      await callThrough();
      expect(service.metadata, hasLength(2));
    });
  });

  group('lowercased names', () {
    test('header names reach the server in lowercase', () async {
      await start(
        tokens(),
        headers: <String, String>{
          'X-Goog-Request-Params': 'location=us-central1',
          'X-Client-Version': 'dart/0.1.0',
        },
      ).toList();

      final Map<String, String> metadata = service.metadata.single;
      expect(metadata['x-goog-request-params'], 'location=us-central1');
      expect(metadata['x-client-version'], 'dart/0.1.0');
      expect(
        metadata.keys.where((String name) => name != name.toLowerCase()),
        isEmpty,
      );
    });

    test('the token headers are lowercase in every style', () async {
      await start(tokens(), auth: AuthHeaderStyle.bearer).toList();

      final Map<String, String> metadata = service.metadata.single;
      expect(metadata['authorization'], 'Bearer $fakeAuthToken');
      expect(metadata['x-firebase-appcheck'], fakeAppCheckToken);
      expect(metadata.containsKey('x-firebase-auth-token'), isFalse);
    });

    test('tokens without values send no token headers', () async {
      await start(fakeRequestTokens(origin: caller.target.origin)).toList();

      final Map<String, String> metadata = service.metadata.single;
      expect(metadata.containsKey('authorization'), isFalse);
      expect(metadata.containsKey('x-firebase-auth-token'), isFalse);
      expect(metadata.containsKey('x-firebase-appcheck'), isFalse);
    });

    for (final String name in <String>[
      'Authorization',
      'x-firebase-auth-token',
      'X-Firebase-AppCheck',
      'grpc-timeout',
      'Grpc-Encoding',
      '',
      'has space',
      '-leading-dash',
      'colon:name',
      'ünicode',
    ]) {
      test(
        'the header name "$name" is refused before the tokens are used',
        () async {
          final RequestTokens unused = tokens();

          expect(
            () => start(unused, headers: <String, String>{name: 'value'}),
            throwsA(
              isA<ArgumentError>().having(
                (ArgumentError e) => e.toString(),
                'text',
                contains(name.toLowerCase()),
              ),
            ),
          );

          // The tokens were not consumed: they still make a call.
          final List<StringValue> responses = await start(unused).toList();
          expect(responses, hasLength(1));
          expect(service.metadata, hasLength(1));
        },
      );
    }
  });

  group('isHeaderValue on header values', () {
    for (final String value in <String>[
      '',
      ' leading-space',
      'trailing-space ',
      'line\nbreak',
      'tab\tinside',
      'café',
      'x' * (maxTokenLength + 1),
    ]) {
      test(
        'the value ${_describe(value)} is refused, naming the header and not '
        'the value',
        () async {
          final RequestTokens unused = tokens();

          Object? error;
          try {
            start(unused, headers: <String, String>{'X-Custom': value});
          } on ArgumentError catch (e) {
            error = e;
          }

          expect(error, isA<ArgumentError>());
          final String text = error.toString();
          expect(text, contains('x-custom'));
          if (value.trim().isNotEmpty) {
            expect(text, isNot(contains(value.trim())));
          }

          final List<StringValue> responses = await start(unused).toList();
          expect(responses, hasLength(1));
          expect(service.metadata, hasLength(1));
        },
      );
    }

    test('a value of 8192 printable characters is sent', () async {
      final String value = 'v' * maxTokenLength;

      await start(
        tokens(),
        headers: <String, String>{'x-long': value},
      ).toList();

      expect(service.metadata.single['x-long'], value);
    });
  });

  group('required timeout', () {
    test('the timeout is the deadline of the call', () async {
      final Stopwatch stopwatch = Stopwatch()..start();

      final List<Object> errors = <Object>[];
      await start(
        tokens(),
        method: hang,
        timeout: const Duration(milliseconds: 300),
      ).handleError(errors.add).toList().timeout(const Duration(seconds: 10));

      expect(errors, hasLength(1));
      expect(
        errors.single,
        isA<GrpcError>().having(
          (GrpcError e) => e.code,
          'code',
          StatusCode.deadlineExceeded,
        ),
      );
      expect(
        stopwatch.elapsed,
        greaterThanOrEqualTo(const Duration(milliseconds: 250)),
      );
    });

    test('the deadline reaches the server as grpc-timeout', () async {
      await start(tokens(), timeout: const Duration(seconds: 5)).toList();

      final String? header = service.metadata.single['grpc-timeout'];
      expect(header, isNotNull);
      // TimeoutValue of the gRPC HTTP/2 protocol: up to 8 digits and a unit.
      final RegExpMatch? match = RegExp(
        r'^(\d{1,8})([HMSmun])$',
      ).firstMatch(header!);
      expect(match, isNotNull, reason: header);
      final int value = int.parse(match!.group(1)!);
      final Duration sent = switch (match.group(2)!) {
        'H' => Duration(hours: value),
        'M' => Duration(minutes: value),
        'S' => Duration(seconds: value),
        'm' => Duration(milliseconds: value),
        'u' => Duration(microseconds: value),
        _ => Duration(microseconds: value ~/ 1000),
      };
      expect(sent, lessThanOrEqualTo(const Duration(seconds: 5)));
      expect(sent, greaterThan(const Duration(seconds: 4)));
    });
  });

  test('rpcStatusOfGrpcError is the status of the code', () {
    for (int code = 0; code <= 16; code++) {
      expect(
        rpcStatusOfGrpcError(GrpcError.custom(code)),
        RpcStatus.fromCode(code),
      );
    }
  });
}

String _describe(String value) {
  if (value.isEmpty) {
    return '(empty)';
  }
  if (value.length > 40) {
    return '(${value.length} characters)';
  }
  return '"${value.replaceAll('\n', r'\n').replaceAll('\t', r'\t')}"';
}
