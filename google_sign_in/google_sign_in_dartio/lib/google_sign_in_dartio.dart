library google_sign_in_dartio;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart'
    as platform;
import 'package:http/http.dart';
import 'package:secure_flow/crypto.dart'
    show constantTimeEquals, unverifiedJwtClaims;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'src/sign_in_timeout.dart';

part 'src/code_exchange_sign_in.dart';
part 'src/common.dart';
part 'src/crypto.dart';
part 'src/data_storage.dart';
part 'src/token_sign_in.dart';

// The error codes of package:google_sign_in (GoogleSignIn and
// GoogleSignInAccount). Copied rather than imported: google_sign_in declares no
// Windows or Linux support, and importing it hides those platforms on pub.dev.
const String _kSignInRequiredError = 'sign_in_required';
const String _kSignInFailedError = 'sign_in_failed';
const String _kFailedToRecoverAuthError = 'failed_to_recover_auth';
const String _kUserRecoverableAuthError = 'user_recoverable_auth';

/// Signature used by the [_codeExchangeSignIn] to allow opening a browser window
/// in a platform specific way.
typedef UrlPresenter = void Function(Uri uri);

/// Implementation of the google_sign_in plugin in pure dart.
class GoogleSignInDart extends platform.GoogleSignInPlatform {
  GoogleSignInDart._({
    required DataStorage storage,
    required String clientId,
    required this.presenter,
    String? exchangeEndpoint,
    int? port,
  })  : _storage = storage,
        _clientId = clientId,
        _port = port,
        _exchangeEndpoint = exchangeEndpoint;

  /// Called by Flutter's Dart plugin registration on startup. It does nothing:
  /// the sign-in needs a client id, so the app calls [register] itself.
  static void registerWith() {}

  /// Registers this implementation as default implementation for GoogleSignIn
  ///
  /// Your application should provide a [store] implementation that can store
  /// the tokens is a secure, long-lived location that is accessible between
  /// different invocations of your application.
  static Future<void> register({
    required String clientId,
    String? exchangeEndpoint,
    Store? store,
    UrlPresenter? presenter,
    int? port,
  }) async {
    presenter ??= (Uri uri) => launchUrl(uri);

    if (store == null) {
      WidgetsFlutterBinding.ensureInitialized();
      final SharedPreferences preferences =
          await SharedPreferences.getInstance();
      store = _SharedPreferencesStore(preferences);
    }

    final DataStorage storage = DataStorage._(store: store, clientId: clientId);

    // If tokenExchangeEndpoint is removed in a session after the user was
    // logged in, we need to clear the refresh token since we can non longer use
    // it.
    if (storage.refreshToken != null && exchangeEndpoint == null) {
      storage.refreshToken = null;
    }

    platform.GoogleSignInPlatform.instance = GoogleSignInDart._(
      presenter: presenter,
      storage: storage,
      exchangeEndpoint: exchangeEndpoint,
      clientId: clientId,
      port: port,
    );
  }

  final String? _exchangeEndpoint;
  final String _clientId;
  final DataStorage _storage;
  final int? _port;

  late List<String> _scopes;
  String? _hostedDomain;

  platform.GoogleSignInTokenData? _tokenData;
  String? _refreshToken;
  DateTime? _expiresAt;

  /// Counts the times the session was ended or replaced: by [signOut],
  /// [disconnect], [clearAuthCache], a dropped session and a completed
  /// sign-in through the browser.
  ///
  /// A refresh, a sign-in or a profile request notes the value when it starts
  /// and stores its answer only while the value is the same. A call that was
  /// overtaken stores nothing and fails: [signIn], [requestScopes] and
  /// [getTokens] with `failed_to_recover_auth`, [signInSilently] with
  /// `sign_in_failed`; [isSignedIn] answers for the session that is there now.
  int _sessionGeneration = 0;

  /// Used by the sign in flow to allow opening of a browser in a platform
  /// specific way.
  ///
  /// You can open the link in a in-app WebView or you can open it in the system
  /// browser
  UrlPresenter presenter;

