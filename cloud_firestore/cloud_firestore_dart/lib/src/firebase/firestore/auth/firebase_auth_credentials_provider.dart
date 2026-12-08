// File created by
// Lung Razvan <long1eu>
// on 17/09/2018

import 'dart:async';

import 'package:cloud_firestore_dart/src/firebase/firestore/auth/credentials_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/auth/user.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/redact_tokens.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_app_dart/internal.dart';
import 'package:rxdart/rxdart.dart';

/// [FirebaseAuthCredentialsProvider] uses Firebase Auth via [FirebaseApp] to
/// get an auth token.
class FirebaseAuthCredentialsProvider extends CredentialsProvider {
  /// Creates a provider that gets tokens from [authProvider] and follows its sign-in changes while the user changes are
  /// being listened to.
  ///
  /// [tokenTimeout] bounds each [AuthTokenProvider.getAccessToken] call of [token]: a provider that does not answer in
  /// time fails the request, which is tried again.
  FirebaseAuthCredentialsProvider(
    this.authProvider, {
    this.tokenTimeout = defaultTokenTimeout,
  }) {
    _onUserChange = BehaviorSubject<User>.seeded(
      getUser(),
      // A listener that comes back after the last one left must get updates
      // again, so tracking restarts on listen.
      onListen: _subscribeToTokenChanges,
      // Like Java's removeChangeListener: stop receiving auth changes once the
      // (only) listener is gone.
      onCancel: _unsubscribeFromTokenChanges,
    );
    // Like Java's addIdTokenListener: get notified of sign-in, sign-out and
    // token changes from now on, even before somebody listens to [onChange].
    _subscribeToTokenChanges();
  }

  void _subscribeToTokenChanges() {
    if (_tokenSubscription != null) {
      return;
    }
    _tokenSubscription = authProvider.onTokenChanged.listen(
      tokenObserver,
      onError: (Object error) => Log.w(
        'FirebaseAuthCredentialsProvider',
        'Token stream error: ${redactTokens('$error')}',
      ),
    );
    if (_wasUnsubscribed) {
      // Changes may have been missed while not listening: invalidate any
      // outstanding token request and publish the current user.
      _wasUnsubscribed = false;
      _tokenCounter++;
      scheduleMicrotask(() {
        if (!_onUserChange.isClosed) {
          _onUserChange.add(getUser());
        }
      });
    }
  }

  void _unsubscribeFromTokenChanges() {
    _tokenSubscription?.cancel();
    _tokenSubscription = null;
    _wasUnsubscribed = true;
  }

  /// Stream that will receive credential changes (sign-in / sign-out, token
  /// changes).
  late final BehaviorSubject<User> _onUserChange;

  StreamSubscription<AuthTokenChange>? _tokenSubscription;
  bool _wasUnsubscribed = false;

  /// The source of auth tokens and sign-in changes, usually the Firebase Auth instance of the app.
  final AuthTokenProvider authProvider;

  /// The default of [tokenTimeout].
  static const Duration defaultTokenTimeout = Duration(seconds: 30);

  /// How long one [AuthTokenProvider.getAccessToken] call of [token] may take.
  final Duration tokenTimeout;

  /// Counter used to detect if the token changed while a getToken request was
  /// outstanding.
  int _tokenCounter = 0;
  bool _forceRefresh = false;

  /// How many times in a row the provider was found showing a user it had not announced, with no token given out in
  /// between. The first of a run is published at once, the following ones after a delay ([_uidChangeDelay]), so a
  /// provider whose user changes on every fetch costs a delay and not a loop of user switches.
  int _uidChangesInARow = 0;

  /// The delayed publication of an unannounced user, while one is waiting: requests that find the provider on another
  /// user meanwhile wait for it instead of publishing themselves.
  Future<void>? _pendingPublish;

  /// The listener registered with FirebaseApp; used to stop receiving auth
  /// changes once changeListener is removed.
  void tokenObserver(AuthTokenChange tokenResult) {
    _tokenCounter++;
    _onUserChange.add(getUser());
  }

