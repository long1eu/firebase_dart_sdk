// The tests of a FlutterFire app that is deleted and created again, run by
// recreated_app_test.dart (a core that knows nothing of firebase_app_dart, as
// on Android, iOS, macOS, Windows and the web) and recreated_app_linux_test.dart
// (the Dart core). firebase_core keeps the first core it was asked for, so each
// file has one.
//
// The requests go through a real HTTP server, and the assertions are about the
// Authorization headers it got.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:firebase_storage_dart_platform/firebase_storage_dart_platform.dart';
import 'package:flutter_test/flutter_test.dart';

const FirebaseOptions options = FirebaseOptions(
  apiKey: 'test-api-key',
  appId: '1:1:web:1',
  messagingSenderId: '1',
  projectId: 'demo-unit',
  storageBucket: 'demo-unit.appspot.com',
);

/// The incarnation of the app under test: what a provider made now answers.
int life = 1;

/// What the factory returns: made for one incarnation ('n1'), or one that
/// follows the user who is signed in now ('user of n1').
bool following = false;

/// A factory without a provider, as a package that was given none.
bool noProvider = false;

/// Thrown by the next call of the token factory.
Error? factoryError;

/// Runs inside the next call of the token factory.
void Function(FirebaseApp app)? inFactory;

/// Runs inside each call of the App Check factory.
void Function(FirebaseApp app)? inCheckFactory;

class LifeToken extends dart_app.AuthTokenProvider {
  LifeToken(this.uid);

  @override
  final String uid;

  @override
  Future<dart_app.GetTokenResult> getAccessToken({
    required bool forceRefresh,
  }) async => dart_app.GetTokenResult(uid);

  @override
  Stream<dart_app.AuthTokenChange> get onTokenChanged =>
      const Stream<dart_app.AuthTokenChange>.empty();
}

class FollowingToken extends LifeToken {
  FollowingToken() : super('following');

  @override
  Future<dart_app.GetTokenResult> getAccessToken({
    required bool forceRefresh,
  }) async => dart_app.GetTokenResult('n$life');
}

class LifeAppCheck extends dart_app.AppCheckTokenProvider {
  LifeAppCheck(this.token);

  final String token;

  @override
  Future<dart_app.AppCheckTokenResult> getToken({
    required bool forceRefresh,
  }) async => dart_app.AppCheckTokenResult(token);

  @override
  Stream<dart_app.AppCheckTokenResult> get onTokenChanged =>
      const Stream<dart_app.AppCheckTokenResult>.empty();
}

/// The app of each call of the token factory, and the calls of the other.
final List<FirebaseApp> asked = <FirebaseApp>[];
int checksAsked = 0;

dart_app.AuthTokenProvider? tokenFor(FirebaseApp app) {
  asked.add(app);
  final void Function(FirebaseApp app)? run = inFactory;
  inFactory = null;
  run?.call(app);
  final Error? error = factoryError;
  if (error != null) {
    factoryError = null;
    throw error;
  }
  return noProvider
      ? null
      : following
      ? FollowingToken()
      : LifeToken('n$life');
}

/// Thrown by the next call of the App Check factory.
Error? checkError;

dart_app.AppCheckTokenProvider? appCheckFor(FirebaseApp app) {
  checksAsked++;
  inCheckFactory?.call(app);
  final Error? error = checkError;
  if (error != null) {
    checkError = null;
    throw error;
  }
  return LifeAppCheck('check-n$life');
}

/// A request through the `firebase_storage_dart` client that the Storage of
/// [app] has now, also later, when it has another one.
Future<void> Function() clientOf(FirebaseApp app) =>
    FirebaseStorageDart.clientFor(app).ref('a.txt').metadata;

late HttpServer server;
final List<String> authorizations = <String>[];
final List<String?> appChecks = <String?>[];

/// Holds the answer of the next upload chunk.
Completer<void>? hold;
Completer<void>? held;

