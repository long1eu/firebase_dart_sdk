import 'dart:async';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:test/test.dart';

import 'sse_cases.dart';

/// The text `sse_cases.dart` uses for an event or for the error that ended the stream.
String _describe(Object item) {
  return switch (item) {
    SseEvent(:final String data) => 'event:$data',
    SseMalformed() => 'malformed',
    SseEventTooLarge() => 'event-too-large',
    SseStreamTooLarge() => 'stream-too-large',
    _ => 'other:$item',
  };
}

/// What the decoder gives for [chunks]: its events and errors in order, and whether the stream
/// ended.
Future<({List<String> items, bool done})> _decode(
  Iterable<List<int>> chunks, {
  required int maxEventBytes,
  required int maxStreamBytes,
}) async {
  final List<String> items = <String>[];
  final Completer<void> done = Completer<void>();
  Stream<List<int>>.fromIterable(chunks)
      .transform(
        SseDecoder(
          maxEventBytes: maxEventBytes,
          maxStreamBytes: maxStreamBytes,
        ),
      )
      .listen(
        (SseEvent event) => items.add(_describe(event)),
        onError: (Object error) => items.add(_describe(error)),
        onDone: done.complete,
      );
  await done.future;
  return (items: items, done: done.isCompleted);
}

void main() {
  for (final SseCase sseCase in sseCases) {
    test(sseCase.name, () async {
      final result = await _decode(
        sseCase.chunks,
        maxEventBytes: sseCaseMaxEventBytes,
        maxStreamBytes: sseCaseMaxStreamBytes,
      );

      expect(result.items, sseCase.expected);
    });
  }

  // The names §8.1 row 7 cites.
  test('caps stop the decoder', () async {
    final events = await _decode(
      <List<int>>[
        'data: ab\n\ndata: abc'.codeUnits,
        '\n\ndata: x\n\n'.codeUnits,
      ],
      maxEventBytes: 8,
      maxStreamBytes: 64,
    );
    expect(events.items, <String>['event:ab', 'event-too-large']);

    final stream = await _decode(
      <List<int>>['data: a\n\ndata: b\n\n'.codeUnits, 'data: c\n\n'.codeUnits],
      maxEventBytes: 64,
      maxStreamBytes: 12,
    );
    expect(stream.items, <String>['event:a', 'stream-too-large']);
  });

  test('a cut body ends in a truncated malformed error', () async {
    for (final String body in <String>[
      'data: a',
      'data: a\n',
      'data: a\ndata: b',
    ]) {
      final result = await _decode(
        <List<int>>[body.codeUnits],
        maxEventBytes: 64,
        maxStreamBytes: 128,
      );
      expect(result.items, <String>['malformed'], reason: body);
    }
    final split = await _decode(
      <List<int>>[
        <int>[...'data: '.codeUnits, 0xe2, 0x82],
      ],
      maxEventBytes: 64,
      maxStreamBytes: 128,
    );
    expect(split.items, <String>['malformed']);
  });

  test('the error says whether the body was truncated', () async {
    final truncated = await Stream<List<int>>.value('data: a'.codeUnits)
        .transform(SseDecoder(maxEventBytes: 64, maxStreamBytes: 128))
        .toList()
        .then<Object?>((_) => null, onError: (Object e) => e);
    expect(truncated, const SseMalformed(truncated: true));
    final invalid = await Stream<List<int>>.value(<int>[0xff])
        .transform(SseDecoder(maxEventBytes: 64, maxStreamBytes: 128))
        .toList()
        .then<Object?>((_) => null, onError: (Object e) => e);
    expect(invalid, const SseMalformed());
  });

  test('every decoder error is a TransportError and a SseException', () async {
    final result = await Stream<List<int>>.value(<int>[0xff])
        .transform(SseDecoder(maxEventBytes: 64, maxStreamBytes: 128))
        .toList()
        .then<Object?>((_) => null, onError: (Object e) => e);
    expect(result, isA<SseException>());
    expect(result, isA<TransportError>());
    expect(rpcStatusOfFailure(result!), RpcStatus.internal);
  });

  test('ArgumentError for maxEventBytes of 0 or less', () {
    for (final int cap in <int>[0, -1]) {
      expect(
        () => SseDecoder(maxEventBytes: cap, maxStreamBytes: 10),
        throwsA(
          isA<ArgumentError>()
              .having((ArgumentError e) => e.name, 'name', 'maxEventBytes')
              .having((ArgumentError e) => e.invalidValue, 'invalidValue', cap),
        ),
      );
    }
  });

  test('ArgumentError for maxStreamBytes of 0 or less', () {
    for (final int cap in <int>[0, -1]) {
      expect(
        () => SseDecoder(maxEventBytes: 10, maxStreamBytes: cap),
        throwsA(
          isA<ArgumentError>()
              .having((ArgumentError e) => e.name, 'name', 'maxStreamBytes')
              .having((ArgumentError e) => e.invalidValue, 'invalidValue', cap),
        ),
      );
    }
  });

  test('caps of 1 are accepted', () async {
    final result = await _decode(
      <List<int>>[
        <int>[0x0a],
        <int>[0x0a],
      ],
      maxEventBytes: 1,
      maxStreamBytes: 1,
    );

    expect(result.items, <String>['stream-too-large']);
  });

  test('an error ends the stream and cancels the body', () async {
    bool cancelled = false;
    final StreamController<List<int>> body = StreamController<List<int>>(
      onCancel: () => cancelled = true,
    );
    final List<String> items = <String>[];
    final Completer<void> done = Completer<void>();
    body.stream
        .transform(SseDecoder(maxEventBytes: 32, maxStreamBytes: 128))
        .listen(
          (SseEvent event) => items.add(_describe(event)),
          onError: (Object error) => items.add(_describe(error)),
          onDone: done.complete,
        );

    body.add(<int>[...'data: a\n\n'.codeUnits, 0xff]);
    await done.future;
    body.add('data: b\n\n'.codeUnits);

    expect(items, <String>['event:a', 'malformed']);
    expect(cancelled, isTrue);
  });

  test('pausing the subscription pauses the body', () async {
    final StreamController<List<int>> body = StreamController<List<int>>();
    final List<String> items = <String>[];
    final StreamSubscription<SseEvent> subscription = body.stream
        .transform(SseDecoder(maxEventBytes: 32, maxStreamBytes: 128))
        .listen((SseEvent event) => items.add(_describe(event)));

    body.add('data: a\n\n'.codeUnits);
    await Future<void>.delayed(Duration.zero);
    subscription.pause();
    body.add('data: b\n\n'.codeUnits);
    await Future<void>.delayed(Duration.zero);
    expect(items, <String>['event:a']);

    subscription.resume();
    await Future<void>.delayed(Duration.zero);
    expect(items, <String>['event:a', 'event:b']);
    await subscription.cancel();
    unawaited(body.close());
  });

  test('an error of the body is passed on as it is', () async {
    final StreamController<List<int>> body = StreamController<List<int>>();
    final List<Object> errors = <Object>[];
    final Completer<void> done = Completer<void>();
    body.stream
        .transform(SseDecoder(maxEventBytes: 32, maxStreamBytes: 128))
        .listen(
          (_) {},
          onError: (Object error) => errors.add(error),
          onDone: done.complete,
        );

    body.addError(TimeoutException('idle'));
    unawaited(body.close());
    await done.future;

    expect(errors, hasLength(1));
    expect(errors.single, isA<TimeoutException>());
  });

  test('cancelling the subscription cancels the body at once', () async {
    bool cancelled = false;
    final StreamController<List<int>> body = StreamController<List<int>>(
      onCancel: () => cancelled = true,
    );
    final StreamSubscription<SseEvent> subscription = body.stream
        .transform(SseDecoder(maxEventBytes: 32, maxStreamBytes: 128))
        .listen((_) {});

    body.add('data: a'.codeUnits);
    await Future<void>.delayed(Duration.zero);
    expect(cancelled, isFalse);

    await subscription.cancel();

    expect(cancelled, isTrue);
  });
}
