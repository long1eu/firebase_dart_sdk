import 'dart:convert';
import 'dart:math';

const String _unreserved =
    'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~';

/// The largest multiple of the alphabet's size (66) that a byte can hold: 3 * 66. A byte at or
/// above it is drawn again, so that every character is equally likely.
const int _unbiasedBytes = 256 - 256 % 66;

/// [length] characters of the unreserved set of RFC 3986 (`A-Z a-z 0-9 - . _ ~`, the code verifier
/// alphabet of RFC 7636) from [Random.secure]: a state, a PKCE code verifier, a raw nonce, a
/// one-time path.
///
/// Every character is equally likely (bytes that would favour the first characters of the alphabet
/// are drawn again), so each carries log2(66) = 6.04 bits: 43 characters (the default, and the
/// shortest code verifier RFC 7636 allows) carry 259 bits, 22 carry 132. Use at least 22 for a
/// value that has to be unguessable.
///
/// Throws a [RangeError] when [length] is negative, and an [UnsupportedError] where the platform
/// has no secure random source.
String randomUnreservedString([int length = 43]) =>
    unreservedStringFrom(Random.secure(), length);

/// [randomUnreservedString] with the source of the bytes as a parameter, for the tests. Not
/// exported.
String unreservedStringFrom(Random random, int length) {
  RangeError.checkNotNegative(length, 'length');
  final List<int> codeUnits = List<int>.filled(length, 0);
  for (int i = 0; i < length; i++) {
    int byte;
    do {
      // 256 is a power of two, so a byte is uniform whatever nextInt does for other ranges.
      byte = random.nextInt(256);
    } while (byte >= _unbiasedBytes);
    codeUnits[i] = _unreserved.codeUnitAt(byte % _unreserved.length);
  }
  return String.fromCharCodes(codeUnits);
}

/// 128 random bits, base64url without padding: a nonce for a content security policy.
String randomNonce() {
  final Random random = Random.secure();
  return base64Url
      .encode(List<int>.generate(16, (_) => random.nextInt(256)))
      .replaceAll('=', '');
}

/// Whether [received] equals [expected], compared without an early exit: the time taken tells
/// neither whether the values match, nor where they first differ, nor whether their lengths
/// differ. Use it to compare a value that arrived from outside (a `state`, a path, the `nonce`
/// claim of an ID token) with the secret it should equal.
///
/// Pass the value from outside first. The loop runs once for each code unit of [received], so the
/// time depends on the length of [received] only, which whoever sent it knows already. With the
/// arguments the other way round the result is the same, but the time then follows the length of
/// the secret. Values of different lengths are never equal.
///
/// This is as constant as Dart allows: there is no early return and no branch on the content, but
/// the compiler and the garbage collector are not under the function's control. Do not use it to
/// compare passwords or other low-entropy secrets a remote party can try many times; compare
/// digests or MACs of them instead.
bool constantTimeEquals(String received, String expected) =>
    constantTimeCodeUnitsEqual(received.codeUnits, expected.codeUnits);

/// [constantTimeEquals] on code units, so that a test can count the reads. Not exported.
bool constantTimeCodeUnitsEqual(List<int> received, List<int> expected) {
  final int receivedLength = received.length;
  final int expectedLength = expected.length;
  int difference = receivedLength ^ expectedLength;
  // With nothing to compare against, compare against one zero: the lengths differ already (or
  // both are empty and the loop does not run).
  final List<int> against = expectedLength == 0 ? const <int>[0] : expected;
  final int wrap = against.length;
  for (int i = 0; i < receivedLength; i++) {
    difference |= received[i] ^ against[i % wrap];
  }
  return difference == 0;
}