Future<void> startServer() async {
  server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((HttpRequest request) async {
    authorizations.add(
      request.headers.value('authorization')?.split(' ').last ?? 'none',
    );
    appChecks.add(request.headers.value('x-firebase-appcheck'));
    await request.drain<void>();
    final Completer<void>? gate = hold;
    if (gate != null) {
      hold = null;
      held!.complete();
      await gate.future;
    }
    final HttpResponse response = request.response;
    response.headers.contentType = ContentType.json;
    final String? command = request.headers.value('x-goog-upload-command');
    if (command == 'start') {
      response.headers.set(
        'X-Goog-Upload-URL',
        'http://127.0.0.1:${server.port}/session',
      );
      response.headers.set('X-Goog-Upload-Status', 'active');
      response.headers.set('X-Goog-Upload-Chunk-Granularity', '262144');
    } else if (command != null) {
      response.headers.set(
        'X-Goog-Upload-Status',
        command.contains('finalize') ? 'final' : 'active',
      );
    }
    response.write(
      jsonEncode(<String, Object?>{
        'name': 'a.txt',
        'bucket': 'demo-unit.appspot.com',
        'generation': '1',
        'metageneration': '1',
        'size': '1',
        'contentType': 'text/plain',
        'timeCreated': '2026-01-01T00:00:00.000Z',
        'updated': '2026-01-01T00:00:00.000Z',
      }),
    );
    await response.close();
  });
}

Future<FirebaseApp> start(String name) =>
    Firebase.initializeApp(name: name, options: options);

FirebaseStorage storageOf(FirebaseApp app, {String? bucket}) =>
    FirebaseStorage.instanceFor(app: app, bucket: bucket);

/// The Authorization of one request of the Storage of [app]: a token, or
/// `none`; `not sent: ...` when the call failed before a request.
Future<String> sent(FirebaseApp app, {String? bucket}) async {
  final int before = authorizations.length;
  try {
    final FirebaseStorage storage = storageOf(app, bucket: bucket);
    await storage.useStorageEmulator(
      '127.0.0.1',
      server.port,
      automaticHostMapping: false,
    );
    await storage.ref('a.txt').getMetadata();
  } on FirebaseException catch (e) {
    return 'not sent: ${e.code}';
  } on Object catch (e) {
    return 'not sent: ${e.runtimeType}';
  }
  return authorizations.sublist(before).join(',');
}

/// The same through the client as it is: useStorageEmulator makes a new one.
Future<String> sentAgain(FirebaseApp app) async {
  final int before = authorizations.length;
  try {
    await storageOf(app).ref('a.txt').getMetadata();
  } on FirebaseException catch (e) {
    return 'not sent: ${e.code}';
  }
  return authorizations.sublist(before).join(',');
}

dart_app.FirebaseApp? listed(String name) => dart_app.Firebase.apps
    .where((dart_app.FirebaseApp it) => it.name == name)
    .firstOrNull;

dart_app.FirebaseApp outside(
  String name, {
  dart_app.AuthTokenProvider? provider,
}) {
  final dart_app.FirebaseApp app = dart_app.FirebaseApp.withOptions(
    const dart_app.FirebaseOptions(
      apiKey: 'test-api-key',
      appId: '1:1:web:1',
      messagingSenderId: '1',
      projectId: 'demo-unit',
      storageBucket: 'demo-unit.appspot.com',
    ),
    name: name,
  );
  if (provider != null) {
    app.authProvider = provider;
  }
  return app;
}

int _names = 0;
String newName() => 'r${_names++}';

void setUpCases({required bool useDartCore}) {
  setUpAll(() async {
    await startServer();
    FirebaseStorageDart.use(
      useDartCore: useDartCore,
      maxUploadChunkSize: 256 * 1024,
      tokenProviderFor: tokenFor,
      appCheckProviderFor: appCheckFor,
    );
  });
  tearDownAll(() => server.close(force: true));
  setUp(() {
    life = 1;
    following = false;
    noProvider = false;
    factoryError = null;
    checkError = null;
    inFactory = null;
    inCheckFactory = null;
    asked.clear();
    checksAsked = 0;
    authorizations.clear();
    appChecks.clear();
    hold = null;
  });
}

