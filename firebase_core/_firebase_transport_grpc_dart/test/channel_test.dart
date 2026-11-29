@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:_firebase_transport_dart/testing.dart';
import 'package:_firebase_transport_grpc_dart/_firebase_transport_grpc_dart.dart';
import 'package:grpc/grpc.dart';
import 'package:grpc/grpc_connection_interface.dart' show ClientChannelBase;
import 'package:protobuf/well_known_types/google/protobuf/wrappers.pb.dart';
import 'package:test/test.dart';

import 'support/find_up.dart';
import 'support/raw_h2_server.dart';

const RpcMethod<StringValue, StringValue> echo =
    RpcMethod<StringValue, StringValue>('/test.Channel/Echo', StringValue.new);

/// Echoes each request.
final class _EchoService extends Service {
  _EchoService() {
    $addMethod(
      ServiceMethod<StringValue, StringValue>(
        'Echo',
        (ServiceCall call, Stream<StringValue> requests) => requests,
        true,
        true,
        StringValue.fromBuffer,
        (StringValue value) => value.writeToBuffer(),
      ),
    );
  }

  @override
  String get $name => 'test.Channel';
}

GrpcTarget _local(int port) =>
    GrpcTarget(host: '127.0.0.1', port: port, secure: false);

/// Starts a call of [echo] on [caller] that sends one request and no tokens.
ResponseStream<StringValue> _call(
  GrpcCaller caller, {
  Duration timeout = const Duration(seconds: 30),
}) {
  return caller.startCall(
    echo,
    Stream<StringValue>.value(StringValue(value: 'hello')),
    tokens: fakeRequestTokens(origin: caller.target.origin),
    auth: AuthHeaderStyle.firebaseAuthToken,
    timeout: timeout,
  );
}

