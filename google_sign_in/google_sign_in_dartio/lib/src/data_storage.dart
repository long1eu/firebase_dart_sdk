// File created by
// Lung Razvan <long1eu>
// on 24/11/2019

part of '../google_sign_in_dartio.dart';

/// The session of one client id in a [Store]: the [SessionStore] of this
/// version, for the default shared_preferences store and for a custom one.
///
/// It keeps the whole session as one JSON value under
/// `DataStorage___<clientId>__session`, the key prefix of every release.
/// **Refresh tokens are never written** (memory only, design M-7): this store
/// is plaintext. The secure store (the OS secret store, with the sign-out
/// marker and the migration of 0.3 sessions) replaces it for the default
/// store in a later change; a custom [Store] keeps this one.
///
/// The per-field keys of 0.3 (`DataStorage___<clientId>__idToken`, ...) are
/// neither read nor written: a session of 0.3 came from the implicit flow and
/// its ID token was never checked. Their migration belongs to the secure store.
class DataStorage implements SessionStore {
  DataStorage._({required Store store, required String clientId})
    : _store = store,
      _clientId = clientId;

  final Store _store;
  final String _clientId;

  /// The prefix of every key this class writes, in every released version:
  /// `DataStorage___<clientId>__<field>`.
  static const String _kKeyPrefix = 'DataStorage___';

  static const String _kSessionKey = 'session';

  String get _key => '$_kKeyPrefix${_clientId}__$_kSessionKey';

  /// A [Store] is always usable.
  @override
  Future<SessionStoreAvailability> availability() async =>
      SessionStoreAvailability.available;

  /// Throws a [FormatException] for a value that is not a session this
  /// version wrote, so that it is never read as "no session".
  @override
  Future<StoredSession?> read() async {
    final String? value = _store.get(_key);
    if (value == null) {
      return null;
    }
    final StoredSession? session = StoredSession.fromJson(jsonDecode(value));
    if (session == null) {
      throw const FormatException('The stored session cannot be read.');
    }
    return session;
  }

  @override
  Future<void> write(StoredSession session) async {
    final String value = jsonEncode(session.toJson(includeRefreshToken: false));
    final Store store = _store;
    if (store is _SharedPreferencesStore) {
      await store.setAwaited(_key, value);
    } else {
      store.set(_key, value);
    }
  }

  @override
  Future<void> delete() async {
    final Store store = _store;
    if (store is _SharedPreferencesStore) {
      await store.removeAwaited(_key);
    } else {
      store.remove(_key);
    }
  }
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

class _SharedPreferencesStore extends Store {
  _SharedPreferencesStore(this._preferences);

  final SharedPreferences _preferences;

  @override
  String? get(String key) {
    return _preferences.getString(key);
  }

  @override
  void remove(String key) {
    _preferences.remove(key);
  }

  @override
  void set(String key, String value) {
    _preferences.setString(key, value);
  }

  /// [set], complete when the value is on disk.
  Future<void> setAwaited(String key, String value) async {
    if (!await _preferences.setString(key, value)) {
      throw StateError('The session could not be saved.');
    }
  }

  /// [remove], complete when the value is gone from disk.
  Future<void> removeAwaited(String key) async {
    if (!await _preferences.remove(key)) {
      throw StateError('The session could not be removed.');
    }
  }

  /// Removes only the package's keys: the preferences also hold the app's own
  /// data.
  @override
  void clearAll() {
    for (final String key in _preferences.getKeys().toList()) {
      if (key.startsWith(DataStorage._kKeyPrefix)) {
        _preferences.remove(key);
      }
    }
  }
}
