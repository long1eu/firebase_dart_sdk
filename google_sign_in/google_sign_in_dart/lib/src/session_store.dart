// The seam between the sign-in and where its session is kept: one value per
// client, read, written and deleted whole, plus whether the store can be used
// in this run. Not exported.
//
// Two implementations, chosen in `GoogleSignInDart.register`: the
// SecureSessionStore (secure_session_store.dart: the OS secret store, with the
// BL1 sign-out marker and the migration of 0.3 sessions) for the default
// store, and the DataStorage adapter (data_storage.dart) for the app's custom
// `Store`.

/// What a [SessionStore] can do in this run, asked once, before the first read.
enum SessionStoreAvailability {
  /// The store works: the session is read from it and written to it.
  available,

  /// The store cannot be used in this run and holds nothing of it (no secret
  /// store on this machine). The session lives in memory only, and the store
  /// is never written or deleted, sign-out included.
  memoryOnly,

  /// The store exists but cannot be read now (locked, or it failed). It may
  /// hold a session, so this is never read as "no session": a silent sign-in
  /// fails with `sign_in_failed`, and the store is never written or deleted.
  /// An interactive sign-in works in memory only.
  failed,
}

/// Where the session of one client id is kept.
///
/// Every method may throw; the flow turns that into `sign_in_failed` and does
/// not change its memory. The flow calls them one at a time, in the order it
/// issued them.
abstract interface class SessionStore {
  /// Whether the store can be used in this run. Called once, before [read].
  Future<SessionStoreAvailability> availability();

  /// The stored session of the client, or null when there is none.
  Future<StoredSession?> read();

  /// Replaces the stored session of the client with [session].
  Future<void> write(StoredSession session);

  /// Deletes the stored session of the client. Nothing else.
  Future<void> delete();

  /// Records that the session of the client was signed out or replaced (a
  /// sign-out, a disconnect, a sign-in) in a run whose [availability] was
  /// not [SessionStoreAvailability.available], so that the next run that
  /// can use the store deletes the session it holds before reading anything.
  /// It never touches the store itself. Throws when it cannot be recorded:
  /// the stored session may then come back.
  Future<void> markSignedOut();
}

/// The keys a store of 0.3 left behind: one token per key, in plaintext. A
/// store that may hold them implements this, and the plugin removes them at
/// its first read and at each sign-out and disconnect (revoking the refresh
/// token first, as a best effort). On macOS and Windows the secure store
/// moves a 0.3 refresh token into the secret store first, and then has none
/// left to revoke here.
abstract interface class LegacyTokenKeys {
  /// The refresh token of 0.3, or null.
  String? legacyRefreshToken();

  /// The user id of 0.3 (`id`), kept as the login hint, or null.
  String? legacyUserId();

  /// Deletes the token keys of 0.3 (the access, ID and refresh tokens, their
  /// expiry and scopes). The user id stays.
  Future<void> deleteLegacyTokens();
}

/// The session of a signed-in user: what was accepted at the sign-in (or the
/// last refresh) and nothing else. Only the flow makes one, from an
/// `AcceptedIdentity` and the token response it was accepted with.
final class StoredSession {
  /// A session. [scopes] is copied.
  StoredSession({
    required this.subject,
    required this.email,
    required this.displayName,
    required this.photoUrl,
    required this.accessToken,
    required this.accessTokenExpiry,
    required this.idToken,
    required this.idTokenExpiry,
    required List<String> scopes,
    required this.refreshToken,
  }) : scopes = List<String>.unmodifiable(scopes);

  /// Google's id of the account (`sub`). Never empty.
  final String subject;

  /// The verified email of the account.
  final String email;

  /// The name of the account, or null.
  final String? displayName;

  /// The picture of the account, or null.
  final String? photoUrl;

  /// The access token, or null once `clearAuthCache` dropped it.
  final String? accessToken;

  /// When [accessToken] expires, in UTC.
  final DateTime accessTokenExpiry;

