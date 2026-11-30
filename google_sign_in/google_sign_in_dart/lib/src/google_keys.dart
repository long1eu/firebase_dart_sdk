// Google's signing keys for the endpoint mode, fetched directly from Google
// and kept in memory for as long as its Cache-Control allows. Not exported.

import 'dart:async';

import 'token_client.dart';

/// The shortest time a fetched key set is kept.
const Duration minKeyCacheAge = Duration(minutes: 5);

/// The longest time a fetched key set is kept.
const Duration maxKeyCacheAge = Duration(days: 1);

/// The shortest time between two fetches that a token naming an unknown key
/// can cause: a run of tokens with random `kid`s costs one fetch a minute.
const Duration minKeyRefetchInterval = Duration(minutes: 1);

/// Google's JWK Set, cached by its `max-age` (at least 5 minutes, at most a
/// day). Used only in endpoint mode, where the ID token came through a relay
/// and its signature is verified.
///
/// One fetch at a time: callers that ask while a fetch is under way share it,
/// each within its own timeout.
final class GoogleSigningKeyCache {
  /// A cache that fetches with the given token client. [now] is the clock,
  /// for tests.
  GoogleSigningKeyCache(this._client, {DateTime Function()? now})
    : _now = now ?? DateTime.now;

  final GoogleTokenClient _client;
  final DateTime Function() _now;
  List<Map<String, Object?>>? _keys;
  DateTime? _expires;
  DateTime? _fetchedAt;
  Future<List<Map<String, Object?>>>? _inFlight;

  /// The keys within [timeout] (what is left of the sign-in run, or of the
  /// refresh):
  ///
  /// * from the cache while it is fresh and [refetch] is false;
  /// * with [refetch] (the token names a key the set lacks), fetched again,
  ///   unless the last fetch is less than [minKeyRefetchInterval] old: then
  ///   the cached set, fresh or not.
  ///
  /// Throws a `TokenClientException` when they cannot be fetched.
  Future<List<Map<String, Object?>>> keys({
    required bool refetch,
    required Duration timeout,
  }) {
    final DateTime now = _now();
    final List<Map<String, Object?>>? cached = _keys;
    if (cached != null) {
      final bool fresh = now.isBefore(_expires!);
      final bool recent = now.difference(_fetchedAt!) < minKeyRefetchInterval;
      if ((!refetch && fresh) || (refetch && recent)) {
        return Future<List<Map<String, Object?>>>.value(cached);
      }
    }
    final Future<List<Map<String, Object?>>> fetch = _inFlight ??= _fetch(
      timeout,
    ).whenComplete(() => _inFlight = null);
    return fetch.timeout(
      timeout,
      onTimeout: () =>
          throw const TokenClientException(TokenClientFailure.timeout),
    );
  }

  Future<List<Map<String, Object?>>> _fetch(Duration timeout) async {
    final SigningKeySet set = await _client.signingKeys(timeout: timeout);
    final DateTime now = _now();
    Duration age = set.maxAge ?? minKeyCacheAge;
    if (age < minKeyCacheAge) {
      age = minKeyCacheAge;
    } else if (age > maxKeyCacheAge) {
      age = maxKeyCacheAge;
    }
    _keys = set.keys;
    _fetchedAt = now;
    _expires = now.add(age);
    return set.keys;
  }
}
