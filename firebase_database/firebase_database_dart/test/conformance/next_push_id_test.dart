// Ported from the iOS SDK, FirebaseDatabase/Tests/Unit/FNextPushIdTest.m (firebase-ios-sdk cef246fea,
// Apache-2.0). Its successor and predecessor tests are left out: this client has no such functions, since
// startAfter and endBefore are exclusive bounds here and not the neighbour of a key.
import 'dart:math';

import 'package:firebase_database_dart/src/core/util/push_id.dart';
import 'package:test/test.dart';

void main() {
  test('push ids of one timestamp are unique', () {
    // iOS: 1000 concurrent calls with the same timestamp.
    final generator = PushIdGenerator(
      nowMillis: () => 12345,
      random: Random(1),
    );
    final ids = {for (var i = 0; i < 1000; i++) generator.next()};
    expect(ids, hasLength(1000));
  });

  test('push id has 20 characters', () {
    final generator = PushIdGenerator(
      nowMillis: () => 12345,
      random: Random(1),
    );
    expect(generator.next(), hasLength(20));
  });

  test(
    'a generation error does not block later calls',
    () {},
    skip:
        'iOS throws for a negative timestamp; PushIdGenerator takes nowMillis with no documented error case',
  );
}
