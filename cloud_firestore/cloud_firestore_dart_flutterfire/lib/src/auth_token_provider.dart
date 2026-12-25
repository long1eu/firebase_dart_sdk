import 'dart:async';

import 'package:_flutterfire_app_binding/_flutterfire_app_binding.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_auth/firebase_auth.dart' as flutterfire;
import 'package:firebase_core/firebase_core.dart' as flutterfire;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:meta/meta.dart' show internal;

import 'auth_lookup.dart';

/// What [FlutterFireAuthTokenProvider] needs of a signed-in user: the id and the ID token.
///
/// The provider made with [FlutterFireAuthTokenProvider.new] wraps the `User` of `firebase_auth`. Implement it
/// yourself to drive the provider from another source, or from a test:
///
/// ```dart
/// class FakeUser implements IdTokenUser {
///   FakeUser(this.uid);
///
///   @override
///   final String uid;
///
///   @override
///   Future<String?> getIdToken({required bool forceRefresh}) async =>
///       'token-of-$uid';
/// }
/// ```
abstract interface class IdTokenUser {
  /// The id of the user.
  String get uid;

  /// The ID token of the user, refreshed when it expired or when [forceRefresh] is set.
  Future<String?> getIdToken({required bool forceRefresh});
}

/// Thrown by a [FlutterFireAuthTokenProvider] that was closed with a user signed in: its source is gone
/// (`idTokenChanges()` of the plugin ended because the `FirebaseApp` was deleted and its `FirebaseAuth`
/// disposed), or the provider was disposed.
///
/// A [StateError]: the provider is not usable again. Make a new one for the new `FirebaseAuth`, on a new
/// `firebase_app_dart` app.
class FlutterFireAuthProviderClosedError extends StateError {
  /// Creates the error; [message] says how the provider was closed.
  FlutterFireAuthProviderClosedError(super.message);
}

