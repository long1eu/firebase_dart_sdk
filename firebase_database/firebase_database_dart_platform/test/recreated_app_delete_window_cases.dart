// Sequences around the delete itself, from the review of the other-options
// change (S1, S2, S3, S10 there): a use while FirebaseApp.delete() runs, the
// firebase_app_dart app deleted directly, an app created again with the
// earlier options after other ones. A client is written as in [hosts].

import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:firebase_database_dart/firebase_database_dart.dart' as fs;
import 'package:firebase_database_dart_platform/firebase_database_dart_platform.dart';
import 'package:firebase_database_dart_platform/src/app.dart';
import 'package:firebase_database_dart_platform/src/firebase_database.dart';
import 'package:flutter_test/flutter_test.dart';

// The copy of dartAppFor of another platform package of this repository.
// ignore: avoid_relative_lib_imports
import '../../../cloud_firestore/cloud_firestore_dart_platform/lib/src/app.dart'
    as other;

import 'harness.dart';
import 'recreated_app_other_options_cases.dart';
import 'recreated_app_pinned_cases.dart';
import 'recreated_app_pinned_support.dart';

void _setUp(FirebaseDatabase database, BeforeDelete setting) =>
    setting == BeforeDelete.emulator
    ? emulator9000(database)
    : persistenceOff(database);

Future<String> _withSetting(
  BeforeDelete setting,
  Future<String> Function() body,
) => setting == BeforeDelete.persistenceOff
    ? withPersistenceFactory(body)
    : body();

/// S1 ([then] = [options]) and S2 ([then] = [otherKey]): the cached object,
/// set up with [setting], used; the delete started; the object used again
/// before the delete finished (the service dispose has dropped its client,
/// the core still has the app); the app created again with [then]; then
/// `clientFor(again)`, `instanceFor(app: again, databaseURL: url)` and with
/// `url/`, and the cached object. The use before the delete finished is
/// refused with no-app (see `dartAppFor`).
Future<String> useDuringDelete(
  String name,
  FirebaseOptions then,
  BeforeDelete setting,
) => _withSetting(setting, () async {
  final FirebaseApp app = await Firebase.initializeApp(
    name: name,
    options: options,
  );
  final FirebaseDatabase db = FirebaseDatabase.instanceFor(app: app);
  _setUp(db, setting);
  await db.goOnline();
  final Future<void> deleting = app.delete();
  final String window = await outcome(db.goOnline);
  await deleting;
  final FirebaseApp again = await Firebase.initializeApp(
    name: name,
    options: then,
  );
  final String viaClientFor = await outcome(
    () => FirebaseDatabaseDart.clientFor(again),
  );
  final String viaUrl = await outcome(
    () => FirebaseDatabase.instanceFor(
      app: again,
      databaseURL: databaseUrl,
    ).ref('a').set(1),
  );
  final String viaSlash = await outcome(
    () => FirebaseDatabase.instanceFor(
      app: again,
      databaseURL: '$databaseUrl/',
    ).ref('a').set(1),
  );
  final String cached = await outcome(db.goOnline);
  return 'during delete $window; clientFor(again) $viaClientFor; '
      'instanceFor(url) set $viaUrl; instanceFor(url/) set $viaSlash; '
      'cached goOnline $cached; ${hosts()}';
});

/// S10: the cached object set up with [setting] and used; the
/// firebase_app_dart app of the name deleted directly (the FlutterFire app
/// is kept); then `clientFor(app)`, `instanceFor(app:, databaseURL: url/)`
/// and the cached object.
Future<String> dartAppDeletedDirectly(String name, BeforeDelete setting) =>
    _withSetting(setting, () async {
      final FirebaseApp app = await Firebase.initializeApp(
        name: name,
        options: options,
      );
      final FirebaseDatabase db = FirebaseDatabase.instanceFor(app: app);
      _setUp(db, setting);
      await db.goOnline();
      for (final dart_app.FirebaseApp a in dart_app.Firebase.apps.toList()) {
        if (a.name == name) {
          await a.delete();
        }
      }
      final String viaClientFor = await outcome(
        () => FirebaseDatabaseDart.clientFor(app),
      );
      final String viaSlash = await outcome(
        () => FirebaseDatabase.instanceFor(
          app: app,
          databaseURL: '$databaseUrl/',
        ).ref('a').set(1),
      );
      final String cached = await outcome(db.goOnline);
      return 'clientFor(app) $viaClientFor; instanceFor(url/) set $viaSlash; '
          'cached goOnline $cached; ${hosts()}';
    });

/// S3: created with [options] (emulator on the cached object), again with
/// [otherKey], again with [options]: the uses on each.
Future<String> earlierOptionsAgain(String name) async {
  final Recreated r = await recreate(name, otherKey, beforeUse: emulator9000);
  final String onB = await outcome(r.database.goOnline);
  await r.again.delete();
  final FirebaseApp a3 = await Firebase.initializeApp(
    name: name,
    options: options,
  );
  final String onA = await outcome(r.database.goOnline);
  final String viaClientFor = await outcome(
    () => FirebaseDatabaseDart.clientFor(a3),
  );
  final String viaOld = await outcome(
    () => FirebaseDatabaseDart.clientFor(r.old),
  );
  return 'with other options ${onB == otherOptionsErrorOf(name) ? 'E' : onB}; '
      'with the earlier options again: cached $onA, clientFor(new) '
      '$viaClientFor, clientFor(old) $viaOld; ${hosts()}';
}