  @override
  Future<void> init({
    String? hostedDomain,
    List<String> scopes = const <String>[],
    platform.SignInOption signInOption = platform.SignInOption.standard,
    String? clientId,
  }) async {
    assert(clientId == null || clientId == _clientId,
        'ClientID ($clientId) does not match the one used to register the plugin $_clientId.');
    assert(
        !scopes.any((String scope) => scope.contains(' ')),
        'OAuth 2.0 Scopes for Google APIs can\'t contain spaces.'
        'Check https://developers.google.com/identity/protocols/googlescopes '
        'for a list of valid OAuth 2.0 scopes.');

    if (scopes.isEmpty) {
      _scopes = const <String>['openid', 'email', 'profile'];
    } else {
      _scopes = scopes;
    }
    _hostedDomain = hostedDomain;
    _dropMixedSession();
    _initFromStore();
  }

  @override
  Future<platform.GoogleSignInUserData?> signInSilently() async {
    if (_haveValidToken) {
      return _storage.userData;
    } else if (_refreshToken != null) {
      try {
        await _doTokenRefresh();
        return _storage.userData;
      } catch (e) {
        throw PlatformException(
            code: _kSignInFailedError, message: _safeErrorMessage(e));
      }
    }

    throw PlatformException(code: _kSignInRequiredError);
  }

  @override
  Future<platform.GoogleSignInUserData?> signIn() async {
    if (_haveValidToken) {
      final platform.GoogleSignInUserData? userData = _storage.userData;
      if (userData == null) {
        await _fetchUserProfile();
      }
      return _storage.userData;
    } else {
      await _performSignIn(_scopes);
      return _storage.userData;
    }
  }

  @override
  Future<platform.GoogleSignInTokenData> getTokens(
      {required String email, bool? shouldRecoverAuth = true}) async {
    if (_haveValidToken) {
      return _tokenData!;
    } else if (_refreshToken != null) {
      // if refreshing the token fails, and shouldRecoverAuth is true, then we
      // will prompt the user to login again
      try {
        await _doTokenRefresh();
        return _tokenData!;
      } on _SessionChangedException catch (e) {
        // The session this call asked about is gone: no browser for it.
        throw PlatformException(
            code: _kFailedToRecoverAuthError, message: e.message);
      } catch (_) {}
    }

    if (shouldRecoverAuth ?? true) {
      // The tokens are asked for the user of the session. Those of another
      // account, chosen in the browser, are not an answer.
      if (!await _performSignIn(_scopes, requiredSubject: _sessionSubject)) {
        throw PlatformException(
          code: _kUserRecoverableAuthError,
          message: 'Another account was chosen in the browser.',
        );
      }
      return _tokenData!;
    } else {
      throw PlatformException(code: _kUserRecoverableAuthError);
    }
  }

  @override
  Future<void> signOut() async {
    _sessionGeneration++;
    _storage.clearAll();
    _initFromStore();
  }

  @override
  Future<void> disconnect() async {
    // Counted before the first wait: what is in flight now must not store its
    // answer while the token is being revoked either.
    _sessionGeneration++;
    await _revokeToken();
    _sessionGeneration++;
    _storage.clear();
    _initFromStore();
  }

  @override
  Future<bool> isSignedIn() async {
    if (_haveValidToken) {
      return true;
    } else if (_refreshToken != null) {
      try {
        await _doTokenRefresh();
        return _haveValidToken;
      } on _SessionChangedException {
        return _haveValidToken;
      } catch (_) {}
    }

    return false;
  }

  @override
  Future<void> clearAuthCache({String? token}) async {
    _sessionGeneration++;
    await _revokeToken();
    _sessionGeneration++;
    _storage.clear();
    _initFromStore();
  }

  @override
  Future<bool> requestScopes(List<String> scopes) async {
    List<String> grantedScopes = _storage.scopes;
    final List<String> missingScopes =
        scopes.where((String scope) => !grantedScopes.contains(scope)).toList();

    if (missingScopes.isEmpty) {
      return true;
    }

    // A grant of another account, chosen in the browser, says nothing about
    // the scopes of this session: it is not saved.
    if (!await _performSignIn(missingScopes,
        requiredSubject: _sessionSubject)) {
      return false;
    }

    grantedScopes = _storage.scopes;
    return scopes.every((String scope) => grantedScopes.contains(scope));
  }

  Future<void> _revokeToken() async {
    if (_haveValidToken) {
      final String? token = _tokenData!.accessToken;

      await get(
        Uri.parse('https://oauth2.googleapis.com/revoke?token=$token'),
        headers: <String, String>{
          'content-type': 'application/x-www-form-urlencoded'
        },
      );
    }
  }