/// Waits until [condition] holds, polling; fails after 15 s.
Future<void> _waitFor(bool Function() condition, String description) async {
  final Stopwatch stopwatch = Stopwatch()..start();
  while (!condition()) {
    if (stopwatch.elapsed > const Duration(seconds: 15)) {
      fail('Timed out waiting until $description');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  group('createGrpcChannel', () {
    test('has the documented defaults', () {
      const GrpcChannelOptions options = GrpcChannelOptions(
        maxInboundMessageBytes: 1,
      );
      expect(options.flowControlWindow, 262144);
      expect(options.connectTimeout, const Duration(seconds: 15));
      expect(options.keepAlivePingInterval, const Duration(seconds: 30));
      expect(options.keepAliveTimeout, const Duration(seconds: 20));
    });

    test('refuses a maxInboundMessageBytes below 1', () {
      for (final int value in <int>[0, -1]) {
        expect(
          () => createGrpcChannel(
            _local(9399),
            GrpcChannelOptions(maxInboundMessageBytes: value),
          ),
          throwsA(
            isA<ArgumentError>().having(
              (ArgumentError e) => e.name,
              'name',
              'maxInboundMessageBytes',
            ),
          ),
        );
      }
    });

    test('refuses a flowControlWindow outside 1 to 2^31 - 1', () {
      for (final int value in <int>[0, -1, 0x80000000]) {
        expect(
          () => createGrpcChannel(
            _local(9399),
            GrpcChannelOptions(
              maxInboundMessageBytes: 1,
              flowControlWindow: value,
            ),
          ),
          throwsA(
            isA<ArgumentError>().having(
              (ArgumentError e) => e.name,
              'name',
              'flowControlWindow',
            ),
          ),
        );
      }
    });

    test('accepts the bounds of flowControlWindow', () async {
      for (final int value in <int>[1, 0x7fffffff]) {
        final ClientChannelBase channel = createGrpcChannel(
          _local(9399),
          GrpcChannelOptions(
            maxInboundMessageBytes: 1,
            flowControlWindow: value,
          ),
        );
        await channel.terminate();
      }
    });
  });

  group('GrpcTarget', () {
    test('refuses an empty host and a port outside 1 to 65535', () {
      expect(
        () => GrpcTarget(host: '', port: 1, secure: false),
        throwsArgumentError,
      );
      for (final int port in <int>[0, -1, 65536]) {
        expect(
          () => GrpcTarget(host: 'h.example.test', port: port, secure: false),
          throwsArgumentError,
        );
      }
      expect(GrpcTarget(host: 'h', port: 1, secure: false).port, 1);
      expect(GrpcTarget(host: 'h', port: 65535, secure: true).port, 65535);
    });

    test('the emulator target is plaintext', () {
      final GrpcTarget target = GrpcTarget.emulator(
        EmulatorHost('127.0.0.1', 9399),
      );

      expect(target.secure, isFalse);
      expect(target.origin, Uri.parse('http://127.0.0.1:9399'));
      expect(target.toString(), 'GrpcTarget(127.0.0.1:9399, secure: false)');
    });
  });

  group('a local h2c server', () {
    late Server server;
    late GrpcCaller caller;

    setUp(() async {
      server = Server.create(services: <Service>[_EchoService()]);
      await server.serve(address: InternetAddress.loopbackIPv4, port: 0);
    });

    tearDown(() async {
      await caller.shutdown();
      await server.shutdown();
    });

    test('a plaintext channel with the defaults makes calls', () async {
      caller = GrpcCaller(
        _local(server.port!),
        options: GrpcChannelOptions(maxInboundMessageBytes: 1 << 20),
      );

      final List<StringValue> first = await _call(caller).toList();
      final List<StringValue> second = await _call(caller).toList();

      expect(first.single.value, 'hello');
      expect(second.single.value, 'hello');
    });

    test('the window of the HTTP/2 default works too', () async {
      caller = GrpcCaller.test(
        _local(server.port!),
        createGrpcChannel(
          _local(server.port!),
          GrpcChannelOptions(
            maxInboundMessageBytes: 1 << 20,
            flowControlWindow: 65535,
          ),
        ),
      );

      final List<StringValue> responses = await _call(caller).toList();

      expect(responses.single.value, 'hello');
    });

    test(
      'a response larger than the default window of 64 KiB is received',
      () async {
        caller = GrpcCaller(
          _local(server.port!),
          options: GrpcChannelOptions(maxInboundMessageBytes: 1 << 20),
        );
        final String big = 'b' * (300 * 1024);

        final List<StringValue> responses = await caller
            .startCall(
              echo,
              Stream<StringValue>.value(StringValue(value: big)),
              tokens: fakeRequestTokens(origin: caller.target.origin),
              auth: AuthHeaderStyle.firebaseAuthToken,
              timeout: const Duration(seconds: 30),
            )
            .toList();

        expect(responses.single.value, big);
      },
    );
  });

  group('keepalive', () {
    const Duration pingInterval = Duration(milliseconds: 100);
    const Duration pingTimeout = Duration(milliseconds: 200);

    late RawH2Server server;
    late GrpcCaller caller;
    StreamSubscription<StringValue>? subscription;

    /// A server that answers every request with headers and then nothing more, so the call stays
    /// open.
    Future<void> start({required bool answerPings}) async {
      server = await RawH2Server.start(
        (RawStream stream) => stream.sendHeaders(),
        answerPings: answerPings,
      );
      final GrpcTarget target = _local(server.port);
      caller = GrpcCaller.test(
        target,
        createGrpcChannel(
          target,
          GrpcChannelOptions(
            maxInboundMessageBytes: 1 << 20,
            keepAlivePingInterval: pingInterval,
            keepAliveTimeout: pingTimeout,
          ),
        ),
      );
    }

    tearDown(() async {
      await subscription?.cancel();
      subscription = null;
      await caller.shutdown();
      await server.close();
    });

    test('pings are sent while a call is open, and an answered ping keeps the '
        'connection', () async {
      await start(answerPings: true);

      Object? failure;
      subscription = _call(
        caller,
      ).listen((StringValue _) {}, onError: (Object error) => failure = error);
      await _waitFor(() => server.pingsReceived >= 3, 'three pings arrived');
      await Future<void>.delayed(pingTimeout * 3);

      expect(failure, isNull);
      expect(server.connections, 1);
    });

    test('a ping left unanswered terminates the connection and fails the call', () async {
      await start(answerPings: false);

      final Completer<Object> failure = Completer<Object>();
      final Stopwatch stopwatch = Stopwatch()..start();
      subscription = _call(
        caller,
      ).listen((StringValue _) {}, onError: failure.complete);

      final Object error = await failure.future.timeout(
        const Duration(seconds: 10),
      );

      expect(server.pingsReceived, greaterThanOrEqualTo(1));
      expect(error, isA<GrpcError>());
      // grpc 5.2.0 reports the loss as UNAVAILABLE or as UNKNOWN, by where the call was; either
      // way it is a status the client made (the shared constant empty trailer map), which
      // firebase_data_connect_dart's GrpcTransport turns into `unavailable` (its
      // test/grpc_errors_test.dart: "a keepalive timeout mid-call fails unavailable").
      final GrpcError grpcError = error as GrpcError;
      expect(<int>[
        StatusCode.unavailable,
        StatusCode.unknown,
      ], contains(grpcError.code));
      expect(
        identical(grpcError.trailers, const <String, String>{}),
        isTrue,
        reason:
            'the keepalive failure is made by the client, not sent by a server',
      );
      expect(stopwatch.elapsed, greaterThanOrEqualTo(pingTimeout));
    });

    test('no ping is sent without an open call', () async {
      await start(answerPings: true);

      // A call that ends at its deadline opens the connection, then leaves it idle.
      final Completer<void> ended = Completer<void>();
      subscription = _call(
        caller,
        timeout: const Duration(milliseconds: 50),
      ).listen((StringValue _) {}, onError: (Object _) => ended.complete());
      await ended.future.timeout(const Duration(seconds: 10));
      final int pingsAtEnd = server.pingsReceived;

      await Future<void>.delayed(pingInterval * 5);

      expect(server.pingsReceived, pingsAtEnd);
    });
  });

  group('connect timeout', () {
    late RawH2Server server;
    late GrpcCaller caller;

    test('a server that never answers the TLS handshake fails the call '
        'after the connect timeout, not at the deadline', () async {
      const Duration connectTimeout = Duration(milliseconds: 300);
      server = await RawH2Server.start((RawStream _) {}, silent: true);
      final GrpcTarget target = GrpcTarget(
        host: '127.0.0.1',
        port: server.port,
        secure: true,
      );
      caller = GrpcCaller.test(
        target,
        createGrpcChannel(
          target,
          GrpcChannelOptions(
            maxInboundMessageBytes: 1 << 20,
            connectTimeout: connectTimeout,
          ),
        ),
      );

      final Stopwatch stopwatch = Stopwatch()..start();
      final List<Object> errors = <Object>[];
      await _call(
        caller,
      ).handleError(errors.add).toList().timeout(const Duration(seconds: 10));

      expect(server.connections, greaterThanOrEqualTo(1));
      expect(errors, hasLength(1));
      expect(
        errors.single,
        isA<GrpcError>().having(
          (GrpcError e) => e.code,
          'code',
          StatusCode.unavailable,
        ),
      );
      expect(stopwatch.elapsed, greaterThanOrEqualTo(connectTimeout));
    });

    tearDown(() async {
      await caller.shutdown();
      await server.close();
    });

    test('a server that never completes the HTTP/2 handshake fails the call '
        'after the connect timeout, not at the deadline', () async {
      const Duration connectTimeout = Duration(milliseconds: 300);
      server = await RawH2Server.start((RawStream _) {}, silent: true);
      final GrpcTarget target = _local(server.port);
      caller = GrpcCaller.test(
        target,
        createGrpcChannel(
          target,
          GrpcChannelOptions(
            maxInboundMessageBytes: 1 << 20,
            connectTimeout: connectTimeout,
          ),
        ),
      );

      final Stopwatch stopwatch = Stopwatch()..start();
      final List<Object> errors = <Object>[];
      await _call(
        caller,
      ).handleError(errors.add).toList().timeout(const Duration(seconds: 10));

      expect(server.connections, greaterThanOrEqualTo(1));
      expect(errors, hasLength(1));
      expect(
        errors.single,
        isA<GrpcError>().having(
          (GrpcError e) => e.code,
          'code',
          StatusCode.unavailable,
        ),
      );
      expect(stopwatch.elapsed, greaterThanOrEqualTo(connectTimeout));
    });
  });

  group('timeline', () {
    test('with isTimelineLoggingEnabled, no timeline event records the token '
        'headers, the request or the response; the stock channel records its '
        'metadata and data (control)', () async {
      final Directory temp = await Directory.systemTemp.createTemp(
        'grpc_timeline_',
      );
      addTearDown(() => temp.delete(recursive: true));
      final File probe = File('${temp.path}/probe.dart')
        ..writeAsStringSync(_timelineProbe);
      final String timeline = '${temp.path}/timeline.json';
      final String packages = findUp('.dart_tool/package_config.json').path;
      const String controlMarker = 'FAKE-TIMELINE-CONTROL-MARKER';
      const String authMarker = 'FAKE-TIMELINE-AUTH-MARKER';
      const String appCheckMarker = 'FAKE-TIMELINE-APPCHECK-MARKER';
      const String requestMarker = 'FAKE-TIMELINE-REQUEST-MARKER';
      const String responseMarker = 'FAKE-TIMELINE-RESPONSE-MARKER';

      final ProcessResult result =
          await Process.run(Platform.resolvedExecutable, <String>[
            '--packages=$packages',
            '--timeline_streams=Dart',
            '--timeline_recorder=file:$timeline',
            probe.path,
            controlMarker,
            authMarker,
            appCheckMarker,
            requestMarker,
            responseMarker,
          ]).timeout(const Duration(minutes: 2));

      expect(
        result.exitCode,
        0,
        reason: 'probe failed:\n${result.stdout}\n${result.stderr}',
      );
      expect(result.stdout, contains('probe-ok'));
      final String events = File(timeline).readAsStringSync();
      expect(
        events,
        contains(controlMarker),
        reason:
            'control: the stock channel records its metadata; without it this test cannot see '
            'a token on the timeline',
      );
      expect(
        events,
        contains('control-data:$controlMarker'),
        reason:
            'control: the stock channel records the messages of a call; without it this test '
            'cannot see a request or a response on the timeline',
      );
      expect(events, isNot(contains(authMarker)));
      expect(events, isNot(contains(appCheckMarker)));
      expect(events, isNot(contains(requestMarker)));
      expect(events, isNot(contains(responseMarker)));
    }, timeout: const Timeout(Duration(minutes: 3)));
  });
}

/// Run in a child VM with the timeline recorded to a file. Arguments: the control marker, the
/// Auth token, the App Check token, the request marker and the response marker (all fake). Makes
/// one call through a stock `ClientChannel` whose metadata and request hold the control marker
/// (echoed back), then one through `GrpcCaller` with the tokens whose request holds the request
/// marker and whose response holds the response marker, and prints `probe-ok` when both answered
/// as expected.
const String _timelineProbe = r'''
import 'dart:io';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:_firebase_transport_dart/testing.dart';
import 'package:_firebase_transport_grpc_dart/_firebase_transport_grpc_dart.dart';
import 'package:grpc/grpc.dart';
import 'package:protobuf/well_known_types/google/protobuf/wrappers.pb.dart';

/// Echoes a control request; answers any other request with [responseMarker] alone.
class EchoService extends Service {
  EchoService(String responseMarker) {
    $addMethod(ServiceMethod<StringValue, StringValue>(
      'Echo',
      (ServiceCall call, Stream<StringValue> requests) => requests.map(
        (StringValue request) => request.value.startsWith('control-data:')
            ? request
            : StringValue(value: responseMarker),
      ),
      true,
      true,
      StringValue.fromBuffer,
      (StringValue value) => value.writeToBuffer(),
    ));
  }

  @override
  String get $name => 'test.Timeline';
}

Future<void> main(List<String> args) async {
  isTimelineLoggingEnabled = true;
  final Server server = Server.create(services: <Service>[EchoService(args[4])]);
  await server.serve(address: InternetAddress.loopbackIPv4, port: 0);
  final int port = server.port!;

  final ClientChannel control = ClientChannel(
    '127.0.0.1',
    port: port,
    options: const ChannelOptions(credentials: ChannelCredentials.insecure()),
  );
  final List<StringValue> controlResponses = await Client(control)
      .$createStreamingCall(
        ClientMethod<StringValue, StringValue>(
          '/test.Timeline/Echo',
          (StringValue value) => value.writeToBuffer(),
          StringValue.fromBuffer,
        ),
        Stream<StringValue>.value(StringValue(value: 'control-data:${args[0]}')),
        options: CallOptions(metadata: <String, String>{'x-control': args[0]}),
      )
      .toList();
  await control.shutdown();

  final GrpcTarget target = GrpcTarget(host: '127.0.0.1', port: port, secure: false);
  final GrpcCaller caller = GrpcCaller(
    target,
    options: const GrpcChannelOptions(maxInboundMessageBytes: 1 << 20),
  );
  final List<StringValue> responses = await caller
      .startCall(
        const RpcMethod<StringValue, StringValue>('/test.Timeline/Echo', StringValue.new),
        Stream<StringValue>.value(StringValue(value: args[3])),
        tokens: fakeRequestTokens(
          origin: target.origin,
          authToken: args[1],
          appCheckToken: args[2],
        ),
        auth: AuthHeaderStyle.firebaseAuthToken,
        timeout: const Duration(seconds: 20),
      )
      .toList();
  await caller.shutdown();
  await server.shutdown();

  final bool ok = controlResponses.length == 1 &&
      controlResponses.single.value == 'control-data:${args[0]}' &&
      responses.length == 1 &&
      responses.single.value == args[4];
  stdout.writeln(ok ? 'probe-ok' : 'probe-failed');
}
''';