/// Deletes [app] and, while the delete runs (cores with [duringDelete] only),
/// makes this package's first clients of it: `clientFor(app)` and, for each
/// of [urls], `clientFor(app, databaseURL:)`. Returns the clients made then
/// (none on the Dart core), and `ok` or the error of that use.
Future<({List<fs.FirebaseDatabase> clients, String during})>
deleteWithWindowUse(
  FirebaseApp app, {
  List<String> urls = const <String>[],
}) async {
  final List<fs.FirebaseDatabase> clients = <fs.FirebaseDatabase>[];
  String during = 'not reached';
  duringDelete = (String deleting) {
    if (deleting != app.name) {
      return;
    }
    try {
      clients.add(FirebaseDatabaseDart.clientFor(app));
      for (final String url in urls) {
        clients.add(FirebaseDatabaseDart.clientFor(app, databaseURL: url));
      }
      during = 'ok';
    } on Object catch (e) {
      during = describe(e);
    }
  };
  try {
    await app.delete();
  } finally {
    duringDelete = null;
  }
  return (clients: clients, during: during);
}

/// Whether every one of [clients] is closed (`true` when there are none).
Future<bool> allClosed(List<fs.FirebaseDatabase> clients) async {
  for (final fs.FirebaseDatabase client in clients) {
    if (!await isClosed(client)) {
      return false;
    }
  }
  return true;
}

/// Whether one of [clients] is the firebase_app_dart app of the name now.
bool _onLiveDartApp(List<fs.FirebaseDatabase> clients) => clients.any(
  (fs.FirebaseDatabase client) => dart_app.Firebase.apps.any(
    (dart_app.FirebaseApp candidate) => identical(candidate, client.app),
  ),
);

/// S11 (no token provider for the name): this package's first use of the
/// app (`clientFor`, which the cached object's client is) made while the
/// delete runs; the cached object used after the delete (no-app; the window
/// client is closed then); the app created again and its cached object used;
/// then the app created again deleted.
Future<String> firstUseDuringDelete(String name) async {
  final FirebaseApp app = await Firebase.initializeApp(
    name: name,
    options: options,
  );
  final window = await deleteWithWindowUse(app);
  final String deleted = await outcome(
    FirebaseDatabase.instanceFor(app: app).goOnline,
  );
  final bool closedAtNoApp = await allClosed(window.clients);
  final bool windowDartAppLive = _onLiveDartApp(window.clients);
  final FirebaseApp again = await Firebase.initializeApp(
    name: name,
    options: options,
  );
  final String used = await outcome(
    FirebaseDatabase.instanceFor(app: again).goOnline,
  );
  final fs.FirebaseDatabase client = FirebaseDatabaseDart.clientFor(again);
  final bool reused = window.clients.any(
    (fs.FirebaseDatabase w) =>
        identical(w, client) || identical(w.app, client.app),
  );
  await again.delete();
  return 'during delete ${window.during}; after it $deleted, window client '
      'closed $closedAtNoApp, its dart app live $windowDartAppLive; again '
      'goOnline $used; window client or dart app reused $reused; after '
      'again.delete: dart apps ${_dartAppsNamed(name)}, client closed '
      '${await isClosed(client)}; ${hosts()}';
}

/// S11b: as S11 without a use between the delete and the create again: the
/// first use of the app created again closes the window client, deletes its
/// firebase_app_dart app and makes a new client.
Future<String> windowClientThenRecreate(String name) async {
  final FirebaseApp app = await Firebase.initializeApp(
    name: name,
    options: options,
  );
  final window = await deleteWithWindowUse(app);
  final FirebaseApp again = await Firebase.initializeApp(
    name: name,
    options: options,
  );
  final String used = await outcome(
    FirebaseDatabase.instanceFor(app: again).goOnline,
  );
  final fs.FirebaseDatabase client = FirebaseDatabaseDart.clientFor(again);
  final bool reused = window.clients.any(
    (fs.FirebaseDatabase w) =>
        identical(w, client) || identical(w.app, client.app),
  );
  final String result =
      'during delete ${window.during}; again goOnline $used; window client '
      'closed ${await allClosed(window.clients)}, its dart app live '
      '${_onLiveDartApp(window.clients)}; reused $reused; dart apps '
      '${_dartAppsNamed(name)}';
  await again.delete();
  return '$result; after again.delete: dart apps ${_dartAppsNamed(name)}, '
      'client closed ${await isClosed(client)}; ${hosts()}';
}

/// S13: a window client, then the app created again with other options: the
/// next use throws the StateError, and the window client is closed and its
/// firebase_app_dart app deleted before it does.
Future<String> windowClientThenOtherOptions(String name) async {
  final FirebaseApp app = await Firebase.initializeApp(
    name: name,
    options: options,
  );
  final window = await deleteWithWindowUse(app);
  await Firebase.initializeApp(name: name, options: otherKey);
  final String used = await outcome(
    FirebaseDatabase.instanceFor(app: app).goOnline,
  );
  return 'during delete ${window.during}; cached goOnline '
      '${used == otherOptionsErrorOf(name) ? 'E' : used}; window client closed '
      '${await allClosed(window.clients)}; dart apps ${_dartAppsNamed(name)}; '
      '${hosts()}';
}

