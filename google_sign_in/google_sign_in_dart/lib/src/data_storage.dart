// File created by
// Lung Razvan <long1eu>
// on 24/11/2019

part of '../google_sign_in_dart.dart';

/// The session of one client id in the app's custom [Store]. The default
/// store is the SecureSessionStore (the OS secret store) instead.
///
/// It keeps the whole session as one JSON value under
/// `DataStorage___<clientId>__session`, the key prefix of every release.
/// **Refresh tokens are never written**: a [Store] is plaintext, so with a
/// custom store the refresh token lives in memory only.
///
/// The per-field keys of 0.3 (`DataStorage___<clientId>__idToken`, ...) are
/// never read as a session: a session of 0.3 came from the implicit flow and
/// its ID token was never checked. Their token keys are deleted
/// ([LegacyTokenKeys]); the user id of 0.3 stays as the login hint.
class DataStorage implements SessionStore, LegacyTokenKeys {
  DataStorage._({required Store store, required String clientId})
    : _store = store,
      _clientId = clientId;

  final Store _store;
  final String _clientId;

  /// The prefix of every key this class writes, in every released version:
  /// `DataStorage___<clientId>__<field>`.
  static const String _kKeyPrefix = 'DataStorage___';

  static const String _kSessionKey = 'session';

  /// The token fields of 0.3.
  static const List<String> _kLegacyTokenFields = <String>[
    'idToken',
    'accessToken',
    'refreshToken',
    'expiresAt',
    'scope',
  ];

  String get _key => _keyOf(_kSessionKey);

  String _keyOf(String field) => '$_kKeyPrefix${_clientId}__$field';

  @override
  String? legacyRefreshToken() => _store.get(_keyOf('refreshToken'));

  @override
  String? legacyUserId() => _store.get(_keyOf('id'));

  @override
  Future<void> deleteLegacyTokens() async {
    for (final String field in _kLegacyTokenFields) {
      await _remove(_keyOf(field));
    }
  }

  Future<void> _remove(String key) async => _store.remove(key);

  /// A [Store] is always usable.
  @override
  Future<SessionStoreAvailability> availability() async =>
      SessionStoreAvailability.available;

  /// A value that is not a session this version wrote is deleted and read as
  /// none: this plaintext store can always be read, so such a value is
  /// damage, not a store that cannot be opened.
  @override
  Future<StoredSession?> read() async {
    final String? value = _store.get(_key);
    if (value == null) {
      return null;
    }
    StoredSession? session;
    try {
      session = StoredSession.fromJson(jsonDecode(value));
    } on FormatException {
      session = null;
    }
    if (session == null) {
      await delete();
    }
    return session;
  }

  @override
  Future<void> write(StoredSession session) async {
    _store.set(_key, jsonEncode(session.toJson(includeRefreshToken: false)));
  }

  @override
  Future<void> delete() => _remove(_key);

  /// Never called: a [Store] is always available.
  @override
  Future<void> markSignedOut() async {}
}

/// Interface for persisting key/value pairs
abstract class Store {
  /// Persist the [value] at [key].
  void set(String key, String value);

  /// Remove the value at specified [key] if exists.
  void remove(String key);

  /// Get the value at specified [key] or nul if it doesn't exists.
  String? get(String key);

  /// Remove all the values this package stored.
  ///
  /// No longer called by the package: since 0.4.0 `signOut` removes the
  /// session of its own client id only. Kept so that existing stores compile.
  void clearAll();
}
