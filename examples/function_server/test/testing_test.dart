// The fake of the tests of a handler behaves as the server does.
import 'dart:typed_data';

import 'package:function_server/testing.dart';
import 'package:test/test.dart';

void main() {
  test('the head', () {
    final FakeExchange x = FakeExchange(
      method: 'GET',
      path: '/a',
      rawQuery: 'b=c&b=d',
      headers: <String, List<String>>{
        'one': <String>['1'],
        'two': <String>['1', '2'],
      },
    );
    expect((x.method, x.path, x.rawQuery), ('GET', '/a', 'b=c&b=d'));
    expect(x.query, <String, List<String>>{
      'b': <String>['c', 'd'],
    });
    expect(FakeExchange(rawQuery: 'a=%ff').query, isNull);
    expect(x.header('one').single, '1');
    expect((x.header('two').isRepeated, x.header('two').single), (true, null));
    expect(x.header('none').isPresent, isFalse);
  });
  test('a body: whole, too large, declared too large', () async {
    expect((await FakeExchange(body: <int>[1, 2]).read()).bytes, <int>[1, 2]);
    expect(
      (await FakeExchange(body: <int>[1, 2], bodyCap: 1).read()).refusal,
      413,
    );
    final FakeExchange declared = FakeExchange(body: null, contentLength: 9000);
    expect(declared.declaresTooMuch, isTrue);
    expect((await declared.read()).refusal, 413);
  });
  test('read: once, and it waits for the body', () async {
    final FakeExchange x = FakeExchange(body: null);
    final Future<Body> read = x.read();
    expect(x.read, throwsStateError);
    x.finishBody(Body.whole(Uint8List(3)));
    expect((await read).bytes, hasLength(3));
    final FakeExchange late = FakeExchange(body: null)
      ..finishBody(const Body.refused(408));
    final Body refused = await late.read();
    expect(refused.refusal, 408);
    expect(() => refused.bytes, throwsStateError);
  });
  test(
    'end: over, no time left, every callback, and the read is refused',
    () async {
      final FakeExchange x = FakeExchange(body: null);
      final List<int> calls = <int>[];
      x.whenOver(() => calls.add(1));
      final void Function() remove = x.whenOver(() => calls.add(2));
      x.whenOver(() => throw StateError('x'));
      x.whenOver(() => calls.add(3));
      x.whenBodyOver(() => calls.add(4));
      remove();
      final Future<Body> read = x.read();
      x.end();
      expect((x.over, x.left), (true, Duration.zero));
      expect(calls, <int>[1, 3, 4]);
      expect(x.failed.single, isStateError);
      expect((await read).refusal, 504);
      x.whenOver(() => calls.add(5));
      x.whenBodyOver(() => calls.add(6));
      expect(calls, <int>[1, 3, 4, 5, 6]);
      expect((await (FakeExchange()..end()).read()).refusal, 504);
    },
  );
  test('a callback may take back a later one, or itself', () {
    final FakeExchange x = FakeExchange();
    final List<int> calls = <int>[];
    late final void Function() second;
    late final void Function() first;
    first = x.whenOver(() {
      calls.add(1);
      first();
      second();
    });
    second = x.whenOver(() => calls.add(2));
    x.end();
    expect(calls, <int>[1]);
  });
}