/// A token provider for `cloud_firestore_dart` that takes the user and the ID token from the official
/// `firebase_auth` plugin.
///
/// Firestore sends the ID token of the plugin's signed-in user with every request, so the security rules see the
/// same `request.auth` as with the official Firestore plugin, and it follows sign-in, sign-out and a switch of
/// users the way it does with `FirebaseAuth` of `firebase_auth_providers_dart`: the streams restart with the
/// new identity and the pending writes of each user stay with that user.
///
/// Make it the token provider of the `firebase_app_dart` app before the Firestore instance of that app is
/// created. `FlutterFireBridge.firestore` does that for you.
///
/// ```dart
/// final FlutterFireAuthTokenProvider provider =
///     FlutterFireAuthTokenProvider(FirebaseAuth.instance);
/// dartApp.authProvider = provider;
/// final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(app: dartApp);
/// ```
///
/// **How it follows the user.** The provider listens to `idTokenChanges()` of the plugin. When the uid changes
/// (a sign-in, a sign-out, another user) it takes the new user over and emits on [onTokenChanged], in the same
/// call, so Firestore reads the new [uid] when it handles the event. A refresh of the token of the same user is
/// emitted too (Firestore restarts its streams with the fresh token, as it does with `FirebaseAuth`).
///
/// **The gap after a sign-in.** The plugin completes `signInWith...()` before its `idTokenChanges()` event arrives.
/// Until that event, Firestore still works for the previous user (or for nobody). [getAccessToken] does not hand
/// out the token of the new user in that gap: it waits for the event, which switches Firestore first. A write
/// that you issue right after `await signIn...()` is still recorded for the previous user; call
/// [waitForCurrentUser] first. So is one issued in a listener of the plugin's `authStateChanges()`,
/// `idTokenChanges()` or `userChanges()` that runs before the `idTokenChanges()` event has reached this provider
/// (the plugin's auth-state event came first, or the listener was registered before the provider was made): the
/// provider listens to `idTokenChanges()` only. Call [waitForCurrentUser] at the start of such a listener.
///
/// **When the source ends.** The provider lives as long as its source. When `idTokenChanges()` ends, it is
/// closed for good ([isClosed]): [uid] is null, [onTokenChanged] emits a sign-out and ends, and
/// [getAccessToken] and [waitForCurrentUser] throw a [FlutterFireAuthProviderClosedError] at once, so Firestore
/// fails its requests instead of sending them for a user the provider no longer follows. A provider that is
/// closed while nobody is signed in stays signed out instead: [getAccessToken] keeps throwing
/// [FirebaseNoSignedInUserException], so requests that need no user still work. The plugin ends the
/// stream when the `FirebaseApp` is deleted, also when the delete then fails (the default app outside the web).
/// A `FirebaseAuth` object of a deleted app must not be asked again: `firebase_auth` attaches it to the next app
/// of the same name, whose signed-in user can be somebody else. [dispose] closes the provider the same way.
///
/// **Bound to its app, or not made.** The provider remembers the platform app of the name of `auth.app` when it
/// is made: the object of the `firebase_core` implementation (`FirebasePlatform.instance.app(name)`) when two
/// lookups return the same object, otherwise, on the web, the JavaScript app of `firebase_core_web` (compared
/// with `===`). An app that is deleted and created again under the same name is another object. Before each use
/// of the `FirebaseAuth` ([uid], [isClosed], [getAccessToken], [waitForCurrentUser]), at each event and when the
/// stream ends, the provider is closed when the app of that name is gone or is another one, on every platform.
/// The close comes with the next of those calls, not at the moment of the delete. There is no provider without
/// that identity: the constructor throws where `firebase_core` gives none (see [FlutterFireAuthTokenProvider.new]).
/// A provider of [FlutterFireAuthTokenProvider.fromSource] has no app: its caller owns the source.
///
/// **Its `FirebaseAuth` must still be the one of its app.** Before each use of the `FirebaseAuth` (not at the
/// events), on every platform, the provider is also closed when
/// its `FirebaseAuth` is no longer the one that `firebase_auth` keeps for the app name: the provider asks
/// `firebase_auth` for that object in a way that cannot create one (see below). That closes it while
/// `FirebaseApp.delete()` runs and the app is still there: `firebase_auth` has disposed the object by then, and
/// asking it for its user would make it set itself up again for the app being deleted. When the lookup cannot
/// tell, the identity of the app decides. A fake `FirebaseAuth` whose `app` names a real app is not the object
/// `firebase_auth` keeps, so a provider made on it is closed.
///
/// **On the web** the end of the stream says nothing: `firebase_auth_web` also ends it when other listeners of
/// `idTokenChanges()` and `userChanges()` cancel, with the app alive and the user signed in, and does not end
/// it when the app is deleted. There the provider listens again when the stream ends. A `FirebaseAuth` that was
/// replaced is never asked: on the web, asking it would cut the listeners of the new app off their streams. On
/// the web the provider also never cancels its subscription, not in [dispose] either: it drops it and ignores
/// its events. The cancel handler of `firebase_auth_web` closes streams by app name, those of a new app included,
/// and can throw an error that nothing catches. Off the web a provider closed by its identity cancels its
/// subscription.
///
/// **Nothing here creates a `FirebaseAuth`.** The lookup gives `FirebaseAuth.instanceFor` an app that answers its
/// name once and throws at anything after it: `firebase_auth` (5.0.0 to 7.x) returns the object it keeps, or
/// reads the name a second time to make one and throws before it stores anything. The provider checks, once per
/// process, that the installed `firebase_auth` behaves so; when it does not, or a lookup does something else,
/// nothing is concluded from the lookup: the identity alone decides.
///
/// **Whose token it is.** A token is only returned for [uid]. The ID token of `firebase_auth` names its user
/// (the `sub` claim), and a token that names another user, or none, is never returned: the plugin fetches the
/// token of whoever is signed in natively, which `FirebaseAuth.currentUser` does not always show.
class FlutterFireAuthTokenProvider implements AuthTokenProvider {
  /// Creates the provider for [auth], for example `FirebaseAuth.instance`.
  ///
  /// It starts listening to `auth.idTokenChanges()` at once. Off the web it stops in [dispose] or when the
  /// stream ends; on the web it listens again when the stream ends, and a provider that is closed or disposed
  /// ignores the events instead of cancelling (see the class documentation).
  ///
  /// The provider has the identity of the app of [auth], or it is not made. Before [auth] is asked for a user or
  /// a stream, in this order:
  ///
  /// * what `auth.app.name` throws goes on as it is (a fake `FirebaseAuth` without an app: use
  ///   [FlutterFireAuthTokenProvider.fromSource]);
  /// * what `Firebase.app(name)` throws goes on as it is: a `FirebaseException` with the code `no-app` when the
  ///   app of [auth] no longer exists;
  /// * a `FirebaseException` of the plugin `cloud_firestore_dart_flutterfire` with the code `unsupported-core`
  ///   is thrown when `firebase_core` has the app but gives no identity of it: its `app()` returns a new object
  ///   at each call and there is no JavaScript app of the name (a fake of `FirebasePlatform`: return the same
  ///   object from `app()` for as long as the app lives), or the app that identifies the name has another name
  ///   or other options than the app `Firebase.app` returned (a replaced `FirebasePlatform.instance`, or a fake
  ///   core next to a JavaScript app of the name; the JavaScript app is compared by name, API key and app id).
  ///   When `FirebasePlatform.instance` does not have the app at all, the code is `no-app`.
  ///
  /// Two apps of one name with equal options in two cores cannot be told apart.
  factory FlutterFireAuthTokenProvider(
    flutterfire.FirebaseAuth auth, {
    Duration userChangeTimeout = const Duration(seconds: 10),
  }) {
    return providerOfAuth(
      auth,
      userChangeTimeout: userChangeTimeout,
      web: kIsWeb,
    );
  }