/// S14: window clients for two databases of one app (the second one found
/// the firebase_app_dart app the first one created); the app created again;
/// the second database used first, then the first. Both get new clients on
/// one new firebase_app_dart app.
Future<String> windowClientsOfTwoDatabases(String name) async {
  final FirebaseApp app = await Firebase.initializeApp(
    name: name,
    options: options,
  );
  final window = await deleteWithWindowUse(app, urls: <String>[otherUrl]);
  final FirebaseApp again = await Firebase.initializeApp(
    name: name,
    options: options,
  );
  final String second = await outcome(
    FirebaseDatabase.instanceFor(app: again, databaseURL: otherUrl).goOnline,
  );
  final String first = await outcome(
    FirebaseDatabase.instanceFor(app: again).goOnline,
  );
  final fs.FirebaseDatabase a = FirebaseDatabaseDart.clientFor(again);
  final fs.FirebaseDatabase b = FirebaseDatabaseDart.clientFor(
    again,
    databaseURL: otherUrl,
  );
  final bool reused = window.clients.any(
    (fs.FirebaseDatabase w) =>
        identical(w.app, a.app) || identical(w.app, b.app),
  );
  final String result =
      'during delete ${window.during} (${window.clients.length}); second '
      '$second, first $first; one dart app ${identical(a.app, b.app)}, dart '
      'apps ${_dartAppsNamed(name)}; window clients closed '
      '${await allClosed(window.clients)}, reused $reused';
  await again.delete();
  return '$result; after again.delete: dart apps ${_dartAppsNamed(name)}, '
      'clients closed ${await allClosed(<fs.FirebaseDatabase>[a, b])}; '
      '${hosts()}';
}

/// S15: a window client; the app created again, not used; a use while its
/// own delete runs (a second window client); the app created a third time
/// and used. Each window client is closed at the next use, and the third app
/// gets a new client.
Future<String> windowClientInTwoDeletes(String name) async {
  final FirebaseApp app = await Firebase.initializeApp(
    name: name,
    options: options,
  );
  final first = await deleteWithWindowUse(app);
  final FirebaseApp again = await Firebase.initializeApp(
    name: name,
    options: options,
  );
  final second = await deleteWithWindowUse(again);
  final bool firstClosed = await allClosed(first.clients);
  final FirebaseApp third = await Firebase.initializeApp(
    name: name,
    options: options,
  );
  final String used = await outcome(
    FirebaseDatabase.instanceFor(app: third).goOnline,
  );
  final fs.FirebaseDatabase client = FirebaseDatabaseDart.clientFor(third);
  final List<fs.FirebaseDatabase> windows = <fs.FirebaseDatabase>[
    ...first.clients,
    ...second.clients,
  ];
  final bool reused = windows.any(
    (fs.FirebaseDatabase w) =>
        identical(w, client) || identical(w.app, client.app),
  );
  final String result =
      'first window ${first.during}, second window ${second.during}, first '
      'window client closed by then $firstClosed; third goOnline $used; '
      'window clients closed ${await allClosed(windows)}, reused $reused';
  await third.delete();
  return '$result; after third.delete: dart apps ${_dartAppsNamed(name)}, '
      'client closed ${await isClosed(client)}; ${hosts()}';
}

/// S16: a DatabaseReference made and used before the delete of the app
/// (on a client made before the delete, or on one made while it ran when
/// [inWindow]); after the delete its `set`, `get`, `onValue` and
/// `runTransaction` (the write made before is awaited after that `set`);
/// then the app created again and `set` again.
Future<String> keptReference(String name, {required bool inWindow}) async {
  final FirebaseApp app = await Firebase.initializeApp(
    name: name,
    options: options,
  );
  final DatabaseReference ref = FirebaseDatabase.instanceFor(app: app).ref('a');
  Future<String>? before;
  if (inWindow) {
    duringDelete = (String deleting) {
      if (deleting == name) {
        before = outcome(() => ref.set(1));
      }
    };
    try {
      await app.delete();
    } finally {
      duringDelete = null;
    }
  } else {
    before = outcome(() => ref.set(1));
    await settle();
    await app.delete();
  }
  final String set = await outcome(() => ref.set(2));
  final String beforeOutcome =
      await (before ?? Future<String>.value('not reached'));
  final String get = await outcome(ref.get);
  final String listen = await listenOutcome(ref);
  final String transaction = await outcome(
    () => ref.runTransaction((Object? value) => Transaction.success(3)),
  );
  final FirebaseApp again = await Firebase.initializeApp(
    name: name,
    options: options,
  );
  final String setAgain = await outcome(() => ref.set(4));
  final String clientSet = await outcome(
    () => FirebaseDatabaseDart.clientFor(again).ref('b').set(5),
  );
  await again.delete();
  return 'before $beforeOutcome; after the delete: set $set, get $get, '
      'onValue $listen, transaction $transaction; again: set $setAgain '
      '(a new client: $clientSet); ${hosts()}';
}

/// S18: a firebase_app_dart app of the name that another package set up
/// before the delete; a window client on it; the app created again and used.
/// The window client is closed, the other package's app is not deleted, and
/// the new client uses it.
Future<String> windowClientOnForeignDartApp(String name) async {
  final FirebaseApp app = await Firebase.initializeApp(
    name: name,
    options: options,
  );
  final dart_app.FirebaseApp foreign = dart_app.FirebaseApp.withOptions(
    dartOptionsOf(options),
    name: name,
  );
  try {
    final window = await deleteWithWindowUse(app);
    final FirebaseApp again = await Firebase.initializeApp(
      name: name,
      options: options,
    );
    final String used = await outcome(
      FirebaseDatabase.instanceFor(app: again).goOnline,
    );
    final fs.FirebaseDatabase client = FirebaseDatabaseDart.clientFor(again);
    final String result =
        'during delete ${window.during}; again goOnline $used; window client '
        'closed ${await allClosed(window.clients)}; other package app live '
        '${dart_app.Firebase.apps.contains(foreign)}, new client on it '
        '${identical(client.app, foreign)}, new client ${!window.clients.contains(client)}';
    await again.delete();
    return '$result; after again.delete: client closed '
        '${await isClosed(client)}; ${hosts()}';
  } finally {
    await foreign.delete();
  }
}

