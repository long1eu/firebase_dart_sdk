/// Push id generation. JS: `core/util/NextPushId.ts`; Android: `core/utilities/PushIdGenerator.java`.
library;

import 'dart:math';

/// The 64 characters of push ids, in ascending ASCII order.
const String pushChars =
    '-0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ_abcdefghijklmnopqrstuvwxyz';

/// Generates chronologically ordered push ids: 8 characters of time and 12 random characters;
/// within one millisecond the random part of the previous id is incremented with carry.
final class PushIdGenerator {
  /// Creates a generator reading the (server) time from [nowMillis] and randomness from [random].
  PushIdGenerator({required this.nowMillis, required this.random});

  /// The server time in milliseconds since the epoch.
  final int Function() nowMillis;

  /// The random source.
  final Random random;

  int? _lastPushTime;
  final List<int> _lastRandChars = List<int>.filled(12, 0);

  /// Returns the next push id.
  ///
  /// Throws [StateError] when the time does not fit in 8 characters (48 bits).
  String next() {
    int now = nowMillis();
    final bool duplicateTime = now == _lastPushTime;
    _lastPushTime = now;

    final List<int> units = List<int>.filled(20, 0);
    for (int i = 7; i >= 0; i--) {
      units[i] = pushChars.codeUnitAt(now % 64);
      now = now ~/ 64;
    }
    if (now != 0) {
      throw StateError('Cannot generate a push id for this time.');
    }

    if (!duplicateTime) {
      for (int i = 0; i < 12; i++) {
        _lastRandChars[i] = random.nextInt(64);
      }
    } else {
      // Same millisecond: the previous random part plus one.
      int i = 11;
      for (; i >= 0 && _lastRandChars[i] == 63; i--) {
        _lastRandChars[i] = 0;
      }
      if (i >= 0) {
        _lastRandChars[i]++;
      }
    }
    for (int i = 0; i < 12; i++) {
      units[8 + i] = pushChars.codeUnitAt(_lastRandChars[i]);
    }
    return String.fromCharCodes(units);
  }
}