  /// Creates the provider from a user source: [currentUser] returns the user that is signed in now, and
  /// [idTokenChanges] emits the user (null when signed out) after a sign-in, a sign-out and a token refresh.
  ///
  /// [idTokenChanges] may start with the current user, as the stream of `firebase_auth` does; that first event is
  /// not passed on when it is the user [currentUser] returned at construction.
  ///
  /// [userChangeTimeout] bounds the waits for an event that [currentUser] announces (see [getAccessToken] and
  /// [waitForCurrentUser]).
  ///
  /// The provider is closed when [idTokenChanges] ends (see the class documentation), and [dispose] cancels
  /// its subscription to [idTokenChanges] on every platform. So do not pass `FirebaseAuth.idTokenChanges()`
  /// here on the web: the stream can end with the app alive, which closes this provider for good, and the
  /// cancel runs the cancel handler of `firebase_auth_web`, which the constructor for a `FirebaseAuth` avoids.
  /// Use that constructor for the plugin. A token that is a JWT
  /// with a `sub` (or `user_id`) claim is only returned when the claim is the uid of its user; a token of
  /// another form is returned as it is.
  FlutterFireAuthTokenProvider.fromSource({
    required IdTokenUser? Function() currentUser,
    required Stream<IdTokenUser?> idTokenChanges,
    Duration userChangeTimeout = const Duration(seconds: 10),
  }) : this._(
         currentUser: currentUser,
         idTokenChanges: () => idTokenChanges,
         userChangeTimeout: userChangeTimeout,
         requireUidInToken: false,
         check: null,
         eventCheck: null,
         relisten: false,
         neverCancel: false,
         appName: null,
         appOptions: null,
       );

  FlutterFireAuthTokenProvider._({
    required IdTokenUser? Function() currentUser,
    required Stream<IdTokenUser?> Function() idTokenChanges,
    required this.userChangeTimeout,
    required bool requireUidInToken,
    required SourceState Function()? check,
    required SourceState Function()? eventCheck,
    required bool relisten,
    required bool neverCancel,
    required String? appName,
    required flutterfire.FirebaseOptions? appOptions,
  }) : _currentUser = currentUser,
       _idTokenChanges = idTokenChanges,
       _requireUidInToken = requireUidInToken,
       _check = check,
       _eventCheck = eventCheck,
       _relisten = relisten,
       _neverCancel = neverCancel,
       _appName = appName,
       _appOptions = appOptions {
    if (_sourceState() == SourceState.gone) {
      // Made for a FirebaseAuth that is already replaced (while the delete of its app runs): closed from the
      // start, and the object is not asked.
      _closed = _sourceGone;
      _firstEvent.complete();
      unawaited(_tokenChanges.close());
      return;
    }
    _user = currentUser();
    _subscription = _listen();
  }

  StreamSubscription<IdTokenUser?> _listen() => _idTokenChanges().listen(
    _onIdTokenChanged,
    onError: _onSourceError,
    onDone: _onSourceDone,
  );

  /// The text of the [AuthTokenChange] that [onTokenChanged] emits for a signed-in user.
  ///
  /// `firebase_auth` reports a change of the token without the token itself, and the event must be emitted
  /// right away (see the class documentation), so the event does not carry the ID token: call [getAccessToken]
  /// for it. After a sign-out the event holds an empty token, as the interface says.
  static const String changedTokenMarker = 'flutterfire-bridge:token-changed';

  /// How long [getAccessToken] and [waitForCurrentUser] wait for the plugin to report a user it already
  /// returns from `currentUser`.
  final Duration userChangeTimeout;

  final IdTokenUser? Function() _currentUser;

  /// The stream of the source, asked again when the stream ended with the source alive (the web).
  final Stream<IdTokenUser?> Function() _idTokenChanges;

  /// Whether a token that does not name its user is refused (the tokens of `firebase_auth` always do).
  final bool _requireUidInToken;

