// Sign-in, user switch and token refresh with a token provider whose change
// events hold a marker instead of the token, as FlutterFireAuthTokenProvider
// of cloud_firestore_dart_flutterfire does.
//
// The last group runs the provider as this package installs it behind the
// client's real connection (PersistentConnection over the FakeRtdbServer of
// the client's own tests), where the order of `unauth`, `put` and `auth` on
// the wire can be read; the fake server of harness.dart records tokens only.

// The real token source and the wire rig are not public API of the client.
// ignore_for_file: implementation_imports

import 'dart:async';
import 'dart:convert';

import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:firebase_database_dart/src/core/repo_info.dart';
import 'package:firebase_database_dart/src/realtime/auth_session.dart';
import 'package:firebase_database_dart_platform/firebase_database_dart_platform.dart';
import 'package:firebase_database_dart_platform/src/app.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../firebase_database_dart/test/realtime/persistent_connection_custom_rig.dart';
import '../../firebase_database_dart/test/realtime/wire_of.dart';
import '../../firebase_database_dart/test/util/persistent_connection_harness.dart'
    show until;
import 'harness.dart';

/// The text of the change events of `FlutterFireAuthTokenProvider`.
const String marker = 'flutterfire-bridge:token-changed';

/// A JWT-shaped ID token of [user] (header, payload and signature, base64url
/// without padding); not signed.
String idTokenOf(String user) {
  String part(String text) =>
      base64Url.encode(utf8.encode(text)).replaceAll('=', '');
  return '${part('{"alg":"RS256","typ":"JWT"}')}.'
      '${part('{"user_id":"$user","sub":"$user","iat":1}')}.'
      '${part('signature-of-$user')}';
}

/// Null (no user) or a JWT-shaped token: three non-empty base64url parts.
final Matcher noUserOrJwt = anyOf(
  isNull,
  matches(RegExp(r'^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$')),
);

/// A user source whose change events hold [marker], never the token.
class MarkerUser extends dart_app.AuthTokenProvider {
  /// Nobody is signed in.
  MarkerUser();

  final StreamController<dart_app.AuthTokenChange> _changes =
      StreamController<dart_app.AuthTokenChange>.broadcast(sync: true);

  String? _token;

  /// Signs in with [token], switches to it, or refreshes to it; null signs
  /// out. Emits [marker], or an empty token for a sign-out.
  void change(String? token) {
    _token = token;
    _changes.add(dart_app.AuthTokenChange(token == null ? '' : marker));
  }

  @override
  Future<dart_app.IdTokenResult> getAccessToken({
    required bool forceRefresh,
  }) async {
    final String? token = _token;
    if (token == null) {
      throw dart_app.FirebaseNoSignedInUserException('No user is signed in.');
    }
    return dart_app.IdTokenResult(token);
  }

  @override
  String? get uid => _token == null ? null : 'user';

  @override
  Stream<dart_app.AuthTokenChange> get onTokenChanged => _changes.stream;
}

