import 'package:_firebase_transport_grpc_dart/_firebase_transport_grpc_dart.dart';
import 'package:test/test.dart';

void main() {
  test('GrpcTarget compares by host, port and secure', () {
    final GrpcTarget a = GrpcTarget(host: 'h', port: 443, secure: true);
    final GrpcTarget b = GrpcTarget(host: 'h', port: 443, secure: true);
    expect(a, b);
    expect(a.hashCode, b.hashCode);
    expect(a, isNot(GrpcTarget(host: 'h', port: 443, secure: false)));
    expect(a, isNot(GrpcTarget(host: 'h', port: 444, secure: true)));
    expect(a, isNot(GrpcTarget(host: 'i', port: 443, secure: true)));
  });

  test('InboundLimitExceeded compares by limit and announced', () {
    const InboundLimitExceeded a = InboundLimitExceeded(limit: 1, announced: 2);
    expect(a, const InboundLimitExceeded(limit: 1, announced: 2));
    expect(
      a.hashCode,
      const InboundLimitExceeded(limit: 1, announced: 2).hashCode,
    );
    expect(a, isNot(const InboundLimitExceeded(limit: 1, announced: 3)));
  });

  test('GrpcChannelOptions compares by every field', () {
    const GrpcChannelOptions a = GrpcChannelOptions(maxInboundMessageBytes: 1);
    expect(a, const GrpcChannelOptions(maxInboundMessageBytes: 1));
    expect(
      a.hashCode,
      const GrpcChannelOptions(maxInboundMessageBytes: 1).hashCode,
    );
    expect(a, isNot(const GrpcChannelOptions(maxInboundMessageBytes: 2)));
    expect(
      a,
      isNot(
        const GrpcChannelOptions(
          maxInboundMessageBytes: 1,
          connectTimeout: Duration(seconds: 1),
        ),
      ),
    );
    expect(
      a,
      isNot(
        const GrpcChannelOptions(
          maxInboundMessageBytes: 1,
          flowControlWindow: 2,
        ),
      ),
    );
  });
}