/// S19: another package's first call (its copy of `dartAppFor`) came while
/// the delete ran and created the firebase_app_dart app D1 of the name, with
/// a provider minted then; this package's window clients found D1. D1
/// carries the app being deleted as its host: after the create again it
/// outlived it, so the first use closes the window clients, deletes D1 and
/// makes the new client on a new app with the providers minted for the app
/// created again. A window client of a second database ([otherUrl]) is
/// closed at that same first use, before its own object is used.
Future<String> windowClientOnOtherPackagesWindowApp(
  String name,
) => _withTaggedFactories((_Minted minted) async {
  final FirebaseApp app = await Firebase.initializeApp(
    name: name,
    options: options,
  );
  dart_app.FirebaseApp? d1;
  final List<fs.FirebaseDatabase> window = <fs.FirebaseDatabase>[];
  duringDelete = (String deleting) {
    if (deleting != name) {
      return;
    }
    d1 = other.dartAppFor(
      app,
      tokenProviderFor: (FirebaseApp app) => FixedToken('d1-window'),
    );
    window
      ..add(FirebaseDatabaseDart.clientFor(app))
      ..add(FirebaseDatabaseDart.clientFor(app, databaseURL: otherUrl));
  };
  try {
    await app.delete();
  } finally {
    duringDelete = null;
  }
  try {
    await settle();
    final int sentBefore = server.receivedAuthTokens.length;
    final FirebaseApp again = await Firebase.initializeApp(
      name: name,
      options: options,
    );
    final String used = await outcome(
      FirebaseDatabase.instanceFor(app: again).goOnline,
    );
    final fs.FirebaseDatabase client = FirebaseDatabaseDart.clientFor(again);
    await settle();
    final String result =
        'window clients on D1 '
        '${window.every((fs.FirebaseDatabase w) => identical(w.app, d1))}; '
        'again goOnline $used; window clients closed '
        '${await allClosed(window)}, reused ${window.contains(client)}; D1 live '
        '${dart_app.Firebase.apps.any((dart_app.FirebaseApp a) => identical(a, d1))}, '
        'new client on D1 ${identical(client.app, d1)}; client token provider '
        '${minted.tokenOf(client)}; tokens sent after the create again '
        '${server.receivedAuthTokens.sublist(sentBefore)}';
    await again.delete();
    return result;
  } finally {
    await d1?.delete();
  }
});

/// A token provider tagged with the call of the factory that made it.
class _TaggedToken extends FixedToken {
  _TaggedToken(super.token);
}

/// An App Check provider tagged with the call of the factory that made it.
class _TaggedAppCheck extends dart_app.AppCheckTokenProvider {
  _TaggedAppCheck(this.tag);

  final String tag;

  @override
  Future<dart_app.AppCheckTokenResult> getToken({
    required bool forceRefresh,
  }) async => dart_app.AppCheckTokenResult('app-check-$tag');

  @override
  Stream<dart_app.AppCheckTokenResult> get onTokenChanged =>
      const Stream<dart_app.AppCheckTokenResult>.empty();
}

/// The providers that the tagged factories of [_withTaggedFactories] made,
/// in call order, and the FlutterFire app of each token factory call.
class _Minted {
  final List<_TaggedToken> tokens = <_TaggedToken>[];
  final List<_TaggedAppCheck> appChecks = <_TaggedAppCheck>[];
  final List<FirebaseApp> askedFor = <FirebaseApp>[];

  /// The index in [tokens] of the token provider of [client]'s app, -1 for
  /// another one.
  int tokenOf(fs.FirebaseDatabase client) {
    final dart_app.AuthTokenProvider auth = client.app.authProvider;
    final Object token = auth is TokenOnChangeProvider ? auth.provider : auth;
    return tokens.indexWhere((_TaggedToken p) => identical(p, token));
  }

  /// The index in [appChecks] of the App Check provider of [client]'s app,
  /// -1 for another one or none.
  int appCheckOf(fs.FirebaseDatabase client) => appChecks.indexWhere(
    (_TaggedAppCheck p) => identical(p, client.app.appCheckProvider),
  );
}

/// Runs [body] with factories that mint a tagged token (`token-<n>`) and
/// App Check provider per call.
Future<String> _withTaggedFactories(
  Future<String> Function(_Minted minted) body,
) async {
  final _Minted minted = _Minted();
  final DartDatabaseConfig saved = DartFirebaseDatabase.config;
  DartFirebaseDatabase.config = DartDatabaseConfig(
    tokenProviderFor: (FirebaseApp app) {
      minted.askedFor.add(app);
      final _TaggedToken made = _TaggedToken('token-${minted.tokens.length}');
      minted.tokens.add(made);
      return made;
    },
    appCheckProviderFor: (FirebaseApp app) {
      final _TaggedAppCheck made = _TaggedAppCheck(
        '${minted.appChecks.length}',
      );
      minted.appChecks.add(made);
      return made;
    },
  );
  try {
    return await body(minted);
  } finally {
    DartFirebaseDatabase.config = saved;
  }
}

