// Google's signing keys for the endpoint mode, fetched directly from Google
// and kept in memory for as long as its Cache-Control allows. Not exported.

import 'token_client.dart';

/// The shortest and the longest time a fetched key set is kept.
const Duration _minKeyCacheAge = Duration(minutes: 5);
const Duration _maxKeyCacheAge = Duration(days: 1);

/// Google's JWK Set, cached by its `max-age` (at least 5 minutes, at most a
/// day). Used only in endpoint mode, where the ID token came through a relay
/// and its signature is verified.
final class GoogleSigningKeyCache {
  /// A cache that fetches with the given token client.
  GoogleSigningKeyCache(this._client);

  final GoogleTokenClient _client;
  List<Map<String, Object?>>? _keys;
  DateTime? _expires;

  /// The keys: from the cache while it is fresh and [refetch] is false;
  /// otherwise fetched within [timeout] (what is left of the sign-in run, or
  /// of the refresh). Throws a `TokenClientException` when they cannot be
  /// fetched.
  Future<List<Map<String, Object?>>> keys({
    required bool refetch,
    required Duration timeout,
  }) async {
    final DateTime now = DateTime.now();
    final List<Map<String, Object?>>? cached = _keys;
    if (!refetch && cached != null && now.isBefore(_expires!)) {
      return cached;
    }
    final SigningKeySet set = await _client.signingKeys(timeout: timeout);
    Duration age = set.maxAge ?? _minKeyCacheAge;
    if (age < _minKeyCacheAge) {
      age = _minKeyCacheAge;
    } else if (age > _maxKeyCacheAge) {
      age = _maxKeyCacheAge;
    }
    _keys = set.keys;
    _expires = now.add(age);
    return set.keys;
  }
}
