// The default session store: the OS secret store of package:secure_flow_store
// (the login keychain on macOS, the Secret Service on Linux, DPAPI files on
// Windows), with a non-secret marker in shared_preferences (design BL1) and
// the migration of 0.3 sessions (design M-9). Not exported.

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:isolate';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:secure_flow_store/secure_flow_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'session_store.dart';

/// The service of the items in the secret store: the Keychain service on
/// macOS, the `service` attribute on Linux, the folder under
/// `%LOCALAPPDATA%` on Windows. Never `firebase_auth_secure_storage`, the
/// default of secure_flow_store.
const String secureSessionService = 'google_sign_in_dart';

/// Probes the secret store that [open] makes, in a new isolate: a locked
/// keychain or collection can raise an unlock prompt and block the calling
/// thread, which must not be the UI's. [open] runs in that isolate.
Future<SecretStoreProbe> probeOffIsolate(
  SecretStore Function() open, {
  required String accountPrefix,
}) => Isolate.run(
  () => probeSecretStore(open(), accountPrefix: accountPrefix),
  debugName: 'google_sign_in_dart secret store probe',
);

/// The secret store of the running system with each call in a new isolate,
/// so that no call into Security.framework, libsecret or crypt32 blocks the
/// UI isolate.
final class IsolatedSecretStore implements SecretStore {
  /// The store of the items of [service].
  const IsolatedSecretStore(this.service);

  /// See [secureSessionService].
  final String service;

  @override
  Future<String?> read(String account) {
    final String service = this.service;
    return Isolate.run(
      () => SecretStore.platform(service: service).read(account),
    );
  }

  @override
  Future<void> write(String account, String secret) {
    final String service = this.service;
    return Isolate.run(
      () => SecretStore.platform(service: service).write(account, secret),
    );
  }

  @override
  Future<void> delete(String account) {
    final String service = this.service;
    return Isolate.run(
      () => SecretStore.platform(service: service).delete(account),
    );
  }
}

/// The session of one client id in the OS secret store: one JSON value, the
/// refresh token included, under the account `<namespace>/<clientId>` of
/// [secureSessionService].
///
/// **Availability.** The store is probed (a write, read and delete of a
/// probe entry, [probeOffIsolate]) at the first [availability], which the
/// plugin asks at its first call, never at `register`:
///
/// * available: the session is read from the store and written to it;
/// * unavailable (no libsecret or Secret Service, no keychain, DPAPI
///   refusing to protect): memory only for the run. The store is never
///   written or deleted, sign-out included;
/// * locked, unreachable, a [SecretStoreProbeException] or any other error
///   of the probe: failed. The store may hold a session, so this is never
///   read as "no session" and nothing is written or deleted; the next call
///   probes again.
///
/// **The marker (BL1).** A non-secret mark per client in shared_preferences
/// (`DataStorage___<clientId>__secureSession`), after the rules of
/// firebase_auth_dart_platform's `SecureDefaultStorage`:
///
/// * `secure` before a session is first written to the store;
/// * `sign-out` for a sign-out, a disconnect or a sign-in in a run that could
///   not use the store ([markSignedOut]), and before each [delete];
/// * the first [availability] that finds the store available deletes the
///   stored session of a `sign-out` mark before anything is read, then drops
///   the mark. A failure of that delete is a failed store.
///
/// So a session that was signed out or replaced in a run without the store
/// never comes back, and a [delete] that fails is finished by the next start.
///
/// **0.3 sessions (M-9).** With `migrateLegacy` (macOS and Windows), the
/// first available [availability] moves a 0.3 refresh token (with its user
/// id) from shared_preferences into the store, reads it back, and only then
/// deletes the plaintext key. Elsewhere (Linux: it sat in a world-readable
/// file) and in a memory-only run, the plugin revokes it and deletes the
/// keys ([LegacyTokenKeys]).
final class SecureSessionStore implements SessionStore, LegacyTokenKeys {
  /// A store of [clientId] in [secrets], probed by [probe], with the marker
  /// and the 0.3 keys in [preferences].
  SecureSessionStore({
    required String clientId,
    required String namespace,
    required SharedPreferences preferences,
    required SecretStore secrets,
    required Future<SecretStoreProbe> Function() probe,
    required bool migrateLegacy,
  }) : _clientId = clientId,
       _account = '$namespace/$clientId',
       _preferences = preferences,
       _secrets = secrets,
       _probe = probe,
       _migrateLegacy = migrateLegacy;