/// S17: S11b with factories that mint a tagged token and App Check provider
/// per call: after the create again, the client's providers are the ones
/// minted for the app created again, never the window ones, and the server
/// gets the new token only. The factories are asked with the live
/// FlutterFire app, not the object the kept instance was made with.
Future<String> windowProvidersNotKept(String name) => _withTaggedFactories((
  _Minted minted,
) async {
  final FirebaseApp app = await Firebase.initializeApp(
    name: name,
    options: options,
  );
  final window = await deleteWithWindowUse(app);
  await settle();
  final int sentBefore = server.receivedAuthTokens.length;
  final FirebaseApp again = await Firebase.initializeApp(
    name: name,
    options: options,
  );
  await outcome(FirebaseDatabase.instanceFor(app: again).goOnline);
  final fs.FirebaseDatabase client = FirebaseDatabaseDart.clientFor(again);
  await settle();
  final List<String?> sentAfter = server.receivedAuthTokens.sublist(sentBefore);
  final String result =
      'during delete ${window.during}; minted ${minted.tokens.length} '
      'token and ${minted.appChecks.length} App Check providers; client '
      'token provider ${minted.tokenOf(client)}, App Check provider '
      '${minted.appCheckOf(client)}; tokens sent after the create again '
      '$sentAfter; last factory call with the first app object '
      '${identical(minted.askedFor.last, app)}, with the live app '
      '${minted.askedFor.last == Firebase.app(name)}';
  await again.delete();
  return result;
});

/// S14b: a window client of the app's database only; the app created again;
/// a second database used first (it would adopt the firebase_app_dart app
/// made in the window, with the window providers, if that app were kept),
/// then the first database. Neither client carries a window provider, and
/// the server gets the new token only.
Future<String> windowClientThenOtherDatabaseFirst(String name) =>
    _withTaggedFactories((_Minted minted) async {
      final FirebaseApp app = await Firebase.initializeApp(
        name: name,
        options: options,
      );
      final window = await deleteWithWindowUse(app);
      await settle();
      final int sentBefore = server.receivedAuthTokens.length;
      final FirebaseApp again = await Firebase.initializeApp(
        name: name,
        options: options,
      );
      final String second = await outcome(
        FirebaseDatabase.instanceFor(
          app: again,
          databaseURL: otherUrl,
        ).goOnline,
      );
      final String first = await outcome(
        FirebaseDatabase.instanceFor(app: again).goOnline,
      );
      final fs.FirebaseDatabase a = FirebaseDatabaseDart.clientFor(again);
      final fs.FirebaseDatabase b = FirebaseDatabaseDart.clientFor(
        again,
        databaseURL: otherUrl,
      );
      await settle();
      final String result =
          'during delete ${window.during}; second $second, first $first; '
          'window client closed ${await allClosed(window.clients)}, reused '
          '${window.clients.contains(a)}, its dart app live '
          '${_onLiveDartApp(window.clients)}; one dart app '
          '${identical(a.app, b.app)}; token providers ${minted.tokenOf(a)} '
          '${minted.tokenOf(b)}, App Check providers ${minted.appCheckOf(a)} '
          '${minted.appCheckOf(b)}; tokens sent after the create again '
          '${server.receivedAuthTokens.sublist(sentBefore)}';
      await again.delete();
      return '$result; after again.delete: dart apps ${_dartAppsNamed(name)}, '
          'clients closed ${await allClosed(<fs.FirebaseDatabase>[a, b])}';
    });

/// S20: this package's first use of the app while the delete runs, whose
/// client factory throws after `dartAppFor` created the firebase_app_dart
/// app D1; the app created again and used. D1 is deleted at the throw, so
/// the new client gets providers minted for the app created again.
Future<String> windowFactoryThrows(String name) =>
    _withTaggedFactories((_Minted minted) async {
      final FirebaseApp app = await Firebase.initializeApp(
        name: name,
        options: options,
      );
      final DatabaseClientFactory saved = DartFirebaseDatabase.clientFactory;
      String during = 'not reached';
      int dartAppsAfterThrow = -1;
      duringDelete = (String deleting) {
        if (deleting != name) {
          return;
        }
        DartFirebaseDatabase.clientFactory =
            (dart_app.FirebaseApp dartApp, DatabaseClientSettings settings) =>
                throw StateError('factory failed');
        during = 'ok';
        try {
          FirebaseDatabaseDart.clientFor(app);
        } on Object catch (e) {
          during = describe(e);
        } finally {
          DartFirebaseDatabase.clientFactory = saved;
        }
        dartAppsAfterThrow = _dartAppsNamed(name);
      };
      try {
        await app.delete();
      } finally {
        duringDelete = null;
        DartFirebaseDatabase.clientFactory = saved;
      }
      final FirebaseApp again = await Firebase.initializeApp(
        name: name,
        options: options,
      );
      final int sentBefore = server.receivedAuthTokens.length;
      final String used = await outcome(
        FirebaseDatabase.instanceFor(app: again).goOnline,
      );
      final fs.FirebaseDatabase client = FirebaseDatabaseDart.clientFor(again);
      await settle();
      final String result =
          'during delete $during; dart apps after the throw '
          '$dartAppsAfterThrow; again goOnline $used; minted '
          '${minted.tokens.length} token providers; client token provider '
          '${minted.tokenOf(client)}, App Check provider '
          '${minted.appCheckOf(client)}; tokens sent after the create again '
          '${server.receivedAuthTokens.sublist(sentBefore)}';
      await again.delete();
      return '$result; after again.delete: dart apps ${_dartAppsNamed(name)}';
    });