  /// Whether the source is still there, asked before each use of the source, at each event and at the end of
  /// the stream. Null for a provider of [FlutterFireAuthTokenProvider.fromSource], where nothing can be checked:
  /// only the end of the stream closes the provider then.
  final SourceState Function()? _check;

  /// The part of [_check] that runs at each event of the source: the identity of the app. Null for a provider
  /// of [FlutterFireAuthTokenProvider.fromSource].
  final SourceState Function()? _eventCheck;

  /// The name of the FlutterFire app the provider was made for, and the options that app had then. Null for a
  /// provider of [FlutterFireAuthTokenProvider.fromSource], which has no app.
  final String? _appName;
  final flutterfire.FirebaseOptions? _appOptions;

  /// Whether the provider listens again when the stream ends and [_check] says the source is there (the web).
  final bool _relisten;

  /// Whether the subscription is dropped instead of cancelled (the web, for a `FirebaseAuth`).
  final bool _neverCancel;

  /// How often in a row the stream ended without an event, so that a stream that ends at once is not listened
  /// to forever.
  int _endsWithoutEvent = 0;
  static const int _maxEndsWithoutEvent = 3;

  /// Synchronous, like the stream of `FirebaseAuth`: Firestore hears about a new user in the call that
  /// changed [_user].
  final StreamController<AuthTokenChange> _tokenChanges =
      StreamController<AuthTokenChange>.broadcast(sync: true);
  final Completer<void> _firstEvent = Completer<void>();

  /// Whether a [getAccessToken] call waited [userChangeTimeout] for the first event in vain.
  bool _firstEventTimedOut = false;
  final List<Completer<void>> _userWaiters = <Completer<void>>[];
  StreamSubscription<IdTokenUser?>? _subscription;

  /// The user Firestore works for: the one of the last event (or of [_currentUser] at construction).
  IdTokenUser? _user;
  bool _sawFirstEvent = false;
  bool _disposed = false;

  /// Why the provider is closed, or null while its source lives. Never reset.
  String? _closed;

  /// Whether nobody was signed in when the provider was closed: it then stays signed out.
  bool _closedSignedOut = false;

  /// Counts the changes of the uid, so that a token fetched for a user that was replaced meanwhile is dropped.
  int _generation = 0;

  /// The id of the user Firestore works for, or null when nobody is signed in or the provider [isClosed].
  ///
  /// It changes when the plugin reports a new user through `idTokenChanges()`, which can be a moment after
  /// `FirebaseAuth.currentUser` changed.
  @override
  String? get uid {
    _checkSource();
    return _user?.uid;
  }

  /// Emits after a sign-in, a sign-out (an empty token), a switch of users and a refresh of the token. The token
  /// of a signed-in user is [changedTokenMarker], not the ID token.
  @override
  Stream<AuthTokenChange> get onTokenChanged => _tokenChanges.stream;

  /// Completes when the plugin has reported its user once (the first event of `idTokenChanges()`). On the web the
  /// plugin restores a stored session only then. It also completes when the provider is closed.
  Future<void> get ready => _firstEvent.future;

  /// Whether the source of the provider is gone: `idTokenChanges()` ended (off the web), the app it was made for
  /// is gone or replaced, the `FirebaseAuth` is no longer the one of its app, or [dispose] was
  /// called. A closed provider has no user and gives no token, and stays closed.
  bool get isClosed {
    _checkSource();
    return _closed != null;
  }

