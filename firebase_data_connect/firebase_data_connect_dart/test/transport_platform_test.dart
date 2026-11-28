// The transport factory picks the transport at compile time (spec 5.3, 5.15): gRPC on the VM, REST
// on the web. The test file compiles on both and tells them apart by what the interface promises:
// `tokenUrl` is the origin of the channel on the VM and the request URL on the web.
import 'package:firebase_data_connect_dart/src/api/connector_config.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:firebase_data_connect_dart/src/transport/transport_factory.dart';
import 'package:test/test.dart';

/// True in a browser (dart2js and dart2wasm), false on the VM.
const bool _isWeb = bool.fromEnvironment('dart.library.js_interop');

const String _resource =
    'projects/demo-test/locations/us-central1/services/test-service/connectors/test-connector';

TransportConfig _config({bool secure = false}) => TransportConfig(
  host: '127.0.0.1',
  port: 9499,
  secure: secure,
  connectorResourceName: _resource,
  location: 'us-central1',
  projectId: 'demo-test',
  serviceId: 'test-service',
  appId: '1:1234567890:web:transportplatform',
  apiKey: 'fake-api-key',
  callerSdkType: CallerSdkType.base,
);

void main() {
  late OperationTransport transport;

  setUp(() {
    transport = createTransport(_config());
  });

  tearDown(() => transport.close());

  test('the factory builds the transport of the platform', () {
    if (_isWeb) {
      expect(
        transport.tokenUrl(OperationKind.query).path,
        '/v1/$_resource:executeQuery',
        reason: 'on the web the transport is RestTransport',
      );
    } else {
      expect('${transport.runtimeType}', 'GrpcTransport');
    }
  });

  test('tokens are asked for the destination the transport sends to', () {
    final Uri query = transport.tokenUrl(OperationKind.query);
    final Uri mutation = transport.tokenUrl(OperationKind.mutation);
    expect(query.scheme, 'http');
    expect(query.host, '127.0.0.1');
    expect(query.port, 9499);
    if (_isWeb) {
      expect(query.path, endsWith(':executeQuery'));
      expect(mutation.path, endsWith(':executeMutation'));
      expect(
        query.hasQuery,
        isFalse,
        reason: 'the API key never reaches the token URL',
      );
    } else {
      expect(query, _config().origin);
      expect(mutation, _config().origin);
    }
  });

  test('TLS in the target gives an https destination', () async {
    final OperationTransport secure = createTransport(_config(secure: true));
    addTearDown(secure.close);
    expect(secure.tokenUrl(OperationKind.query).scheme, 'https');
  });
}
