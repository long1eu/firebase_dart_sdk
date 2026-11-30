// Which user's token reaches the server after a FlutterFire app was deleted
// and created again under the same name with the same options (n#1, n#2,
// n#3). Nothing is faked below the adapter: the real client connects over a
// WebSocket to a server of the incarnation's own (useDatabaseEmulator), and
// the tests read the auth frames that server received, so that a socket kept
// from an earlier incarnation cannot answer for a later one.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:firebase_database_dart_platform/src/app.dart';
import 'package:flutter_test/flutter_test.dart';

import 'harness.dart' show options;
import 'recreated_app_pinned_support.dart' show duringDelete;

/// A Realtime Database server that answers `ok`, and records what it got.
class WireServer {
  WireServer._(this._http);

  static Future<WireServer> start() async {
    final WireServer server = WireServer._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    server._http.listen(server._accept);
    addTearDown(server.stop);
    return server;
  }

  final HttpServer _http;
  final List<WebSocket> _sockets = <WebSocket>[];

  /// The users of the `auth` frames, `unauth` for an `unauth` frame.
  final List<String> users = <String>[];

  /// The tokens of the `appcheck` frames.
  final List<String> appChecks = <String>[];

  /// `<action> <path>` of the listens, gets and writes.
  final List<String> requests = <String>[];

  /// Whether writes get an answer.
  bool answerWrites = true;

  int get port => _http.port;

  int get connections => _sockets.length;

  Future<void> stop() async {
    for (final WebSocket socket in _sockets) {
      await socket.close();
    }
    await _http.close(force: true);
  }

  Future<void> _accept(HttpRequest request) async {
    final WebSocket socket = await WebSocketTransformer.upgrade(request);
    _sockets.add(socket);
    void send(String type, Object? data) =>
        socket.add(jsonEncode(<String, Object?>{'t': type, 'd': data}));
    send('c', <String, Object?>{
      't': 'h',
      'd': <String, Object?>{
        'ts': DateTime.now().millisecondsSinceEpoch,
        'v': '5',
        'h': '127.0.0.1:$port',
        's': 'session-${_sockets.length}',
      },
    });
    socket.listen((Object? text) {
      final Object? message = text is String ? jsonDecode(text) : null;
      if (message is! Map<String, Object?> || message['t'] != 'd') {
        return;
      }
      final Map<String, Object?> d = message['d']! as Map<String, Object?>;
      final String action = d['a']! as String;
      final Map<String, Object?> body =
          (d['b'] as Map<String, Object?>?) ?? <String, Object?>{};
      switch (action) {
        case 'auth' || 'gauth':
          users.add('${body['cred']}'.replaceFirst('token-', ''));
        case 'unauth':
          users.add('unauth');
        case 'appcheck':
          appChecks.add('${body['token']}'.replaceFirst('check-', ''));
        case 'q' || 'g' || 'p' || 'm':
          requests.add('$action ${body['p']}');
      }
      if (action == 'p' && !answerWrites) {
        return;
      }
      send('d', <String, Object?>{
        'r': d['r'],
        'b': <String, Object?>{'s': 'ok', 'd': null},
      });
    });
  }
}

/// The provider of one user.
class UserProvider extends dart_app.AuthTokenProvider {
  UserProvider(this.uid);

  @override
  final String uid;

  @override
  Future<dart_app.GetTokenResult> getAccessToken({
    required bool forceRefresh,
  }) async => dart_app.GetTokenResult('token-$uid');

  @override
  Stream<dart_app.AuthTokenChange> get onTokenChanged =>
      const Stream<dart_app.AuthTokenChange>.empty();
}

/// The App Check provider of one incarnation.
class CheckProvider extends dart_app.AppCheckTokenProvider {
  CheckProvider(this.id);

  final String id;

  @override
  Future<dart_app.AppCheckTokenResult> getToken({
    required bool forceRefresh,
  }) async => dart_app.AppCheckTokenResult('check-$id');

  @override
  Stream<dart_app.AppCheckTokenResult> get onTokenChanged =>
      const Stream<dart_app.AppCheckTokenResult>.empty();
}

/// The user signed in now: the incarnation of the app, or null.
String? user;

/// What `FirebaseDatabaseDart.use` is given.
dart_app.AuthTokenProvider? userOf(FirebaseApp app) =>
    user == null ? null : UserProvider(user!);

/// What `FirebaseDatabaseDart.use` is given.
dart_app.AppCheckTokenProvider? checkOf(FirebaseApp app) =>
    user == null ? null : CheckProvider(user!);

int _names = 0;

Future<FirebaseApp> _create(String name, String incarnation) {
  user = incarnation;
  return Firebase.initializeApp(name: name, options: options);
}