/// The cases that hold on every core.
void commonCases() {
  for (final bool follow in <bool>[false, true]) {
    final String kind = follow
        ? 'a provider that follows the user'
        : 'one provider per app';
    test('n#1 to n#3, delete awaited, $kind', () async {
      following = follow;
      final String name = newName();
      for (life = 1; life <= 3; life++) {
        final FirebaseApp app = await start(name);
        expect(await sent(app), 'n$life');
        expect(await sentAgain(app), 'n$life');
        expect(appChecks.last, 'check-n$life');
        await app.delete();
      }
    });
  }

  test('n#2 through the FirebaseStorage and the Reference of n#1', () async {
    final String name = newName();
    final FirebaseApp app = await start(name);
    expect(await sent(app), 'n1');
    final FirebaseStorage storage = storageOf(app);
    final Reference ref = storage.ref('a.txt');
    await app.delete();
    life = 2;
    await start(name);
    authorizations.clear();
    await ref.getMetadata();
    await storage.ref('b.txt').getMetadata();
    expect(authorizations, <String>['n2', 'n2']);
  });

  test('two buckets of one app share its providers, in n#1 and n#2', () async {
    final String name = newName();
    for (life = 1; life <= 2; life++) {
      final FirebaseApp app = await start(name);
      expect(await sent(app), 'n$life');
      expect(await sent(app, bucket: 'other'), 'n$life');
      await app.delete();
    }
  });

  test('two apps: the delete of one leaves the other', () async {
    final FirebaseApp one = await start(newName());
    final FirebaseApp two = await start(newName());
    expect(await sent(one), 'n1');
    expect(await sent(two), 'n1');
    final dart_app.FirebaseApp? kept = listed(two.name);
    life = 2;
    await one.delete();
    expect(await sentAgain(two), 'n1');
    expect(listed(two.name), same(kept));
  });

  test('a found app without a provider gets the one of the factory, and a '
      'provider somebody set is never replaced', () async {
    final String name = newName();
    final dart_app.FirebaseApp found = outside(name);
    final FirebaseApp app = await start(name);
    expect(await sent(app), 'n1');
    expect(appChecks.last, 'check-n1');
    final LifeToken theirs = LifeToken('theirs');
    found.authProvider = theirs;
    expect(await sentAgain(app), 'theirs');
    expect(await sent(app, bucket: 'other'), 'theirs');
    expect(found.authProvider, same(theirs));
    await found.delete();
    await app.delete();
  });

  test('a provider set on the found app before Storage is kept', () async {
    final String name = newName();
    final LifeToken theirs = LifeToken('theirs');
    final dart_app.FirebaseApp found = outside(name, provider: theirs);
    final LifeAppCheck theirCheck = LifeAppCheck('their-check');
    found.appCheckProvider = theirCheck;
    final FirebaseApp app = await start(name);
    expect(await sent(app), 'theirs');
    expect(appChecks.last, 'their-check');
    expect(asked, isEmpty);
    expect(checksAsked, 0);
    await app.delete();
    expect(found.authProvider, same(theirs));
    expect(found.appCheckProvider, same(theirCheck));
    await found.delete();
  });

  test('a provider the factory call itself put on the app (another package '
      'first used in it) is not replaced', () async {
    final String name = newName();
    final LifeToken theirs = LifeToken('theirs');
    inFactory = (_) => listed(name)!.authProvider = theirs;
    final FirebaseApp app = await start(name);
    expect(await sent(app), 'theirs');
    await app.delete();
  });

  test('the same for App Check', () async {
    final String name = newName();
    final LifeAppCheck theirs = LifeAppCheck('their-check');
    inCheckFactory = (_) => listed(name)!.appCheckProvider = theirs;
    final FirebaseApp app = await start(name);
    expect(await sent(app), 'n1');
    expect(appChecks.last, 'their-check');
    await app.delete();
  });

  test('created again with other options: refused, nothing created', () async {
    final String name = newName();
    final FirebaseApp app = await start(name);
    expect(await sent(app), 'n1');
    final FirebaseStorage storage = storageOf(app);
    await app.delete();
    life = 2;
    final FirebaseApp next = await Firebase.initializeApp(
      name: name,
      options: const FirebaseOptions(
        apiKey: 'other-api-key',
        appId: '1:1:web:2',
        messagingSenderId: '1',
        projectId: 'demo-other',
        storageBucket: 'demo-unit.appspot.com',
      ),
    );
    authorizations.clear();
    await expectLater(storage.ref('a.txt').getMetadata(), throwsStateError);
    expect(authorizations, isEmpty);
    expect(listed(name), isNull);
    await next.delete();
  });

  test('a found app with other options is refused', () async {
    final String name = newName();
    final dart_app.FirebaseApp found = dart_app.FirebaseApp.withOptions(
      const dart_app.FirebaseOptions(apiKey: 'other', appId: '1:1:web:2'),
      name: name,
    );
    final FirebaseApp app = await start(name);
    expect(await sent(app), 'not sent: StateError');
    expect(found.authProvider, same(found));
    await found.delete();
    await app.delete();
  });

  test('a factory that returns nothing sends no user', () async {
    noProvider = true;
    final FirebaseApp app = await start(newName());
    expect(await sent(app), 'none');
    await app.delete();
  });

  test('a factory that throws leaves no app behind, and is asked '
      'again', () async {
    final String name = newName();
    final FirebaseApp app = await start(name);
    factoryError = StateError('no auth yet');
    expect(await sent(app), 'not sent: StateError');
    expect(listed(name), isNull);
    expect(await sent(app), 'n1');
    await app.delete();
  });

  test('a factory that uses Storage is not asked again', () async {
    final FirebaseApp app = await start(newName());
    inFactory = (FirebaseApp it) {
      inFactory = (_) => fail('asked again');
      FirebaseStorageDart.clientFor(it);
      inFactory = null;
    };
    expect(await sent(app), 'n1');
    await app.delete();
  });

  test('a factory that deletes the app: no-app, nothing left', () async {
    final String name = newName();
    final FirebaseApp app = await start(name);
    Future<void>? deleting;
    inFactory = (FirebaseApp it) => deleting = it.delete();
    expect(await sent(app), 'not sent: no-app');
    await deleting;
    expect(listed(name), isNull);
    life = 2;
    expect(await sent(await start(name)), 'n2');
  });

  test('deleted: no-app, nothing is sent and no app is created', () async {
    final String name = newName();
    final FirebaseApp app = await start(name);
    expect(await sent(app), 'n1');
    await app.delete();
    expect(await sentAgain(app), 'not sent: no-app');
    expect(listed(name), isNull);
  });

  for (final bool replaced in <bool>[false, true]) {
    test('an upload of n#1 held past the delete sends nothing in n#2'
        '${replaced ? ', on a client a setter replaced' : ''}', () async {
      final String name = newName();
      final FirebaseApp app = await start(name);
      expect(await sent(app), 'n1');
      final FirebaseStorage storage = storageOf(app);
      held = Completer<void>();
      final Completer<void> gate = hold = Completer<void>();
      final UploadTask task = storage.ref('a.txt').putData(Uint8List(600000));
      final Future<Object?> failure = task.then<Object?>(
        (TaskSnapshot _) => null,
        onError: (Object e) => e,
      );
      await held!.future;
      if (replaced) {
        storage.setMaxUploadRetryTime(const Duration(minutes: 1));
      }
      await app.delete();
      life = 2;
      final FirebaseApp next = await start(name);
      expect(await sentAgain(next), 'n2');
      authorizations.clear();
      gate.complete();
      expect(await failure, isA<FirebaseException>());
      expect(authorizations, isEmpty, reason: 'nothing more of n#1 is sent');
      await next.delete();
    });
  }

  test('a raw client of n#1 sends nothing once n#1 is deleted', () async {
    final String name = newName();
    final FirebaseApp app = await start(name);
    await sent(app);
    final dart_app.FirebaseApp found = listed(name)!;
    final Future<void> Function() raw = clientOf(app);
    await app.delete();
    life = 2;
    final FirebaseApp next = await start(name);
    expect(await sent(next), 'n2');
    found.authProvider = LifeToken('n2');
    authorizations.clear();
    await expectLater(raw(), throwsA(anything));
    expect(authorizations, isEmpty);
    await next.delete();
  });
}