  /// The store of the running system for [clientId]: every call, the probe
  /// included, in an isolate of its own; the namespace of this program
  /// ([namespaceFor]); the migration on macOS and Windows.
  factory SecureSessionStore.platform({
    required String clientId,
    required SharedPreferences preferences,
  }) {
    final String namespace = namespaceFor(
      executable: Platform.resolvedExecutable,
    );
    final String probePrefix = '$namespace/.probe';
    return SecureSessionStore(
      clientId: clientId,
      namespace: namespace,
      preferences: preferences,
      secrets: const IsolatedSecretStore(secureSessionService),
      probe: () => probeOffIsolate(_platformStore, accountPrefix: probePrefix),
      migrateLegacy: Platform.isMacOS || Platform.isWindows,
    );
  }

  static SecretStore _platformStore() =>
      SecretStore.platform(service: secureSessionService);

  /// The namespace of the program at [executable]: the first 16 hexadecimal
  /// digits of the SHA-256 of its path. The secret store is shared by every
  /// program of the user, and two programs may use the same client id.
  static String namespaceFor({required String executable}) =>
      sha256.convert(utf8.encode(executable)).toString().substring(0, 16);

  final String _clientId;
  final String _account;
  final SharedPreferences _preferences;
  final SecretStore _secrets;
  final Future<SecretStoreProbe> Function() _probe;
  final bool _migrateLegacy;

  /// The result of the probe, once it was available or memory only.
  SessionStoreAvailability? _decided;
  final Set<SessionStoreAvailability> _announced = <SessionStoreAvailability>{};

  static const String _kKeyPrefix = 'DataStorage___';
  static const String _kMarkSecure = 'secure';
  static const String _kMarkSignOut = 'sign-out';

  /// The token fields of 0.3.
  static const List<String> _kLegacyTokenFields = <String>[
    'idToken',
    'accessToken',
    'refreshToken',
    'expiresAt',
    'scope',
  ];

  String _keyOf(String field) => '$_kKeyPrefix${_clientId}__$field';

  String get _markKey => _keyOf('secureSession');

  // --- SessionStore ---

  @override
  Future<SessionStoreAvailability> availability() async {
    final SessionStoreAvailability? decided = _decided;
    if (decided != null) {
      return decided;
    }
    SecretStoreProbe? probe;
    Object? error;
    try {
      probe = await _probe();
    } catch (e) {
      // A SecretStoreProbeException (the store misbehaves) or an Error:
      // never a fallback.
      error = e;
    }
    final SessionStoreAvailability result = switch (probe?.availability) {
      SecretStoreAvailability.available => SessionStoreAvailability.available,
      SecretStoreAvailability.unavailable =>
        SessionStoreAvailability.memoryOnly,
      SecretStoreAvailability.locked ||
      SecretStoreAvailability.unreachable ||
      null => SessionStoreAvailability.failed,
    };
    if (result == SessionStoreAvailability.available) {
      try {
        await _open();
      } catch (e) {
        // The plugin counts the store as failed and asks again.
        _announce(SessionStoreAvailability.failed, e);
        rethrow;
      }
    }
    if (result != SessionStoreAvailability.failed) {
      _decided = result;
    }
    _announce(result, probe?.error ?? error);
    return result;
  }

  /// The first steps in a run that can use the store, before any read: the
  /// delete of a session signed out without the store, then the migration.
  Future<void> _open() async {
    if (_preferences.getString(_markKey) == _kMarkSignOut) {
      await _secrets.delete(_account);
      await _dropMark();
    }
    if (_migrateLegacy) {
      await _migrate();
    }
  }

  @override
  Future<StoredSession?> read() async {
    final String? value = await _secrets.read(_account);
    if (value == null) {
      return null;
    }
    try {
      // A value of another version is not deleted: the next sign-in
      // replaces it.
      return StoredSession.fromJson(jsonDecode(value));
    } on FormatException {
      return null;
    }
  }

  @override
  Future<void> write(StoredSession session) async {
    final String value = _encode(session);
    switch (_preferences.getString(_markKey)) {
      case null:
        await _setMark(_kMarkSecure);
        await _secrets.write(_account, value);
      case _kMarkSignOut:
        // The value is replaced first: until then the mark deletes the old
        // one at the next start.
        await _secrets.write(_account, value);
        await _setMark(_kMarkSecure);
      default:
        await _secrets.write(_account, value);
    }
  }