  /// The ID token that was validated, or null.
  final String? idToken;

  /// When [idToken] expires, in UTC; null when there is no [idToken].
  final DateTime? idTokenExpiry;

  /// The granted scopes: those of the last token response.
  final List<String> scopes;

  /// The refresh token, or null.
  ///
  /// The secure store keeps it with the rest of the session. [toJson] leaves
  /// it out unless asked, and the DataStorage adapter of a custom `Store`
  /// (plaintext) never asks: there it lives in memory only.
  final String? refreshToken;

  /// This session with the given fields replaced. [clearAccessToken] drops
  /// the access token.
  StoredSession copyWith({
    String? email,
    String? displayName,
    String? photoUrl,
    String? accessToken,
    bool clearAccessToken = false,
    DateTime? accessTokenExpiry,
    String? idToken,
    DateTime? idTokenExpiry,
    List<String>? scopes,
    String? refreshToken,
  }) => StoredSession(
    subject: subject,
    email: email ?? this.email,
    displayName: displayName ?? this.displayName,
    photoUrl: photoUrl ?? this.photoUrl,
    accessToken: clearAccessToken ? null : accessToken ?? this.accessToken,
    accessTokenExpiry: accessTokenExpiry ?? this.accessTokenExpiry,
    idToken: idToken ?? this.idToken,
    idTokenExpiry: idTokenExpiry ?? this.idTokenExpiry,
    scopes: scopes ?? this.scopes,
    refreshToken: refreshToken ?? this.refreshToken,
  );

  /// The session as one JSON object. The refresh token only with
  /// [includeRefreshToken], which only the secure store passes; a plaintext
  /// store must never pass it.
  Map<String, Object?> toJson({required bool includeRefreshToken}) =>
      <String, Object?>{
        'v': 1,
        'sub': subject,
        'email': email,
        'name': ?displayName,
        'picture': ?photoUrl,
        'accessToken': ?accessToken,
        'accessTokenExpiry': accessTokenExpiry.millisecondsSinceEpoch,
        'idToken': ?idToken,
        'idTokenExpiry': ?idTokenExpiry?.millisecondsSinceEpoch,
        'scopes': scopes,
        if (includeRefreshToken) 'refreshToken': ?refreshToken,
      };

  /// The session of [json], or null when it is not one [toJson] wrote.
  static StoredSession? fromJson(Object? json) {
    if (json is! Map<String, Object?> || json['v'] != 1) {
      return null;
    }
    final Object? subject = json['sub'];
    final Object? email = json['email'];
    final Object? accessExpiry = json['accessTokenExpiry'];
    final Object? idExpiry = json['idTokenExpiry'];
    final Object? scopes = json['scopes'];
    final Object? idToken = json['idToken'];
    if (subject is! String ||
        subject.isEmpty ||
        email is! String ||
        accessExpiry is! int ||
        scopes is! List<Object?> ||
        !scopes.every((Object? s) => s is String) ||
        (idToken != null && (idToken is! String || idExpiry is! int))) {
      return null;
    }
    String? text(String name) {
      final Object? value = json[name];
      return value is String ? value : null;
    }

    return StoredSession(
      subject: subject,
      email: email,
      displayName: text('name'),
      photoUrl: text('picture'),
      accessToken: text('accessToken'),
      accessTokenExpiry: DateTime.fromMillisecondsSinceEpoch(
        accessExpiry,
        isUtc: true,
      ),
      idToken: idToken as String?,
      idTokenExpiry: idToken == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(idExpiry! as int, isUtc: true),
      scopes: scopes.cast<String>(),
      refreshToken: text('refreshToken'),
    );
  }

  /// Without the tokens.
  @override
  String toString() =>
      'StoredSession(scopes: ${scopes.length}, accessToken: '
      '${accessToken != null}, idToken: ${idToken != null}, refreshToken: '
      '${refreshToken != null})';
}