  /// Fetches the profile of the stored access token, for a session that was
  /// stored without one.
  Future<void> _fetchUserProfile() async {
    final String? token = _tokenData?.accessToken;
    if (_haveValidToken && token != null) {
      final int generation = _sessionGeneration;
      final Map<String, dynamic> profile =
          await _requestUserProfile(token, signOutIfUnauthorizedIn: generation);
      _checkSession(generation);

      final String? tokenSubject = _subjectOfIdToken(_storage.idToken);
      if (tokenSubject != null && tokenSubject != profile['sub']) {
        // The stored tokens are of two accounts.
        _dropSession();
        throw PlatformException(
          code: _kFailedToRecoverAuthError,
          message: 'The stored session is not of one account; sign in again.',
        );
      }

      try {
        _storage.saveUserProfile(profile);
      } finally {
        _initFromStore();
      }
    }
  }

  /// Throws when the session was ended or replaced since [generation] was
  /// noted. See [_sessionGeneration].
  void _checkSession(int generation) {
    if (generation != _sessionGeneration) {
      throw PlatformException(
        code: _kFailedToRecoverAuthError,
        message: const _SessionChangedException().message,
      );
    }
  }

  /// Ends the stored session, keeping the user id as a hint.
  void _dropSession() {
    _sessionGeneration++;
    try {
      _storage.clear();
    } finally {
      _initFromStore();
    }
  }

  /// The answer of Google's userinfo endpoint for [accessToken]: whose token
  /// it is. Nothing is stored.
  ///
  /// The message of the exception names the status only, never the body.
  ///
  /// With [signOutIfUnauthorizedIn], a 401 signs out, but only while the
  /// session is still that of this generation (see [_sessionGeneration]).
  Future<Map<String, dynamic>> _requestUserProfile(
    String accessToken, {
    int? signOutIfUnauthorizedIn,
  }) async {
    final Response response = await get(
      Uri.parse('https://openidconnect.googleapis.com/v1/userinfo'),
      headers: <String, String>{
        'Authorization': 'Bearer $accessToken',
      },
    );

    if (response.statusCode != 200) {
      if (response.statusCode == 401 &&
          signOutIfUnauthorizedIn == _sessionGeneration) {
        await signOut();
      }
      throw PlatformException(
        code: _kFailedToRecoverAuthError,
        message: 'The userinfo request failed (status ${response.statusCode}).',
      );
    }

    Object? profile;
    try {
      profile = jsonDecode(response.body);
    } on FormatException {
      // The text of a FormatException quotes the body.
      profile = null;
    }
    final Object? subject = profile is Map ? profile['sub'] : null;
    if (profile is! Map || subject is! String || subject.isEmpty) {
      throw PlatformException(
        code: _kFailedToRecoverAuthError,
        message: 'The userinfo answer has no user id.',
      );
    }
    return Map<String, dynamic>.from(profile);
  }

  /// The `sub` claim of [idToken], read without verifying the token: enough
  /// to notice that two values are of different accounts, never to trust one.
  static String? _subjectOfIdToken(String? idToken) {
    final Object? subject =
        idToken == null ? null : unverifiedJwtClaims(idToken)?['sub'];
    return subject is String && subject.isNotEmpty ? subject : null;
  }

  /// The user id of the stored session, or null when there is none (after a
  /// sign-out or a disconnect the stored id is only a hint for the browser).
  String? get _sessionSubject => _storage.userData?.id;

  /// Drops a session that an earlier version stored with the profile of one
  /// account and the ID token of another.
  void _dropMixedSession() {
    final String? id = _storage.id;
    final String? tokenSubject = _subjectOfIdToken(_storage.idToken);
    if (id != null && tokenSubject != null && id != tokenSubject) {
      _sessionGeneration++;
      _storage.clear();
    }
  }

  bool get _haveValidToken {
    return _expiresAt != null && DateTime.now().isBefore(_expiresAt!);
  }