  /// Returns the ID token of the user Firestore works for ([uid]), refreshed when [forceRefresh] is set.
  ///
  /// * Throws a [FlutterFireAuthProviderClosedError] at once when the provider was closed ([isClosed]) with a
  ///   user signed in, also when it is closed while the token is fetched: Firestore fails the request with
  ///   `unauthenticated`. A provider closed while nobody was signed in throws
  ///   [FirebaseNoSignedInUserException], as before it was closed.
  /// * Throws a [FirebaseNoSignedInUserException] when nobody is signed in: Firestore then sends the request without a
  ///   token. While the plugin has not reported its user once ([ready]) and nobody is signed in yet, the call
  ///   first waits for that event, up to [userChangeTimeout] (once: after a wait that ran out, later calls
  ///   answer at once): on the web the stored session is restored only
  ///   then, and a request issued at start would go out without the user.
  /// * When the plugin has another user than [uid] (its event is on its way), it waits for that event, up to
  ///   [userChangeTimeout], and answers for the user of the event. It throws a [TimeoutException] when the event
  ///   does not come.
  /// * When the user changes while the token is fetched, the token is dropped and the token of the new user is
  ///   returned.
  /// * When the token names another user than [uid] (its `sub` claim), it is dropped the same way: the call
  ///   waits for the event of that user, and throws a [TimeoutException] when it does not come. A token of
  ///   `firebase_auth` that names no user throws a [StateError].
  /// * Errors of the plugin (a `FirebaseAuthException`, for example `network-request-failed` or
  ///   `user-token-expired`) are passed on: Firestore fails the request with `unauthenticated`. The plugin signs
  ///   the user out by itself when the session ended, and the provider follows its event.
  @override
  Future<IdTokenResult> getAccessToken({required bool forceRefresh}) async {
    _checkSource();
    if (_user == null && !_firstEvent.isCompleted && !_firstEventTimedOut) {
      // The plugin has not reported its user yet (on the web a stored session is restored only then): a
      // request issued at start waits for it instead of going out without the user. Once that wait ran
      // out, later calls do not wait again: a source that stays silent delays the first answer only.
      await ready.timeout(
        userChangeTimeout,
        onTimeout: () {
          _firstEventTimedOut = true;
        },
      );
      _checkSource();
    }
    if (_closedSignedOut) {
      // Never a token, and nothing to protect: requests without a user go on.
      throw FirebaseNoSignedInUserException('No user is signed in.');
    }
    _checkOpen();
    final IdTokenUser? user = _user;
    if (user == null) {
      throw FirebaseNoSignedInUserException('No user is signed in.');
    }
    if (_liveCurrentUser()?.uid != user.uid) {
      await _nextUserChange();
      return getAccessToken(forceRefresh: forceRefresh);
    }
    final int generation = _generation;
    final String? token = await user.getIdToken(forceRefresh: forceRefresh);
    if (generation != _generation) {
      // The user changed while the token was fetched: answer for the current user.
      return getAccessToken(forceRefresh: false);
    }
    // First of all, the source: when it ended during the fetch, the token may be of the next app of that name.
    if (_liveCurrentUser()?.uid != user.uid) {
      // The plugin switched users during the fetch, and the token may be of the new user.
      await _nextUserChange();
      return getAccessToken(forceRefresh: false);
    }
    if (token == null || token.isEmpty) {
      throw StateError('firebase_auth returned no ID token for the user.');
    }
    final IdTokenResult result = IdTokenResult(token);
    // The uid the token was fetched for. currentUser cannot stand in for it: the plugin fetches the token of
    // whoever is signed in natively, and its currentUser can show a user that is no longer that one.
    final String? tokenUid = _uidOf(result);
    if (tokenUid == null) {
      if (_requireUidInToken) {
        throw StateError(
          'firebase_auth returned an ID token that does not name its user.',
        );
      }
    } else if (tokenUid != user.uid) {
      // The token of another user: never under this uid. Its event switches Firestore first.
      await _nextUserChange();
      return getAccessToken(forceRefresh: false);
    }
    return result;
  }

  /// Completes when the provider works for the user that `FirebaseAuth.currentUser` returns now, and Firestore had
  /// a turn of the event loop to queue the switch. Call it after a sign-in or a sign-out when the next Firestore
  /// write must belong to the new user:
  ///
  /// ```dart
  /// await FirebaseAuth.instance.signInAnonymously();
  /// await provider.waitForCurrentUser();
  /// await firestore.doc('users/${provider.uid}').set(<String, Object?>{'seen': true});
  /// ```
  ///
  /// Throws a [TimeoutException] when the plugin does not report the user within [userChangeTimeout], and a
  /// [FlutterFireAuthProviderClosedError] when the provider [isClosed].
  Future<void> waitForCurrentUser() async {
    while (_liveCurrentUser()?.uid != _user?.uid) {
      await _nextUserChange();
    }
    await Future<void>.delayed(Duration.zero);
    _checkSource();
    _checkOpen();
  }

  /// The name of the FlutterFire app this provider was made for (the app of its `FirebaseAuth`), as that app
  /// has it, not trimmed. Null for a provider of [FlutterFireAuthTokenProvider.fromSource].
  ///
  /// For `FlutterFireBridge.firestore`, which reuses a provider only for the app it was made for.
  @internal
  String? get appName => _appName;

