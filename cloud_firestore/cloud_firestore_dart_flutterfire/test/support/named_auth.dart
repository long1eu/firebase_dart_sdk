// A firebase_auth platform for the tests of #485: it keeps the signed-in user by app name, as the native plugins
// do. A FirebaseAuth that firebase_auth kept from an earlier app of a name therefore shows the user of whichever
// app has the name now, which the pure-Dart Auth of this repository no longer does (its client serves one app
// only). Everything above this class is the real firebase_auth: FirebaseAuth.instanceFor, currentUser,
// idTokenChanges and User.getIdToken.

import 'dart:async';
import 'dart:convert';

import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core/firebase_core.dart';

class NamedAuth extends FirebaseAuthPlatform {
  /// The object to register: `FirebaseAuthPlatform.instance = NamedAuth()`.
  NamedAuth() : _name = null, super();

  NamedAuth._(FirebaseApp app) : _name = app.name, super(appInstance: app);

  final String? _name;

  static final Map<String, String?> _users = <String, String?>{};
  static final Map<String, List<NamedAuth>> _delegates =
      <String, List<NamedAuth>>{};

  /// How often firebase_auth asked the platform for the Auth of an app, and how often for a stream of its user.
  /// A FirebaseAuth asks for the first when it is first used, not when `FirebaseAuth.instanceFor` returns it.
  static int delegatesMade = 0;
  static int listens = 0;

  /// The streams of a user that somebody listens to now.
  static int listening = 0;

  /// Everything a FirebaseAuth can be asked through a provider, in one number: unchanged means "not asked".
  static int get asked => delegatesMade + listens;

  final List<StreamController<UserPlatform?>> _controllers =
      <StreamController<UserPlatform?>>[];

  /// Signs [uid] in on the app called [name] (null: signs out), and tells every FirebaseAuth of that name.
  static void signIn(String name, String? uid) {
    _users[name] = uid;
    for (final NamedAuth delegate in List<NamedAuth>.of(
      _delegates[name] ?? const <NamedAuth>[],
    )) {
      for (final StreamController<UserPlatform?> controller
          in delegate._controllers) {
        if (!controller.isClosed) {
          controller.add(delegate.currentUser);
        }
      }
    }
  }

  @override
  FirebaseAuthPlatform delegateFor({required FirebaseApp app}) {
    delegatesMade++;
    final NamedAuth delegate = NamedAuth._(app);
    (_delegates[app.name] ??= <NamedAuth>[]).add(delegate);
    return delegate;
  }

  @override
  FirebaseAuthPlatform setInitialValues({
    InternalUserDetails? currentUser,
    String? languageCode,
  }) => this;

  @override
  UserPlatform? get currentUser {
    final String? uid = _users[_name];
    return uid == null ? null : _NamedUser(this, uid);
  }

  @override
  Stream<UserPlatform?> idTokenChanges() {
    listens++;
    late final StreamController<UserPlatform?> controller;
    controller = StreamController<UserPlatform?>.broadcast(
      onListen: () {
        listening++;
        scheduleMicrotask(() {
          if (!controller.isClosed) {
            controller.add(currentUser);
          }
        });
      },
      onCancel: () => listening--,
    );
    _controllers.add(controller);
    return controller.stream;
  }

  /// As the method channel delegate: the streams of a disposed FirebaseAuth end.
  @override
  Future<void> dispose() async {
    _delegates[_name]?.remove(this);
    for (final StreamController<UserPlatform?> controller in _controllers) {
      await controller.close();
    }
  }
}

class _NoMultiFactor extends MultiFactorPlatform {
  _NoMultiFactor(super.auth);
}

class _NamedUser extends UserPlatform {
  _NamedUser(FirebaseAuthPlatform auth, String uid)
    : super(
        auth,
        _NoMultiFactor(auth),
        InternalUserDetails(
          userInfo: InternalUserInfo(
            uid: uid,
            isAnonymous: false,
            isEmailVerified: false,
          ),
          providerData: <Map<Object?, Object?>?>[],
        ),
      );

  static String _part(Object json) =>
      base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');

  /// An unsigned ID token that names the user, as the tokens of firebase_auth do.
  @override
  Future<String?> getIdToken(bool forceRefresh) async =>
      '${_part(<String, Object?>{'alg': 'none'})}.'
      '${_part(<String, Object?>{'sub': uid, 'user_id': uid})}.sig';
}
