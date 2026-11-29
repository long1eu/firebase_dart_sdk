import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:test/test.dart';

void main() {
  test('SseEvent with equal data is equal', () {
    expect(const SseEvent('a'), const SseEvent('a'));
    expect(const SseEvent('a').hashCode, const SseEvent('a').hashCode);
    expect(const SseEvent('a'), isNot(const SseEvent('b')));
  });

  test('SseEvent.toString leaves the data out', () {
    expect(const SseEvent('secret').toString(), isNot(contains('secret')));
  });
}