  /// Closes the provider for good when the FlutterFire app of its name no longer has the options it had when
  /// the provider was made, or when `Firebase.app` of that name throws; returns whether it did. False, and
  /// nothing is checked, for a provider of [FlutterFireAuthTokenProvider.fromSource] and for one that is closed
  /// already.
  ///
  /// The provider asks about its own app: nothing is passed in. The identity of the app, which is checked at
  /// each use, does not see this case: a core that keeps one object per name, or an app that was removed and
  /// made again without `FirebaseApp.delete`. For `FlutterFireBridge.firestore`, where a provider is reused.
  @internal
  bool closeIfAppChanged() {
    final String? name = _appName;
    final flutterfire.FirebaseOptions? options = _appOptions;
    if (name == null || options == null || _closed != null) {
      return false;
    }
    bool same = false;
    try {
      same = flutterfire.Firebase.app(name).options == options;
    } on Object {
      // The app cannot be found: not known to be the one of the provider.
    }
    if (same) {
      return false;
    }
    _closeForGoneSource();
    return true;
  }

  /// The user of the plugin. The source is checked first, each time: a `FirebaseAuth` that was replaced must
  /// not be asked.
  IdTokenUser? _liveCurrentUser() {
    _checkSource();
    _checkOpen();
    return _currentUser();
  }

  /// Closes the provider ([isClosed]) and ends [onTokenChanged], after a sign-out event when a user was signed
  /// in. It cancels the subscription to the source, except on the web for a provider of a `FirebaseAuth`: there
  /// the subscription is dropped and its events are ignored (see the class documentation). Terminate the
  /// Firestore instances that use the provider first: they keep calling [getAccessToken], which throws a
  /// [FlutterFireAuthProviderClosedError] from now on.
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    // On the web the subscription is dropped, never cancelled: see _checkSource.
    final bool cancel = !_neverCancel;
    _close('The FlutterFireAuthTokenProvider was disposed.');
    final StreamSubscription<IdTokenUser?>? subscription = _subscription;
    _subscription = null;
    if (cancel) {
      await subscription?.cancel();
    }
    await _tokenChanges.close();
  }

  /// The end of the stream. Where that is the end of the source, no event follows, so [_user] would stay what
  /// it is while the plugin moves on: the provider is closed. Where the stream also ends with the source alive
  /// (the web), the provider listens again unless the source is gone.
  void _onSourceDone() {
    if (_closed != null) {
      return;
    }
    if (_relisten && _endsWithoutEvent < _maxEndsWithoutEvent) {
      if (_sourceState() == SourceState.there) {
        _endsWithoutEvent++;
        try {
          // The new stream starts with the current user: not a token refresh.
          _sawFirstEvent = false;
          _subscription = _listen();
          return;
        } on Object {
          // The plugin has no stream for this app any more.
        }
      }
    }
    _close(
      'The idTokenChanges() stream of this FlutterFireAuthTokenProvider ended: the FirebaseApp was deleted, or '
      'its FirebaseAuth disposed. The provider gives no token any more.',
    );
    unawaited(_tokenChanges.close());
  }

  /// What [check] (by default [_check]) says, [SourceState.unknown] without one. A throw of the check counts as
  /// gone.
  SourceState _sourceState([SourceState Function()? check]) {
    check ??= _check;
    if (check == null) {
      return SourceState.unknown;
    }
    try {
      return check();
    } on Object {
      return SourceState.gone;
    }
  }

  /// Closes the provider when its source is gone: its app was deleted or replaced, or (on the web) its
  /// `FirebaseAuth` is no longer the one of the app name.
  ///
  /// At an event only the identity of the app is checked ([onEvent]).
  void _checkSource({bool onEvent = false}) {
    final SourceState Function()? check = onEvent ? _eventCheck : _check;
    if (_closed != null ||
        check == null ||
        _sourceState(check) != SourceState.gone) {
      return;
    }
    _closeForGoneSource();
  }

  /// Closes the provider because its source is gone, and drops or cancels its subscription.
  void _closeForGoneSource() {
    // The sign-out event comes in a microtask: this runs in getters, also inside a listener of onTokenChanged.
    _close(_sourceGone, deferEvent: true);
    final StreamSubscription<IdTokenUser?>? subscription = _subscription;
    _subscription = null;
    if (_neverCancel) {
      // On the web the subscription is dropped, not cancelled. firebase_auth_web finds the stream controllers to
      // close in its cancel handler by app name, so the cancel of this stream, which is of the old app, would
      // close the streams of the new app of that name under its listeners. With the app alive the same handler
      // can throw (a null check on a controller it removed earlier), into the zone where the plugin made the
      // stream, which no zone of the provider catches. A late event is ignored: the provider is closed.
      return;
    }
    // Off the web the subscription to the replaced FirebaseAuth is cancelled.
    if (subscription != null) {
      unawaited(subscription.cancel().catchError((Object _) {}));
    }
  }

  static const String _sourceGone =
      'The FirebaseApp of this FlutterFireAuthTokenProvider was deleted (no app of its name exists, or another '
      'one does, or the app of its name has other options), or its FirebaseAuth is no longer the one of the '
      'app. The provider gives no token any more.';

  /// Closes the provider for good: no user, no token, and the calls that wait fail now.
  void _close(String reason, {bool deferEvent = false}) {
    if (_closed != null) {
      return;
    }
    _closed = reason;
    final bool hadUser = _user != null;
    _closedSignedOut = !hadUser;
    _user = null;
    if (!_firstEvent.isCompleted) {
      _firstEvent.complete();
    }
    if (deferEvent) {
      scheduleMicrotask(() {
        if (hadUser) {
          _emit('');
        }
        unawaited(_tokenChanges.close());
      });
    } else if (hadUser) {
      _emit('');
    }
    final List<Completer<void>> waiters = List<Completer<void>>.of(
      _userWaiters,
    );
    _userWaiters.clear();
    for (final Completer<void> waiter in waiters) {
      waiter.completeError(FlutterFireAuthProviderClosedError(reason));
    }
  }

  void _checkOpen() {
    final String? closed = _closed;
    if (closed != null) {
      throw FlutterFireAuthProviderClosedError(closed);
    }
  }

  /// The uid a JWT names (`sub`, the `user_id` of an ID token otherwise), or null for another kind of token.
  static String? _uidOf(IdTokenResult result) {
    final Object? sub = result.claims['sub'];
    if (sub is String && sub.isNotEmpty) {
      return sub;
    }
    final Object? userId = result.claims['user_id'];
    return userId is String && userId.isNotEmpty ? userId : null;
  }

  void _onIdTokenChanged(IdTokenUser? user) {
    // An event of a FirebaseAuth whose app is gone or replaced is never taken over.
    _checkSource(onEvent: true);
    if (_closed != null) {
      return;
    }
    _endsWithoutEvent = 0;
    final String? previous = _user?.uid;
    final bool first = !_sawFirstEvent;
    _sawFirstEvent = true;
    if (!_firstEvent.isCompleted) {
      _firstEvent.complete();
    }
    if (user?.uid == previous) {
      _user = user;
      if (first || user == null) {
        // The replay of the current state when listening starts, or a sign-out while signed out.
        return;
      }
      // A refresh of the token of the same user.
      _emit(changedTokenMarker);
      return;
    }
    _user = user;
    _generation++;
    _emit(user == null ? '' : changedTokenMarker);
    final List<Completer<void>> waiters = List<Completer<void>>.of(
      _userWaiters,
    );
    _userWaiters.clear();
    for (final Completer<void> waiter in waiters) {
      waiter.complete();
    }
  }

  void _onSourceError(Object error, StackTrace stackTrace) {
    if (!_tokenChanges.isClosed) {
      _tokenChanges.addError(error, stackTrace);
    }
  }

  void _emit(String token) {
    if (!_tokenChanges.isClosed) {
      _tokenChanges.add(AuthTokenChange(token));
    }
  }

  Future<void> _nextUserChange() {
    _checkOpen();
    final Completer<void> waiter = Completer<void>();
    _userWaiters.add(waiter);
    return waiter.future.timeout(
      userChangeTimeout,
      onTimeout: () {
        _userWaiters.remove(waiter);
        throw TimeoutException(
          'firebase_auth did not report its current user through idTokenChanges().',
          userChangeTimeout,
        );
      },
    );
  }
}