void main() {
  registerForTests();

  test('the change events of the installed provider are the provider\'s own, '
      'in the step they are emitted', () async {
    final FirebaseApp app = await newApp();
    final MarkerUser user = MarkerUser();
    providers[app.name] = user;
    final dart_app.AuthTokenProvider installed = FirebaseDatabaseDart.clientFor(
      app,
    ).app.authProvider;
    expect(installed, isA<TokenOnChangeProvider>());
    final List<String> events = <String>[];
    final StreamSubscription<dart_app.AuthTokenChange> subscription = installed
        .onTokenChanged
        .listen((dart_app.AuthTokenChange change) => events.add(change.token));
    addTearDown(subscription.cancel);

    final List<String> expected = <String>[];
    for (final String? token in <String?>[
      idTokenOf('a'),
      idTokenOf('b'),
      '${idTokenOf('b')}2',
      null,
    ]) {
      user.change(token);
      expected.add(token == null ? '' : marker);
      // No await: the event has arrived when `change` returns. Breaks if the
      // wrapper answers an event with a fetch of its own (asyncExpand, async*).
      expect(events, expected);
    }
  });

  test('sign-in, user switch, refresh and sign-out each send the real token '
      'or none, never a marker or another placeholder', () async {
    final FirebaseApp app = await newApp();
    final MarkerUser user = MarkerUser();
    providers[app.name] = user;
    await FirebaseDatabase.instanceFor(app: app).goOnline();
    await settle();
    final String refreshed = idTokenOf('b-refreshed');

    user.change(idTokenOf('a'));
    await settle();
    user.change(idTokenOf('b'));
    await settle();
    user.change(refreshed);
    await settle();
    user.change(null);
    await settle();

    expect(server.receivedAuthTokens, <String?>[
      null,
      idTokenOf('a'),
      idTokenOf('b'),
      refreshed,
      null,
    ]);
    expect(server.receivedAuthTokens, everyElement(noUserOrJwt));
    expect(server.receivedAuthTokens, isNot(contains(marker)));
    expect(server.connectionAttempts, 1, reason: 'no change drops it');
  });

  test('a marker provider that another package installed on the shared app '
      'stays unwrapped, and the connection still sends the real token or '
      'none', () async {
    final FirebaseApp app = await newApp();
    final MarkerUser user = MarkerUser();
    // As the Firestore adapter installs FlutterFireAuthTokenProvider: as it
    // is, without a TokenOnChangeProvider around it.
    dart_app.FirebaseApp.withOptions(
      dartOptionsOf(app.options),
      name: app.name,
    ).authProvider = user;
    await FirebaseDatabase.instanceFor(app: app).goOnline();
    await settle();
    expect(FirebaseDatabaseDart.clientFor(app).app.authProvider, same(user));

    user.change(idTokenOf('a'));
    await settle();
    user.change(idTokenOf('b'));
    await settle();
    user.change(null);
    await settle();

    expect(server.receivedAuthTokens, <String?>[
      null,
      idTokenOf('a'),
      idTokenOf('b'),
      null,
    ]);
    expect(server.connectionAttempts, 1, reason: 'no change drops it');
  });

  test('a provider whose token fetch fails still gets its events through, in '
      'the step they are emitted', () async {
    final FirebaseApp app = await newApp();
    final FailingAfterChange user = FailingAfterChange();
    providers[app.name] = user;
    final List<String> events = <String>[];
    final StreamSubscription<dart_app.AuthTokenChange> subscription =
        FirebaseDatabaseDart.clientFor(
          app,
        ).app.authProvider.onTokenChanged.listen(
          (dart_app.AuthTokenChange change) => events.add(change.token),
        );
    addTearDown(subscription.cancel);

    user.emit(marker);
    // Breaks if the wrapper holds an event until its own fetch returns, or
    // drops it when that fetch fails.
    expect(events, <String>[marker]);
    user.emit('');
    expect(events, <String>[marker, '']);
    await settle();
    expect(events, <String>[marker, '']);
  });

  group('behind the real connection, a switch to another user', () {
    const RepoInfo secure = RepoInfo(
      host: 'test-ns.firebaseio.com',
      namespace: 'test-ns',
      secure: true,
    );

    /// The provider this package installs around [user], behind a real
    /// connection that is up as user a.
    Future<CustomRig> connectedAsA(SwitchingUser user) async {
      final FirebaseApp app = await newApp();
      providers[app.name] = user;
      final dart_app.AuthTokenProvider installed =
          FirebaseDatabaseDart.clientFor(app).app.authProvider;
      expect(
        installed,
        isA<TokenOnChangeProvider>().having(
          (TokenOnChangeProvider p) => p.provider,
          'provider',
          same(user),
        ),
      );
      final CustomRig rig = CustomRig(
        repoInfo: secure,
        tokens: ProviderTokenSource(
          auth: installed,
          forcedRefreshMinInterval: const Duration(seconds: 60),
          now: DateTime.now,
        ),
      );
      addTearDown(rig.connection.shutdown);
      await rig.start();
      await until(() => rig.sentAuthCredentials.length == 1);
      return rig;
    }

    void put(CustomRig rig, String path) =>
        rig.connection.put(path, <String, Object?>{'v': 1});

    test('a write issued in the same synchronous step as the event leaves '
        'after the unauth, then the token of the new user follows', () async {
      final SwitchingUser user = SwitchingUser('a');
      final CustomRig rig = await connectedAsA(user);

      user.switchTo('b');
      // No await and no pump between the event and the write.
      put(rig, '/private/of-b');
      await until(() => rig.sentAuthCredentials.length == 2);
      await rig.settle();

      // Breaks if the wrapper delivers the event later than its source: the
      // put then leaves under the credential of a, before the unauth.
      expect(wireOf(rig.server), <String>[
        'c1: auth a',
        'c1: unauth',
        'c1: put /private/of-b',
        'c1: auth b',
      ]);
    });

    test('a write issued by a listener that the provider calls right after '
        'the connection\'s leaves after the unauth', () async {
      final SwitchingUser user = SwitchingUser('a');
      final CustomRig rig = await connectedAsA(user);
      // As a listener of authStateChanges, which the auth client calls in
      // the same run, after the token listeners.
      user.afterEvent = () => put(rig, '/private/of-b');

      user.switchTo('b');
      await until(() => rig.sentAuthCredentials.length == 2);
      await rig.settle();

      expect(wireOf(rig.server), <String>[
        'c1: auth a',
        'c1: unauth',
        'c1: put /private/of-b',
        'c1: auth b',
      ]);
    });

    test('with the token fetch hanging the write leaves as nobody; the token '
        'follows when the fetch returns', () async {
      final SwitchingUser user = SwitchingUser('a');
      final CustomRig rig = await connectedAsA(user);

      user.gate = Completer<void>();
      user.switchTo('b');
      put(rig, '/private/of-b');
      await rig.settle();
      await rig.settle();

      expect(wireOf(rig.server), <String>[
        'c1: auth a',
        'c1: unauth',
        'c1: put /private/of-b',
      ]);

      user.gate!.complete();
      await until(() => rig.sentAuthCredentials.length == 2);
      expect(wireOf(rig.server).last, 'c1: auth b');
    });

    test('with the token fetch failing the write leaves as nobody and the '
        'connection stays so until a fetch succeeds', () async {
      final SwitchingUser user = SwitchingUser('a');
      final CustomRig rig = await connectedAsA(user);

      user.error = StateError('network-request-failed');
      user.switchTo('b');
      put(rig, '/private/of-b');
      await until(
        () => rig.logs.any(
          (String line) =>
              line.contains('Failed to get the changed auth token'),
        ),
      );
      put(rig, '/private/of-b-2');
      await rig.settle();

      expect(wireOf(rig.server), <String>[
        'c1: auth a',
        'c1: unauth',
        'c1: put /private/of-b',
        'c1: put /private/of-b-2',
      ]);

      user.error = null;
      await until(() => rig.sentAuthCredentials.length == 2);
      expect(wireOf(rig.server).last, 'c1: auth b');
    });
  });
}