  /// Signs in through the browser and stores the session.
  ///
  /// The profile is fetched with the new access token **before** anything is
  /// stored: a sign-in that fails on the way changes nothing, and the tokens
  /// are never stored next to the profile of another account. For the same
  /// account as the stored one the answer is merged into the stored values;
  /// for another account it replaces all of them.
  ///
  /// With a [requiredSubject], the tokens of another account are not stored
  /// and the result is false.
  Future<bool> _performSignIn(
    List<String> scopes, {
    String? requiredSubject,
  }) async {
    final int generation = _sessionGeneration;
    Future<Map<String, dynamic>> future;
    if (_exchangeEndpoint != null) {
      future = _codeExchangeSignIn(
        scope: scopes.join(' '),
        clientId: _clientId,
        hostedDomains: _hostedDomain,
        presenter: presenter,
        exchangeEndpoint: _exchangeEndpoint,
        uid: _storage.id,
      );
    } else {
      future = _tokenSignIn(
        scope: scopes.join(' '),
        clientId: _clientId,
        hostedDomains: _hostedDomain,
        presenter: presenter,
        uid: _storage.id,
        port: _port,
      );
    }

    final Map<String, dynamic> result = await future.catchError(
      (Object error, StackTrace s) {
        throw PlatformException(
          code: _kFailedToRecoverAuthError,
          message: _safeErrorMessage(error),
        );
      },
    );

    final Object? accessToken = result['access_token'];
    if (accessToken is! String || accessToken.isEmpty) {
      throw PlatformException(
        code: _kFailedToRecoverAuthError,
        message: 'The sign-in returned no access token.',
      );
    }
    final Map<String, dynamic> profile = await _requestUserProfile(accessToken);
    final String subject = profile['sub'];
    // A sign-out or another sign-in came first: this answer is not stored.
    _checkSession(generation);

    final Object? idToken = result['id_token'];
    final String? tokenSubject =
        _subjectOfIdToken(idToken is String ? idToken : null);
    if (tokenSubject != null && tokenSubject != subject) {
      throw PlatformException(
        code: _kFailedToRecoverAuthError,
        message: 'The ID token and the access token are of different accounts.',
      );
    }
    if (requiredSubject != null && requiredSubject != subject) {
      return false;
    }

    final String? storedTokenSubject = _subjectOfIdToken(_storage.idToken);
    try {
      _storage.saveSession(
        result,
        profile,
        replace: _storage.id != subject ||
            (storedTokenSubject != null && storedTokenSubject != subject),
        isCurrent: () => generation == _sessionGeneration,
      );
    } on _SessionChangedException catch (e) {
      throw PlatformException(
          code: _kFailedToRecoverAuthError, message: e.message);
    } finally {
      // Also when a write failed: the memory follows the store.
      _initFromStore();
    }
    _sessionGeneration++;
    return true;
  }

  Future<void> _doTokenRefresh() async {
    assert(_exchangeEndpoint != null);
    assert(_refreshToken != null);
    final int generation = _sessionGeneration;

    final Response response = await post(
      Uri.parse(_exchangeEndpoint!),
      body: json.encode(<String, String>{
        'refreshToken': _refreshToken!,
        'clientId': _clientId,
      }),
    );
    // The answer is for the session the refresh started from. After a
    // sign-out or a sign-in in the meantime it is not stored, and it is no
    // reason to end the session that is there now.
    if (generation != _sessionGeneration) {
      throw const _SessionChangedException();
    }
    final Map<String, dynamic> result =
        _tokenAnswer(response, 'The token refresh');

    final Object? accessToken = result['access_token'];
    if (accessToken is! String || accessToken.isEmpty) {
      throw const _SignInException(
          'The token refresh returned no access token.');
    }
    final Map<String, dynamic> profile = await _requestUserProfile(accessToken,
        signOutIfUnauthorizedIn: generation);
    final String subject = profile['sub'];
    if (generation != _sessionGeneration) {
      throw const _SessionChangedException();
    }

    // A refresh continues the stored session. An answer for another account
    // is never merged into it: the session is dropped instead.
    final Object? idToken = result['id_token'];
    final String? tokenSubject =
        _subjectOfIdToken(idToken is String ? idToken : null);
    final String? storedSubject =
        _storage.id ?? _subjectOfIdToken(_storage.idToken);
    if ((storedSubject != null && storedSubject != subject) ||
        (tokenSubject != null && tokenSubject != subject)) {
      _dropSession();
      throw const _SignInException(
          'The refresh token is of another account; sign in again.');
    }

    try {
      _storage.saveSession(
        result,
        profile,
        replace: false,
        isCurrent: () => generation == _sessionGeneration,
      );
    } finally {
      // Also when a write failed: the memory follows the store.
      _initFromStore();
    }
  }

  void _initFromStore() {
    _refreshToken = _storage.refreshToken;
    _expiresAt = _storage.expiresAt;
    _tokenData = _storage.tokenData;
  }
}