/// S13b: S13 through `instanceFor` of the app created with other options
/// (`forApp` throws, no getter runs): the window client is closed and its
/// firebase_app_dart app deleted before the throw.
Future<String> windowClientThenOtherOptionsViaForApp(String name) async {
  final FirebaseApp app = await Firebase.initializeApp(
    name: name,
    options: options,
  );
  final window = await deleteWithWindowUse(app);
  final FirebaseApp again = await Firebase.initializeApp(
    name: name,
    options: otherKey,
  );
  final String used = await outcome(
    FirebaseDatabase.instanceFor(app: again).goOnline,
  );
  return 'during delete ${window.during}; new object goOnline '
      '${used == otherOptionsErrorOf(name) ? 'E' : used}; window client closed '
      '${await allClosed(window.clients)}; dart apps ${_dartAppsNamed(name)}; '
      '${hosts()}';
}

/// S13c: S13b with a database URL whose `?ns=` is not UTF-8, which
/// `forApp` cannot key: the window client is still closed and its
/// firebase_app_dart app deleted before the other-options throw.
Future<String> windowClientThenUnreadableUrl(String name) async {
  final FirebaseApp app = await Firebase.initializeApp(
    name: name,
    options: options,
  );
  final window = await deleteWithWindowUse(app);
  final FirebaseApp again = await Firebase.initializeApp(
    name: name,
    options: otherKey,
  );
  final String used = await outcome(
    () => FirebaseDatabase.instanceFor(
      app: again,
      databaseURL: '$otherUrl?ns=%FF',
    ).goOnline(),
  );
  final String result =
      'during delete ${window.during}; new object goOnline '
      '${used == otherOptionsErrorOf(name) ? 'E' : used}; window client closed '
      '${await allClosed(window.clients)}; dart apps ${_dartAppsNamed(name)}';
  await again.delete();
  return result;
}

/// S18b: S18 with tagged factories. The other package's app had no token or
/// App Check provider, so `dartAppFor` gave it the ones minted in the window,
/// for the app being deleted (`installAuthProvider` with that app as the
/// host). After the create again those providers outlived their host:
/// `dartAppFor` removes them and installs the ones minted for the app
/// created again, which the new client sends.
Future<String> foreignDartAppGetsWindowProviders(String name) =>
    _withTaggedFactories((_Minted minted) async {
      final FirebaseApp app = await Firebase.initializeApp(
        name: name,
        options: options,
      );
      final dart_app.FirebaseApp foreign = dart_app.FirebaseApp.withOptions(
        dartOptionsOf(options),
        name: name,
      );
      try {
        final window = await deleteWithWindowUse(app);
        await settle();
        final int sentBefore = server.receivedAuthTokens.length;
        final FirebaseApp again = await Firebase.initializeApp(
          name: name,
          options: options,
        );
        await outcome(FirebaseDatabase.instanceFor(app: again).goOnline);
        final fs.FirebaseDatabase client = FirebaseDatabaseDart.clientFor(
          again,
        );
        await settle();
        final String result =
            'during delete ${window.during}; window client closed '
            '${await allClosed(window.clients)}; new client on the other '
            "package's app ${identical(client.app, foreign)}; minted "
            '${minted.tokens.length} token providers; client token provider '
            '${minted.tokenOf(client)}, App Check provider '
            '${minted.appCheckOf(client)}; tokens sent after the create again '
            '${server.receivedAuthTokens.sublist(sentBefore)}';
        await again.delete();
        return result;
      } finally {
        await foreign.delete();
      }
    });

/// S12: the cached object used, the app deleted (no use while the delete
/// runs) and created again, the cached object used again, the app created
/// again deleted.
Future<String> plainRecreate(String name) async {
  final FirebaseApp app = await Firebase.initializeApp(
    name: name,
    options: options,
  );
  final FirebaseDatabase db = FirebaseDatabase.instanceFor(app: app);
  await db.goOnline();
  final fs.FirebaseDatabase first = FirebaseDatabaseDart.clientFor(app);
  await app.delete();
  final bool firstClosed = await isClosed(first);
  final FirebaseApp again = await Firebase.initializeApp(
    name: name,
    options: options,
  );
  final String used = await outcome(db.goOnline);
  final fs.FirebaseDatabase second = FirebaseDatabaseDart.clientFor(again);
  await again.delete();
  return 'first client closed $firstClosed; again goOnline $used; same '
      'client ${identical(first, second)}; after again.delete: dart apps '
      '${_dartAppsNamed(name)}, client closed ${await isClosed(second)}; '
      '${hosts()}';
}

int _dartAppsNamed(String name) => dart_app.Firebase.apps
    .where((dart_app.FirebaseApp candidate) => candidate.name == name)
    .length;

