// File created by
// Lung Razvan <long1eu>
// on 17/09/2018

import 'dart:async';

import 'package:cloud_firestore_dart/src/firebase/firestore/auth/credentials_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/auth/user.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/redact_tokens.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_app_dart/internal.dart';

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
    _published = getUser();
    _userChanges = StreamController<User>.broadcast(
      // A listener that comes back after the last one left must get updates
      // again, so tracking restarts on listen.
      onListen: _subscribeToTokenChanges,
      // Like Java's removeChangeListener: stop receiving auth changes once the
      // (only) listener is gone.
      onCancel: _unsubscribeFromTokenChanges,
      // Synchronous: the client hears of a new user inside the event of the auth provider and queues the switch
      // there, before the app's own code runs (the JS, Android and iOS SDKs queue the change in their token
      // listener). With an asynchronous subject the switch was queued a microtask or two later, behind a write
      // that a listener of the app issued for the new user in the turn of the event.
      //
      // A plain controller, and the first user of a listener handed over in [onChange]: a seeded `BehaviorSubject`
      // delivers its seed a microtask after the listener subscribed, and keeps every event that comes before that
      // microtask behind it. A change in the step that created the client reached the client a microtask late, behind
      // what the app requested after the event.
      sync: true,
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
        if (!_userChanges.isClosed) {
          _publish(getUser());
        }
      });
    }
  }

  void _unsubscribeFromTokenChanges() {
    _tokenSubscription?.cancel();
    _tokenSubscription = null;
    _wasUnsubscribed = true;
    _cancelPendingPublish();
  }

  /// The last listener left (the client's shutdown): a delayed publication is dropped with its timer, and the
  /// requests that wait for it fail at once.
  void _cancelPendingPublish() {
    _pendingPublishTimer?.cancel();
    _pendingPublishTimer = null;
    final Completer<void>? pending = _pendingPublish;
    _pendingPublish = null;
    pending?.complete();
  }

  /// The credential changes (sign-in / sign-out, token changes), delivered inside [_publish]. Without the first user
  /// of a listener: see [onChange].
  late final StreamController<User> _userChanges;

  /// The user published last; at first the user the provider showed when this was created.
  late User _published;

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
  Completer<void>? _pendingPublish;
  Timer? _pendingPublishTimer;

  /// The listener registered with FirebaseApp; used to stop receiving auth
  /// changes once changeListener is removed.
  ///
  /// The user is published on [onChange] before this returns: the provider's event and the client's switch are one
  /// step. What remains outside of it is a listener of the provider's `onTokenChanged` that was registered before
  /// this one: it runs first, and what it requests from Firestore inside the event is still queued for the earlier
  /// user.
  void tokenObserver(AuthTokenChange tokenResult) {
    _tokenCounter++;
    _publish(getUser());
  }

  /// The users to publish that were handed over while [_publish] was delivering one.
  final List<User> _toPublish = <User>[];
  bool _publishing = false;

  /// Publishes [user] on [onChange]. The listeners run inside this call, since the subject is synchronous. A
  /// listener that causes another publication (it signs out, or asks for a token while the provider shows another
  /// user) does not fire the subject from inside its own event, which a synchronous broadcast controller refuses
  /// with a `StateError`: that user is published when the event that is being delivered returns, in order and still
  /// in the same synchronous run. What a listener throws goes to its zone, not to the caller.
  void _publish(User user) {
    _toPublish.add(user);
    if (_publishing) {
      return;
    }
    _publishing = true;
    Object? failure;
    StackTrace? failureStack;
    try {
      while (_toPublish.isNotEmpty) {
        final User next = _toPublish.removeAt(0);
        if (_userChanges.isClosed) {
          continue;
        }
        try {
          _published = next;
          _userChanges.add(next);
        } catch (error, stackTrace) {
          // Not expected: what a listener throws goes to its zone, and what the error handler of that zone throws to
          // the zone around it. Should `add` throw all the same, the users still to publish are published (the client
          // must end on the last one), and the first such error is thrown once they are.
          failure ??= error;
          failureStack ??= stackTrace;
        }
      }
    } finally {
      _publishing = false;
    }
    if (failure != null) {
      Error.throwWithStackTrace(failure, failureStack!);
    }
  }

  /// Fetches the token for the request's user: the user last published on [onChange] at the moment this getter is
  /// called (for a stream, when gRPC asks for its metadata, which may be after the stream was started).
  ///
  /// Second line against a provider that shows a new user before it announces it, or never announces it (a failed
  /// write of a sign-in): the provider's uid and the last published user are compared with the request's user before
  /// and after each fetch. When they differ the provider's user is published on [onChange] (unless the provider
  /// announced it itself), so the client switches to it, and the request fails with
  /// [CredentialsUserChangedException] instead of getting the token.
  ///
  /// What holds, and what does not:
  /// - No write of the earlier user's queue goes out with the new user's token. A stream started for the earlier
  ///   user whose token is asked for after the new user was published opens as the new user, but only its handshake
  ///   or listen goes on it before the client's switch closes it; the queued writes are not sent on it.
  /// - The Listen and Write streams retry the failed request after the switch. A unary call (Lite, an aggregation,
  ///   the reads of a transaction) gets `UNAVAILABLE` as its result.
  /// - A change from A to B and back to A inside one fetch, with nothing announced, is not seen: the uid is A at
  ///   both comparisons, and the token is not read (no claim is used), so the request may get B's token.
  ///
  /// A provider that names no user (a null uid throughout) is never compared.
  @override
  Future<String?> get token async {
    final String? requestUid = _published.uid;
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
      authProvider.uid == uid && _published.uid == uid;

  /// Publishes the provider's user when it was not announced, then fails the request.
  Future<Never> _failForAnotherUser() async {
    if (authProvider.uid != _published.uid) {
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
    final Completer<void>? pending = _pendingPublish;
    if (pending != null) {
      return pending.future;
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
    final Completer<void> delayed = Completer<void>();
    _pendingPublish = delayed;
    _pendingPublishTimer = Timer(_uidChangeDelay(_uidChangesInARow), () {
      _pendingPublishTimer = null;
      _pendingPublish = null;
      try {
        _publishCurrentUser();
      } on Object catch (error) {
        // Only the type: the provider's message may hold a credential.
        Log.w(
          'FirebaseAuthCredentialsProvider',
          'Failed to publish the user of the auth provider: ${error.runtimeType}',
        );
      } finally {
        // The requests that wait for the publication fail in every case; none waits forever.
        delayed.complete();
      }
    });
    return delayed.future;
  }

  void _publishCurrentUser() {
    final User user = getUser();
    if (user != _published && !_userChanges.isClosed) {
      _tokenCounter++;
      _publish(user);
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

  /// A listener first gets the user published last when it subscribed, then every user published after that.
  ///
  /// The first user comes a microtask after the subscription, never inside `listen`, so the listener is set up when
  /// it runs. A user that is published before that microtask (an auth event in the synchronous step that created
  /// the client) is delivered inside its event like every other, with the first user right ahead of it: the client
  /// still gets its first user once and first, and queues the change inside the event.
  @override
  Stream<User> get onChange =>
      Stream<User>.multi((MultiStreamController<User> listener) {
        final User first = _published;
        bool firstDelivered = false;
        void deliverFirst() {
          if (!firstDelivered) {
            firstDelivered = true;
            listener.addSync(first);
          }
        }

        final StreamSubscription<User> changes = _userChanges.stream.listen((
          User user,
        ) {
          deliverFirst();
          listener.addSync(user);
        }, onDone: listener.closeSync);
        listener.onCancel = changes.cancel;
        scheduleMicrotask(deliverFirst);
      }, isBroadcast: true);
}