  /// Fetches the token for the user last published on [onChange] when the request asked for it (the request's
  /// user).
  ///
  /// Second line against a provider that shows a new user before it announces it, or never announces it (a failed
  /// write of a sign-in): the provider's uid is compared with the request's user before and after each fetch. When
  /// they differ the provider's user is published on [onChange] (unless the provider announced it itself), so the
  /// client switches to it, and the request fails with [CredentialsUserChangedException]: a token fetched while the
  /// user changed is never given to a request of the earlier user. The request is tried again after the switch and
  /// fetches the token of the new user. A provider that names no user (a null uid throughout) is never compared.
  @override
  Future<String?> get token async {
    final String? requestUid = _onUserChange.value.uid;
    while (true) {
      final bool doForceRefresh = _forceRefresh;
      _forceRefresh = false;

      if (!_isUserOf(requestUid)) {
        return _failForAnotherUser();
      }

      // Take note of the current value of the tokenCounter so that this method
      // can retry if there is a token change while the request is outstanding.
      final int savedCounter = _tokenCounter;

      final IdTokenResult result;
      try {
        result = await authProvider
            .getAccessToken(forceRefresh: doForceRefresh)
            .timeout(tokenTimeout);
      } on Object catch (error, stackTrace) {
        if (!_isUserOf(requestUid)) {
          return _failForAnotherUser();
        }
        Error.throwWithStackTrace(error, stackTrace);
      }

      if (!_isUserOf(requestUid)) {
        return _failForAnotherUser();
      }

      // Discard the response since the token changed while the request was
      // outstanding, so it is potentially for a previous user (which user, we
      // can't be sure), and fetch the token again (upstream's
      // `return getToken();`). The same user is checked again first.
      if (savedCounter != _tokenCounter) {
        Log.d(
          'FirebaseAuthCredentialsProvider',
          'getToken aborted due to token change',
        );
        continue;
      }

      _uidChangesInARow = 0;
      return result.token;
    }
  }

  /// Whether both the provider and the user last published still show the user [uid].
  bool _isUserOf(String? uid) =>
      authProvider.uid == uid && _onUserChange.value.uid == uid;

  /// Publishes the provider's user when it was not announced, then fails the request.
  Future<Never> _failForAnotherUser() async {
    if (authProvider.uid != _onUserChange.value.uid) {
      await _publishUnannouncedUser();
    }
    Log.d(
      'FirebaseAuthCredentialsProvider',
      'getToken failed: the user changed while the request was outstanding',
    );
    throw const CredentialsUserChangedException();
  }

  /// Publishes the user the provider shows now. The first of a run at once; from the second on after
  /// [_uidChangeDelay], with one warning per run.
  Future<void> _publishUnannouncedUser() {
    final Future<void>? pending = _pendingPublish;
    if (pending != null) {
      return pending;
    }
    _uidChangesInARow++;
    if (_uidChangesInARow == 1) {
      _publishCurrentUser();
      return Future<void>.value();
    }
    if (_uidChangesInARow == 2) {
      Log.w(
        'FirebaseAuthCredentialsProvider',
        'The auth provider showed a user it had not announced $_uidChangesInARow times in a row; '
            'switching after a delay',
      );
    }
    final Future<void> delayed = Future<void>.delayed(
      _uidChangeDelay(_uidChangesInARow),
      () {
        _pendingPublish = null;
        _publishCurrentUser();
      },
    );
    _pendingPublish = delayed;
    return delayed;
  }

  void _publishCurrentUser() {
    final User user = getUser();
    if (user != _onUserChange.value && !_onUserChange.isClosed) {
      _tokenCounter++;
      _onUserChange.add(user);
    }
  }

  /// The delay before the [changesInARow]th unannounced user of a run is published: 1 second for the second, growing
  /// by half each time, at most a minute (the bounds of Firestore's stream backoff, without the jitter).
  static Duration _uidChangeDelay(int changesInARow) {
    double ms = 1000;
    for (int i = 2; i < changesInARow && ms < 60000; i++) {
      ms *= 1.5;
    }
    return Duration(milliseconds: ms < 60000 ? ms.round() : 60000);
  }

  @override
  void invalidateToken() => _forceRefresh = true;

  /// Returns the current [User] as obtained from the given [FirebaseApp]
  /// instance.
  User getUser() {
    final String? uid = authProvider.uid;
    return uid != null ? User(uid) : User.unauthenticated;
  }

  @override
  Stream<User> get onChange => _onUserChange;
}