/// A user source with a uid: its change events hold [marker], are
/// synchronous, and its token fetch can be held or made to fail.
class SwitchingUser extends dart_app.AuthTokenProvider {
  /// Signed in as [user].
  SwitchingUser(this.user);

  /// The uid; null when nobody is signed in.
  String? user;

  /// While set and not completed, a fetch that starts now waits for it.
  Completer<void>? gate;

  /// When set, a fetch fails with it.
  Object? error;

  /// Called after every event, in the same synchronous run.
  void Function()? afterEvent;

  final StreamController<dart_app.AuthTokenChange> _changes =
      StreamController<dart_app.AuthTokenChange>.broadcast(sync: true);

  /// Switches to [next] (null signs out) and emits [marker], or an empty
  /// token for a sign-out.
  void switchTo(String? next) {
    user = next;
    _changes.add(dart_app.AuthTokenChange(next == null ? '' : marker));
    afterEvent?.call();
  }

  @override
  Future<dart_app.IdTokenResult> getAccessToken({
    required bool forceRefresh,
  }) async {
    final String? of = user;
    await gate?.future;
    final Object? failure = error;
    if (failure != null) {
      return Future<Never>.error(failure);
    }
    if (of == null) {
      throw const dart_app.FirebaseNoSignedInUserException(
        'No user is signed in.',
      );
    }
    return dart_app.IdTokenResult(idTokenOf(of));
  }

  @override
  String? get uid => user;

  @override
  Stream<dart_app.AuthTokenChange> get onTokenChanged => _changes.stream;
}

/// A provider whose token fetch fails with a network error.
class FailingAfterChange extends dart_app.AuthTokenProvider {
  final StreamController<dart_app.AuthTokenChange> _changes =
      StreamController<dart_app.AuthTokenChange>.broadcast(sync: true);

  /// Emits a change holding [token].
  void emit(String token) => _changes.add(dart_app.AuthTokenChange(token));

  @override
  Future<dart_app.IdTokenResult> getAccessToken({
    required bool forceRefresh,
  }) async => throw StateError('network-request-failed');

  @override
  String? get uid => 'user';

  @override
  Stream<dart_app.AuthTokenChange> get onTokenChanged => _changes.stream;
}