/// What a check of the source of a provider says.
enum SourceState {
  /// The source is there: the provider keeps serving (and on the web listens again at the end of the stream).
  there,

  /// The source is gone: the provider is closed.
  gone,

  /// Nothing can be told: the provider is not closed by a check, and the end of the stream closes it. The
  /// answer for a provider of [FlutterFireAuthTokenProvider.fromSource], which has no check.
  unknown,
}

/// Whether [auth] is still the `FirebaseAuth` of a FlutterFire app: an app of its name exists, and the object that
/// `firebase_auth` keeps for the name is [auth]. Null when `firebase_auth` could not be asked without the risk of
/// creating one (see [AuthLookup]). It throws when `auth.app` cannot be read.
///
/// Nothing here creates a `FirebaseAuth` or asks [auth] for its platform object: `app` is a field, and [lookup]
/// (by default [AuthLookup.plugin]) cannot create. Not exported.
bool? authIsOfItsApp(flutterfire.FirebaseAuth auth, {AuthLookup? lookup}) {
  final String name = auth.app.name;
  if (!flutterfire.Firebase.apps.any(
    (flutterfire.FirebaseApp app) => app.name == name,
  )) {
    return false;
  }
  final AuthLookupAnswer answer = (lookup ?? AuthLookup.plugin).find(name);
  return switch (answer.kind) {
    AuthLookupKind.found => identical(answer.auth, auth),
    AuthLookupKind.absent => false,
    AuthLookupKind.unknown => null,
  };
}