/// Writes through the instance of [app] on [server]; the write was answered.
Future<void> _use(
  FirebaseApp app,
  WireServer server, {
  String? databaseURL,
  String path = 'a',
}) async {
  final FirebaseDatabase database = FirebaseDatabase.instanceFor(
    app: app,
    databaseURL: databaseURL,
  )..useDatabaseEmulator('127.0.0.1', server.port);
  await database.ref(path).set(1).timeout(const Duration(seconds: 5));
}

/// The server of one incarnation, used once by [app].
Future<WireServer> _used(FirebaseApp app, {String? databaseURL}) async {
  final WireServer server = await WireServer.start();
  await _use(app, server, databaseURL: databaseURL);
  return server;
}

dart_app.FirebaseApp? _dartApp(String name) => dart_app.Firebase.apps
    .where((dart_app.FirebaseApp app) => app.name == name)
    .firstOrNull;

/// The `firebase_app_dart` app that user code makes for [name].
dart_app.FirebaseApp _made(String name) =>
    dart_app.FirebaseApp.withOptions(dartOptionsOf(options), name: name);

/// The tests; [dartCore]: the core deletes the `firebase_app_dart` app of the
/// name itself, also one that user code made.
void defineRecreatedUserTests({required bool dartCore}) {
  late String name;
  setUp(() => name = 'user${_names++}');
  tearDown(() => duringDelete = null);

  test('named app: each incarnation sends its own user', () async {
    for (final String n in <String>['n1', 'n2', 'n3']) {
      final FirebaseApp app = await _create(name, n);
      final WireServer server = await _used(app);
      expect(server.users, <String>[n]);
      expect(server.appChecks, <String>[n]);
      expect(server.connections, 1);
      await app.delete();
    }
    expect(_dartApp(name), isNull);
  });

  test('named app, a database of its own per incarnation', () async {
    for (final String n in <String>['n1', 'n2', 'n3']) {
      final FirebaseApp app = await _create(name, n);
      final WireServer server = await _used(
        app,
        databaseURL: 'https://demo-$n.firebaseio.com',
      );
      expect(server.users, <String>[n]);
      await app.delete();
    }
  });

  test('the FirebaseDatabase object kept from n#1', () async {
    final FirebaseApp one = await _create(name, 'n1');
    final FirebaseDatabase kept = FirebaseDatabase.instanceFor(app: one);
    expect((await _used(one)).users, <String>['n1']);
    await one.delete();
    for (final String n in <String>['n2', 'n3']) {
      final FirebaseApp app = await _create(name, n);
      final WireServer server = await WireServer.start();
      kept.useDatabaseEmulator('127.0.0.1', server.port);
      await kept.ref('a').set(1).timeout(const Duration(seconds: 5));
      expect(server.users, <String>[n]);
      await app.delete();
    }
  });

  test('two databases of one app', () async {
    const String other = 'https://demo-other.firebaseio.com';
    for (final String n in <String>['n1', 'n2', 'n3']) {
      final FirebaseApp app = await _create(name, n);
      expect((await _used(app)).users, <String>[n]);
      expect((await _used(app, databaseURL: other)).users, <String>[n]);
      await app.delete();
    }
  });

  test('a listener and an unanswered write of n#1 never reach the server of '
      'n#2, and n#2 never reaches that of n#1', () async {
    final FirebaseApp one = await _create(name, 'n1');
    final WireServer first = await WireServer.start();
    first.answerWrites = false;
    final FirebaseDatabase database = FirebaseDatabase.instanceFor(app: one)
      ..useDatabaseEmulator('127.0.0.1', first.port);
    final Completer<void> done = Completer<void>();
    database.ref('listened').onValue.listen((_) {}, onDone: done.complete);
    final Future<Object?> write = database
        .ref('written')
        .set(1)
        .then<Object?>((_) => null, onError: (Object error) => error);
    while (!first.requests.contains('p /written')) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await one.delete();
    await done.future.timeout(const Duration(seconds: 5));
    expect(await write.timeout(const Duration(seconds: 5)), isNotNull);

    final FirebaseApp two = await _create(name, 'n2');
    final WireServer second = await _used(two);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(second.users, <String>['n2']);
    expect(second.requests, <String>['p /a']);
    expect(first.users, <String>['n1']);
    expect(first.connections, 1);
    await two.delete();
  });

  test('default app: its delete fails, its app and its user stay', () async {
    final FirebaseApp app = await _create('[DEFAULT]', 'n1');
    expect((await _used(app)).users, <String>['n1']);
    final dart_app.FirebaseApp? dartApp = _dartApp('[DEFAULT]');
    expect(dartApp, isNotNull);
    for (int i = 0; i < 2; i++) {
      // The delete fails and the app is n#1's still, whatever is created.
      await expectLater(app.delete(), throwsA(isA<FirebaseException>()));
      expect(_dartApp('[DEFAULT]'), same(dartApp));
      expect((await _used(app)).users, <String>['n1']);
    }
  });

  test('a delete that fails, then one that succeeds', () async {
    if (dartCore) {
      return; // The delete of a named app does not fail there.
    }
    final FirebaseApp one = await _create(name, 'n1');
    expect((await _used(one)).users, <String>['n1']);
    duringDelete = (_) => throw FirebaseException(plugin: 'core', code: 'x');
    await expectLater(one.delete(), throwsA(isA<FirebaseException>()));
    duringDelete = null;
    expect((await _used(one)).users, <String>['n1']);
    await one.delete();
    final FirebaseApp two = await _create(name, 'n2');
    expect((await _used(two)).users, <String>['n2']);
    await two.delete();
  });

  group('a firebase_app_dart app made by somebody else', () {
    test('without providers: gets those of each incarnation, is not deleted by '
        'this package', () async {
      final dart_app.FirebaseApp made = _made(name);
      for (final String n in <String>['n1', 'n2', 'n3']) {
        final FirebaseApp app = await _create(name, n);
        final WireServer server = await _used(app);
        expect(server.users, <String>[n]);
        expect(server.appChecks, <String>[n]);
        await app.delete();
        if (!dartCore) {
          expect(_dartApp(name), same(made));
          expect(made.authProvider, same(made));
          expect(made.appCheckProvider, isNull);
        }
      }
      await made.delete();
    });

    test('without providers, the factories null at first', () async {
      final dart_app.FirebaseApp made = _made(name);
      final FirebaseApp one = await _create(name, 'n1');
      user = null;
      expect((await _used(one)).users, isEmpty);
      user = 'n1';
      final WireServer later = await _used(
        one,
        databaseURL: 'https://demo-later.firebaseio.com',
      );
      expect(later.users, <String>['n1']);
      await one.delete();
      final FirebaseApp two = await _create(name, 'n2');
      expect((await _used(two)).users, <String>['n2']);
      await two.delete();
      await made.delete();
    });

    test('with providers: they are kept, and so is the app', () async {
      if (dartCore) {
        return; // That core deletes every app of the name.
      }
      final dart_app.FirebaseApp made = _made(name);
      final UserProvider own = UserProvider('own');
      final CheckProvider ownCheck = CheckProvider('own');
      made
        ..authProvider = own
        ..appCheckProvider = ownCheck;
      for (final String n in <String>['n1', 'n2', 'n3']) {
        final FirebaseApp app = await _create(name, n);
        final WireServer server = await _used(app);
        expect(server.users, <String>['own']);
        expect(server.appChecks, <String>['own']);
        await app.delete();
        expect(_dartApp(name), same(made));
        expect(made.authProvider, same(own));
        expect(made.appCheckProvider, same(ownCheck));
      }
      await made.delete();
    });

    test('whose providers were set after this package filled the slots: they '
        'are kept', () async {
      if (dartCore) {
        return;
      }
      final dart_app.FirebaseApp made = _made(name);
      final FirebaseApp one = await _create(name, 'n1');
      expect((await _used(one)).users, <String>['n1']);
      final UserProvider own = UserProvider('own');
      final CheckProvider ownCheck = CheckProvider('own');
      made
        ..authProvider = own
        ..appCheckProvider = ownCheck;
      await one.delete();
      expect(made.authProvider, same(own));
      expect(made.appCheckProvider, same(ownCheck));
      final FirebaseApp two = await _create(name, 'n2');
      expect((await _used(two)).users, <String>['own']);
      await two.delete();
      await made.delete();
    });

    test(
      'in place of the one this package created: it is not deleted',
      () async {
        if (dartCore) {
          return;
        }
        final FirebaseApp one = await _create(name, 'n1');
        expect((await _used(one)).users, <String>['n1']);
        await _dartApp(name)!.delete();
        final dart_app.FirebaseApp made = _made(name);
        await one.delete();
        expect(_dartApp(name), same(made));
        await made.delete();
      },
    );

    test('the same, used by this package in n#1: both are undone', () async {
      final FirebaseApp one = await _create(name, 'n1');
      final WireServer first = await _used(one);
      await _dartApp(name)!.delete();
      final dart_app.FirebaseApp made = _made(name);
      await _use(one, first);
      expect(first.users, <String>['n1', 'n1']);
      await one.delete();
      final FirebaseApp two = await _create(name, 'n2');
      expect((await _used(two)).users, <String>['n2']);
      await two.delete();
      await made.delete();
    });
  });
}