/// The tests of this file. The outcomes are the same on every core: while
/// the delete runs, `dartAppFor` refuses with `firebase_core`'s no-app, so no
/// client is made in that time, on a core that deletes the
/// firebase_app_dart app with the FlutterFire app (the Dart core) and on
/// those that do not (the native-like and web-like cores).
///
/// [windowReached] is false on the Dart core, which removes the app before
/// [duringDelete] could run (it has no such hook): no use comes while the
/// delete runs there.
void defineDeleteWindowTests({bool windowReached = true}) {
  const String emu = 'null|localhost:9000|memory';
  const String mem = 'null|null|memory';
  String clients(BeforeDelete s, int n) =>
      '[${List<String>.filled(n, s == BeforeDelete.emulator ? emu : mem).join(', ')}]';

  group('a use during the delete', () {
    for (final BeforeDelete s in BeforeDelete.values) {
      test('S1 same options, ${s.name}: no-app during the delete; every later '
          'path works, every client keeps the setting', () async {
        expect(
          await useDuringDelete('s1-${s.name}', options, s),
          'during delete core/no-app; clientFor(again) ok; instanceFor(url) '
          'set pending; instanceFor(url/) set pending; cached goOnline ok; '
          '${clients(s, 2)}',
        );
      });

      test('S2 other options, ${s.name}: no-app during the delete; the new '
          'paths throw, and so does the cached object', () async {
        final String name = 's2-${s.name}';
        final String got = await useDuringDelete(name, otherKey, s);
        expect(
          got.replaceAll(
            RegExp(
              'StateError: The Firebase app "$name" was deleted and created[^;]*',
            ),
            'E',
          ),
          'during delete core/no-app; clientFor(again) E; instanceFor(url) '
          'set E; instanceFor(url/) set E; cached goOnline E; '
          '${clients(s, 1)}',
        );
      });
    }
  });

  group('the firebase_app_dart app deleted directly', () {
    for (final BeforeDelete s in BeforeDelete.values) {
      test('S10 ${s.name}: one new client, with the setting', () async {
        expect(
          await dartAppDeletedDirectly('s10-${s.name}', s),
          'clientFor(app) ok; instanceFor(url/) set pending; cached goOnline '
          'ok; ${clients(s, 2)}',
        );
      });
    }
  });

  test('S3 created again with the earlier options after other ones: the name '
      'works again', () async {
    expect(
      await earlierOptionsAgain('s3'),
      'with other options E; with the earlier options again: cached ok, '
      'clientFor(new) ok, clientFor(old) ok; [$emu, $emu]',
    );
  });

  group('the first use while the delete runs', () {
    final String during = windowReached ? 'ok' : 'not reached';
    // The index of the providers minted for the app created again.
    final int fresh = windowReached ? 1 : 0;
    test('S11 no token provider: the client made then is closed at the '
        'no-app use after the delete and never reused', () async {
      expect(
        await firstUseDuringDelete('w1'),
        'during delete $during; after it core/no-app, window client closed '
        'true, its dart app live false; again goOnline ok; window client or '
        'dart app reused false; after again.delete: dart apps 0, client '
        'closed true; ${windowReached ? '[$mem, $mem]' : '[$mem]'}',
      );
    });

    test(
      'S11b the first use of the app created again closes the client made '
      'then, deletes its firebase_app_dart app and makes a new client',
      () async {
        expect(
          await windowClientThenRecreate('w3'),
          'during delete $during; again goOnline ok; window client closed true, '
          'its dart app live false; reused false; dart apps 1; after '
          'again.delete: dart apps 0, client closed true; '
          '${windowReached ? '[$mem, $mem]' : '[$mem]'}',
        );
      },
    );

    test('S13 created again with other options: StateError, and the client '
        'made then is closed and its firebase_app_dart app deleted', () async {
      expect(
        await windowClientThenOtherOptions('w4'),
        'during delete $during; cached goOnline E; window client closed true; '
        'dart apps 0; ${windowReached ? '[$mem]' : '[]'}',
      );
    });

    test('S14 two databases of one app: both window clients closed, both new '
        'clients on one new firebase_app_dart app', () async {
      expect(
        await windowClientsOfTwoDatabases('w5'),
        'during delete $during (${windowReached ? 2 : 0}); second ok, first '
        'ok; one dart app true, dart apps 1; window clients closed true, '
        'reused false; after again.delete: dart apps 0, clients closed true; '
        '${windowReached ? '[$mem, $otherUrl|null|memory, $otherUrl|null|memory, $mem]' : '[$otherUrl|null|memory, $mem]'}',
      );
    });

    test('S15 a use in the delete window of the app created again: the same '
        'rules, the third app gets a new client', () async {
      expect(
        await windowClientInTwoDeletes('w6'),
        'first window $during, second window $during, first window client '
        'closed by then true; third goOnline ok; window clients closed true, '
        'reused false; after third.delete: dart apps 0, client closed true; '
        '${windowReached ? '[$mem, $mem, $mem]' : '[$mem]'}',
      );
    });

    // Only where a use comes in the window: the Dart core keeps its own
    // firebase_app_dart app per FlutterFire app.
    if (windowReached) {
      test('S18 a window client on a firebase_app_dart app another package '
          'set up is closed; that app is kept', () async {
        expect(
          await windowClientOnForeignDartApp('w8'),
          'during delete $during; again goOnline ok; window client closed true; '
          'other package app live true, new client on it true, new client true; '
          'after again.delete: client closed true; '
          '[$mem, $mem]',
        );
      });
    }

    const String live =
        'last factory call with the first app object false, with the live '
        'app true';
    test('S17 the providers of the client after the create again are minted '
        'for the app created again, never the window ones', () async {
      expect(
        await windowProvidersNotKept('w7'),
        windowReached
            ? 'during delete ok; minted 2 token and 2 App Check providers; '
                  'client token provider 1, App Check provider 1; tokens sent '
                  'after the create again [token-1]; $live'
            : 'during delete not reached; minted 1 token and 1 App Check '
                  'providers; client token provider 0, App Check provider 0; '
                  'tokens sent after the create again [token-0]; $live',
      );
    });

    // Only where a use comes in the window (see S18).
    if (windowReached) {
      test('S19 another package created the firebase_app_dart app in the '
          'window; the window clients are closed, that app is deleted, and '
          'the new client gets a new app with providers minted for the app '
          'created again', () async {
        expect(
          await windowClientOnOtherPackagesWindowApp('w9'),
          'window clients on D1 true; again goOnline ok; window clients '
          'closed true, reused false; D1 live false, new client on D1 false; '
          'client token provider 0; tokens sent after the create again '
          '[token-0]',
        );
      });

      test('S18b the other package\'s app is kept, and the providers minted '
          'in the window are replaced by ones minted for the app created '
          'again', () async {
        expect(
          await foreignDartAppGetsWindowProviders('w12'),
          'during delete ok; window client closed true; new client on the '
          "other package's app true; minted 2 token providers; client token "
          'provider 1, App Check provider 1; tokens sent after the create '
          'again [token-1]',
        );
      });
    }

    test('S14b a second database used first after the create again: no '
        'client carries a window provider', () async {
      expect(
        await windowClientThenOtherDatabaseFirst('w10'),
        'during delete $during; second ok, first ok; window client closed '
        'true, reused false, its dart app live false; one dart app true; '
        'token providers $fresh $fresh, App Check providers $fresh $fresh; '
        'tokens sent after the create again [token-$fresh]; after '
        'again.delete: dart apps 0, clients closed true',
      );
    });

    test(
      'S20 the client factory throws in the window: the firebase_app_dart '
      'app made then is deleted, the app created again gets new providers',
      () async {
        expect(
          await windowFactoryThrows('w11'),
          windowReached
              ? 'during delete StateError: factory failed; dart apps after the '
                    'throw 0; again goOnline ok; minted 2 token providers; '
                    'client token provider 1, App Check provider 1; tokens sent '
                    'after the create again [token-1]; after again.delete: dart '
                    'apps 0'
              : 'during delete not reached; dart apps after the throw -1; again '
                    'goOnline ok; minted 1 token providers; client token '
                    'provider 0, App Check provider 0; tokens sent after the '
                    'create again [token-0]; after again.delete: dart apps 0',
        );
      },
    );

    // Only where a use comes in the window: without a kept instance (the
    // Dart core) the URL makes a client, which the invariant check of that
    // file refuses for a database it does not name.
    if (windowReached) {
      test('S13c an unreadable database URL with other options: the client '
          'made then is still closed before the StateError', () async {
        expect(
          await windowClientThenUnreadableUrl('w14'),
          'during delete ok; new object goOnline E; window client closed '
          'true; dart apps 0',
        );
      });
    }

    test(
      'S13b through instanceFor with other options: StateError, and the '
      'client made then is closed and its firebase_app_dart app deleted',
      () async {
        expect(
          await windowClientThenOtherOptionsViaForApp('w13'),
          windowReached
              ? 'during delete ok; new object goOnline E; window client closed '
                    'true; dart apps 0; [$mem]'
              // No window client on the Dart core, so no kept instance of the
              // name: the new object is made and works.
              : 'during delete not reached; new object goOnline ok; window '
                    'client closed true; dart apps 1; [$mem]',
        );
      },
    );

    test('S12 without a use then, the app created again gets a new client, '
        'closed with it', () async {
      expect(
        await plainRecreate('w2'),
        'first client closed true; again goOnline ok; same client false; '
        'after again.delete: dart apps 0, client closed true; [$mem, $mem]',
      );
    });
  });

  group('a DatabaseReference kept across the delete', () {
    test('S16 made before the delete: no-app after it, the new client after '
        'the create again', () async {
      expect(
        await keptReference('k1', inWindow: false),
        'before firebase_database/database-closed; after the delete: set '
        'core/no-app, get core/no-app, '
        'onValue error core/no-app, transaction core/no-app; again: set '
        'pending (a new client: pending); [$mem, $mem]',
      );
    });

    test('S16b first used while the delete runs: no-app after it, the new '
        'client after the create again', () async {
      expect(
        await keptReference('k2', inWindow: true),
        'before ${windowReached ? 'firebase_database/database-closed' : 'not reached'}; '
        'after the delete: set core/no-app, get core/no-app, onValue error '
        'core/no-app, transaction core/no-app; again: set pending (a new '
        'client: pending); ${windowReached ? '[$mem, $mem]' : '[$mem]'}',
      );
    });
  });

  group('one app name in two tests of one process', () {
    test(
      'the first test uses a database of the name and deletes the app',
      () async {
        final FirebaseApp app = await Firebase.initializeApp(
          name: 'suite',
          options: options,
        );
        await FirebaseDatabase.instanceFor(app: app).goOnline();
        await app.delete();
      },
    );

    test('a later test creates the name with other options: clientFor throws, '
        'no client', () async {
      final FirebaseApp app = await Firebase.initializeApp(
        name: 'suite',
        options: otherKey,
      );
      expect(() => FirebaseDatabaseDart.clientFor(app), throwsStateError);
      expect(hosts(), isEmpty);
    });
  });
}