/// The plugin of the `unsupported-core` exception of this package.
const String bridgePlugin = 'cloud_firestore_dart_flutterfire';

/// The constructor of [FlutterFireAuthTokenProvider], with the platform as an argument: the identity of the app
/// of [auth] first, then the provider, or a throw and nothing made. Not exported.
///
/// In this order, and before [auth] is asked for a user or a stream:
///
/// 1. `auth.app.name` throws: that error goes on.
/// 2. `Firebase.app(name)` throws: that error goes on (`no-app` when there is no app of the name).
/// 3. [AppIdentity.of] with the options of that app throws: `unsupported-core` when neither the Dart core nor
///    the JavaScript app gives a stable object, or when the app that identifies the name is another app;
///    `no-app` when `FirebasePlatform.instance` does not have the app.
FlutterFireAuthTokenProvider providerOfAuth(
  flutterfire.FirebaseAuth auth, {
  required Duration userChangeTimeout,
  required bool web,
}) {
  final String name = auth.app.name;
  final flutterfire.FirebaseOptions options = flutterfire.Firebase.app(
    name,
  ).options;
  final AppIdentity identity = AppIdentity.of(
    name,
    options,
    plugin: bridgePlugin,
    package: bridgePlugin,
    made: 'a token provider',
  );
  return providerOfPlugin(
    auth,
    userChangeTimeout: userChangeTimeout,
    web: web,
    isLive: () => authIsOfItsApp(auth),
    identity: identity,
    appName: name,
    options: options,
  );
}

/// The provider of [auth] once the identity of its app is known ([providerOfAuth]), with the platform, the
/// lookup and the identity as arguments. Not exported.
///
/// * [identity]: the provider is closed once the app of its name is gone or another one, on every platform. It
///   is required: there is no provider of a `FirebaseAuth` without the identity of its app.
/// * [appName] and [options]: the app the provider was made for, for
///   [FlutterFireAuthTokenProvider.closeIfAppChanged] and [FlutterFireAuthTokenProvider.appName].
/// * Before each use of [auth] the provider asks [identity], then [isLive] (true: [auth] is the `FirebaseAuth`
///   of its app; false: it is not, the provider is closed; null: unknown, the identity decided; a throw counts
///   as false). At an event only the identity is checked. A provider whose first check says "gone" is closed
///   from the start, and [auth] is not asked.
/// * On the [web] it listens again when the stream ends while the source is there, and never cancels its
///   subscription. Off the web the end of `idTokenChanges()` closes the provider.
FlutterFireAuthTokenProvider providerOfPlugin(
  flutterfire.FirebaseAuth auth, {
  required Duration userChangeTimeout,
  required bool web,
  required bool? Function() isLive,
  required AppIdentity identity,
  required String appName,
  required flutterfire.FirebaseOptions options,
}) {
  SourceState ofIdentity() =>
      identity.isCurrent ? SourceState.there : SourceState.gone;
  // The identity of the app, then the lookup that cannot create (false: gone; unknown: the identity decided).
  // The lookup is what keeps the provider from asking a FirebaseAuth that firebase_auth already disposed while
  // FirebaseApp.delete() runs (the app is still there then): its currentUser would resolve its delegate again,
  // which makes the pure-Dart Auth create a client for the app being deleted that the next app of the name
  // inherits.
  SourceState check() {
    if (!identity.isCurrent || isLive() == false) {
      return SourceState.gone;
    }
    return SourceState.there;
  }

  return FlutterFireAuthTokenProvider._(
    currentUser: () => _FlutterFireUser.wrap(auth.currentUser),
    idTokenChanges: () => auth.idTokenChanges().map(_FlutterFireUser.wrap),
    userChangeTimeout: userChangeTimeout,
    requireUidInToken: true,
    check: check,
    eventCheck: ofIdentity,
    relisten: web,
    neverCancel: web,
    appName: appName,
    appOptions: options,
  );
}

class _FlutterFireUser implements IdTokenUser {
  _FlutterFireUser(this._user);

  static IdTokenUser? wrap(flutterfire.User? user) =>
      user == null ? null : _FlutterFireUser(user);

  final flutterfire.User _user;

  @override
  String get uid => _user.uid;

  @override
  Future<String?> getIdToken({required bool forceRefresh}) =>
      _user.getIdToken(forceRefresh);
}