  /// Marks the session `sign-out`, then deletes it. When the delete fails
  /// with the mark written, this completes with one printed line: the next
  /// start deletes it. Throws only when the session may come back: the
  /// delete failed and the mark could not be written.
  @override
  Future<void> delete() async {
    Object? markError;
    try {
      await _setMark(_kMarkSignOut);
    } catch (e) {
      markError = e;
    }
    try {
      await _secrets.delete(_account);
    } catch (e) {
      if (markError != null) {
        rethrow;
      }
      debugPrint(
        'google_sign_in_dart: the stored session could not be deleted now '
        '(${_describe(e)}); it is deleted at the next start.',
      );
      return;
    }
    if (markError == null) {
      await _dropMark();
    }
  }

  @override
  Future<void> markSignedOut() => _setMark(_kMarkSignOut);

  // --- LegacyTokenKeys ---

  @override
  String? legacyRefreshToken() =>
      _preferences.getString(_keyOf('refreshToken'));

  @override
  String? legacyUserId() => _preferences.getString(_keyOf('id'));

  @override
  Future<void> deleteLegacyTokens() async {
    for (final String field in _kLegacyTokenFields) {
      await _removePreference(_keyOf(field));
    }
  }

  // --- Helpers ---

  /// Moves a 0.3 refresh token into the store: written, read back the same,
  /// and only then is its plaintext key deleted. Throws on any failure, which
  /// leaves the plaintext key (it is neither revoked nor lost) and makes the
  /// store failed for this call.
  Future<void> _migrate() async {
    final String? refreshToken = legacyRefreshToken();
    final String? subject = legacyUserId();
    if (refreshToken == null ||
        refreshToken.isEmpty ||
        subject == null ||
        subject.isEmpty) {
      // Nothing to move; a refresh token without its user is revoked by the
      // plugin.
      return;
    }
    final String? scope = _preferences.getString(_keyOf('scope'));
    // Only the refresh token and the account: the 0.3 access and ID tokens
    // came from the implicit flow and are never used. The first use
    // refreshes, and the refresh must be for this `sub` (with userinfo, a
    // verified email).
    final StoredSession session = StoredSession(
      subject: subject,
      email: _preferences.getString(_keyOf('email')) ?? '',
      displayName: _preferences.getString(_keyOf('name')),
      photoUrl: _preferences.getString(_keyOf('picture')),
      accessToken: null,
      accessTokenExpiry: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      idToken: null,
      idTokenExpiry: null,
      scopes: <String>[
        for (final String s in (scope ?? '').split(' '))
          if (s.isNotEmpty) s,
      ],
      refreshToken: refreshToken,
    );
    await write(session);
    final String? back = await _secrets.read(_account);
    if (back != _encode(session)) {
      throw StateError('The moved session read back different.');
    }
    await _removePreference(_keyOf('refreshToken'));
  }

  static String _encode(StoredSession session) =>
      jsonEncode(session.toJson(includeRefreshToken: true));

  Future<void> _setMark(String mark) async {
    if (!await _preferences.setString(_markKey, mark)) {
      throw StateError('The mark of the session could not be saved.');
    }
  }

  /// Drops the mark after its session was deleted. A failure leaves a
  /// `sign-out` mark, which only deletes again at the next start.
  Future<void> _dropMark() async {
    try {
      await _preferences.remove(_markKey);
    } catch (_) {
      // See above.
    }
  }

  Future<void> _removePreference(String key) async {
    if (_preferences.getString(key) == null) {
      return;
    }
    if (!await _preferences.remove(key)) {
      throw StateError('A key of 0.3 could not be removed.');
    }
  }

  void _announce(SessionStoreAvailability result, Object? cause) {
    if (result == SessionStoreAvailability.available ||
        !_announced.add(result)) {
      return;
    }
    final String why = cause == null ? '' : ' (${_describe(cause)})';
    debugPrint(switch (result) {
      SessionStoreAvailability.memoryOnly =>
        'google_sign_in_dart: the secret store of the system cannot be used '
            'in this run$why. The session is kept in memory only and ends '
            'with the app.',
      _ =>
        'google_sign_in_dart: the secret store of the system cannot be read '
            'now$why. signInSilently fails with sign_in_failed until it can; '
            'nothing stored is changed.',
    });
  }

  /// [e] without anything that is not the store's own report: an
  /// [Exception] of the store says only the function, the status and the
  /// system's message; of anything else, only its type.
  static String _describe(Object e) =>
      e is SecretStoreError || e is SecretStoreProbeException
      ? '$e'
      : '${e.runtimeType}';
}
