// The connections of a FirebaseDatabase instance that is used while the
// delete of its app runs, and again by the apps created after it under the
// name: each app's connection authenticates with the token of the provider
// made for that app, and a connection made for an earlier app is closed
// before the next one is made (design note "wrong user after a delete-window
// use", 2026-11-29; the Storage platform package has the same cases for its
// requests). "n#k" is the k-th FlutterFire app of the name. The core is one
// that knows nothing of firebase_app_dart, with a delete that takes its time.
//
// A client reads the providers of its firebase_app_dart app when it is made,
// and the fake server records the token of each connection
// (`receivedAuthTokens`); it keeps one connection, the last client's.

import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:firebase_database_dart/firebase_database_dart.dart' as fs;
import 'package:firebase_database_dart/testing.dart';
import 'package:firebase_database_dart_platform/firebase_database_dart_platform.dart';
import 'package:firebase_database_dart_platform/src/app.dart'
    show dartOptionsOf;
import 'package:firebase_database_dart_platform/src/firebase_database.dart';
import 'package:flutter_test/flutter_test.dart';

// The copy of dartAppFor of another platform package of this repository.
// ignore: avoid_relative_lib_imports
import '../../../cloud_firestore/cloud_firestore_dart_platform/lib/src/app.dart'
    as other;

import 'harness.dart' show FixedToken, options, reconnectDelay, server, settle;
import 'recreated_app_pinned_support.dart' show isClosed, otherKey, outcome;
import 'window_core.dart';

void main() {
  final WindowCore core = WindowCore();

  // Which app of the name lives: the factory gives each its own token.
  int incarnation = 0;
  // The incarnation of each call of the token factory.
  final List<int> factoryAskedIn = <int>[];
  // Every client the package made, in order.
  final List<fs.FirebaseDatabase> made = <fs.FirebaseDatabase>[];

  setUpAll(() {
    FirebaseDatabaseDart.use(
      useDartCore: false,
      tokenProviderFor: (FirebaseApp app) {
        factoryAskedIn.add(incarnation);
        return FixedToken('token-n$incarnation');
      },
    );
    DartFirebaseDatabase.clientFactory =
        (dart_app.FirebaseApp app, DatabaseClientSettings settings) {
          final fs.FirebaseDatabase client = databaseWithFakeServer(
            app,
            server,
            persistence: settings.persistence,
            logger: settings.logger,
            reconnectDelay: reconnectDelay,
          );
          made.add(client);
          return client;
        };
    FirebasePlatform.instance = core;
  });

  tearDownAll(() {
    DartFirebaseDatabase.clientFactory = createClient;
  });

  setUp(() {
    server = FakeDatabaseServer();
    incarnation = 0;
    factoryAskedIn.clear();
    made.clear();
    core
      ..holdDelete = null
      ..failNextDelete = false
      ..removeFirst = false;
  });

  tearDown(() async {
    for (final FirebaseApp app in Firebase.apps.toList()) {
      await app.delete();
    }
    for (final dart_app.FirebaseApp app in dart_app.Firebase.apps.toList()) {
      await app.delete();
    }
  });

  Future<FirebaseApp> create(
    String name, {
    FirebaseOptions appOptions = options,
  }) {
    incarnation++;
    return Firebase.initializeApp(name: name, options: appOptions);
  }

  /// The tokens that the connection of [database] sends when it goes online
  /// (the client is made then when there is none), or what the call threw.
  Future<String> tokensSentBy(FirebaseDatabase database) async {
    await settle();
    final int before = server.receivedAuthTokens.length;
    final String used = await outcome(database.goOnline);
    if (used != 'ok') {
      return used;
    }
    await settle();
    return '${server.receivedAuthTokens.sublist(before)}';
  }

  dart_app.FirebaseApp outsideApp(String name) =>
      dart_app.FirebaseApp.withOptions(dartOptionsOf(options), name: name);

  bool listed(dart_app.FirebaseApp app) =>
      dart_app.Firebase.apps.any((dart_app.FirebaseApp a) => identical(a, app));

  test('one instance, first used while the delete of n#1 runs, then by n#2 '
      'and n#3: each connection carries the token made for its app, and the '
      'connection of the app before is closed', () async {
    final FirebaseApp first = await create('three');
    final FirebaseDatabase database = FirebaseDatabase.instanceFor(app: first);
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    final String inWindow = await tokensSentBy(database);
    final fs.FirebaseDatabase windowClient = made.last;
    window.release();
    await window.deleting;

    final FirebaseApp second = await create('three');
    final String inSecond = await tokensSentBy(database);
    final fs.FirebaseDatabase secondClient = made.last;
    expect(await isClosed(windowClient), isTrue);
    await second.delete();
    expect(await isClosed(secondClient), isTrue, reason: 'closed with n#2');

    await create('three');
    final String inThird = await tokensSentBy(database);

    expect(inWindow, '[token-n1]');
    expect(
      <String>[inSecond, inThird],
      <String>['[token-n2]', '[token-n3]'],
      reason: 'each app created again connects with its own token',
    );
    expect(factoryAskedIn, <int>[1, 2, 3]);
    expect(made, hasLength(3));
  });

  test('a firebase_app_dart app set up from outside, found in the window of '
      'n#1: the connection of n#3 carries the token made for n#3, the window '
      'connection is closed, and the app is kept', () async {
    final dart_app.FirebaseApp outside = outsideApp('finder');
    final FirebaseApp first = await create('finder');
    final FirebaseDatabase database = FirebaseDatabase.instanceFor(app: first);
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    expect(await tokensSentBy(database), '[token-n1]');
    final fs.FirebaseDatabase windowClient = made.single;
    expect(windowClient.app, same(outside));
    window.release();
    await window.deleting;
    final FirebaseApp second = await create('finder');
    await second.delete();

    await create('finder');
    expect(await tokensSentBy(database), '[token-n3]');
    expect(await isClosed(windowClient), isTrue);
    expect(made.last.app, same(outside));
    expect(listed(outside), isTrue, reason: 'kept');
  });

  test('another package made the firebase_app_dart app in the window of '
      'n#1, this package finds it in n#3: the connection carries the token '
      'made for n#3, not the one of the other package\'s provider, and that '
      'app is deleted', () async {
    final FirebaseApp first = await create('other-made');
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    final dart_app.FirebaseApp orphan = other.dartAppFor(
      first,
      tokenProviderFor: (FirebaseApp app) => FixedToken('token-of-other-n1'),
    );
    window.release();
    await window.deleting;
    final FirebaseApp second = await create('other-made');
    await second.delete();

    final FirebaseApp third = await create('other-made');
    final FirebaseDatabase database = FirebaseDatabase.instanceFor(app: third);
    expect(await tokensSentBy(database), '[token-n3]');
    expect(made.single.app, isNot(same(orphan)));
    expect(listed(orphan), isFalse);
  });

  test('a window connection on this package\'s app made then and one of a '
      'second database: the first use by n#2 closes both, before either '
      'object of n#2 is used, and deletes the app', () async {
    const String otherUrl = 'https://other-ns.firebaseio.com';
    final FirebaseApp first = await create('two-databases');
    final FirebaseDatabase a = FirebaseDatabase.instanceFor(app: first);
    final FirebaseDatabase b = FirebaseDatabase.instanceFor(
      app: first,
      databaseURL: otherUrl,
    );
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    await tokensSentBy(a);
    await tokensSentBy(b);
    final List<fs.FirebaseDatabase> windowClients = made.toList();
    expect(identical(windowClients[0].app, windowClients[1].app), isTrue);
    final dart_app.FirebaseApp windowApp = windowClients[0].app;
    window.release();
    await window.deleting;

    final FirebaseApp second = await create('two-databases');
    expect(
      await tokensSentBy(FirebaseDatabase.instanceFor(app: second)),
      '[token-n2]',
    );
    expect(await isClosed(windowClients[0]), isTrue);
    expect(await isClosed(windowClients[1]), isTrue, reason: 'not used yet');
    expect(listed(windowApp), isFalse, reason: 'made for n#1, which is gone');
    expect(made.last.app, isNot(same(windowApp)));
  });

  test('a firebase_app_dart app set up from outside, used by n#1: the '
      'delete of n#1 closes the connection, without a later use of the '
      'instance', () async {
    final dart_app.FirebaseApp outside = outsideApp('closed-with-app');
    final FirebaseApp first = await create('closed-with-app');
    final FirebaseDatabase database = FirebaseDatabase.instanceFor(app: first);
    expect(await tokensSentBy(database), '[token-n1]');
    final fs.FirebaseDatabase client = made.single;
    expect(client.app, same(outside));

    await first.delete();

    expect(await isClosed(client), isTrue);
    expect(listed(outside), isTrue, reason: 'kept');
    expect(
      outside.authProvider,
      same(outside),
      reason: 'the provider installed for n#1 is taken back',
    );
  });

  test('a window connection on an app set up from outside, still open when '
      'another package installs a provider for n#2 on that app: the first '
      'use by n#2 closes it, and the new connection carries the token of the '
      'provider installed for n#2', () async {
    final dart_app.FirebaseApp outside = outsideApp('installed-for-n2');
    final FirebaseApp first = await create('installed-for-n2');
    final FirebaseDatabase database = FirebaseDatabase.instanceFor(app: first);
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    expect(await tokensSentBy(database), '[token-n1]');
    final fs.FirebaseDatabase windowClient = made.single;
    window.release();
    await window.deleting;

    final FirebaseApp second = await create('installed-for-n2');
    // The provider this package installed in the window outlived its host:
    // the other copy removes it and installs its own for n#2.
    expect(
      other.dartAppFor(
        second,
        tokenProviderFor: (FirebaseApp app) => FixedToken('token-of-other-n2'),
      ),
      same(outside),
    );

    expect(await tokensSentBy(database), '[token-of-other-n2]');
    expect(await isClosed(windowClient), isTrue);
    expect(made, hasLength(2));
    expect(made.last.app, same(outside));
    expect(factoryAskedIn, <int>[1], reason: 'the slot was filled for n#2');
  });

  test('n#2 with other options is refused for an instance that n#1 used '
      'only while its delete ran: the window connection is closed, nothing '
      'is made, and the token factory is not asked for n#2', () async {
    final FirebaseApp first = await create('other-options-window');
    final FirebaseDatabase database = FirebaseDatabase.instanceFor(app: first);
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    expect(await tokensSentBy(database), '[token-n1]');
    final fs.FirebaseDatabase windowClient = made.single;
    window.release();
    await window.deleting;

    await create('other-options-window', appOptions: otherKey);
    final String used = await tokensSentBy(database);
    expect(used, startsWith('StateError'));
    expect(await isClosed(windowClient), isTrue);
    expect(made, hasLength(1), reason: 'no client for the other options');
    expect(factoryAskedIn, <int>[1]);
  });
}
