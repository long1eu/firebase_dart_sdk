// Against the Data Connect emulator (tool/start_data_connect_emulator.sh, fixture
// tool/data_connect_emulator/dataconnect: service `test-service`, connector `test-connector`).
//
// On the VM the calls go over gRPC and the emulator is `FIREBASE_DATA_CONNECT_EMULATOR_HOST`; in
// Chrome they go over REST and the emulator is the address in test/browser/emulator_host.txt
// (tool/test_browser_data_connect.sh). Without an address the tests skip with a reason.
//
// Every behaviour below that belongs to the emulator and not to the service is marked "emulator
// only" (R9): the emulator checks no token signature, and its messages are its own.
@Tags(<String>['emulator'])
library;

import 'dart:async';
import 'dart:convert';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart'
    show environmentVariable;
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:test/test.dart';

import '../browser/emulator_host.dart';

/// True in a browser (dart2js and dart2wasm), false on the VM.
const bool _isWeb = bool.fromEnvironment('dart.library.js_interop');

const ConnectorConfig _connector = ConnectorConfig(
  location: 'us-central1',
  serviceId: 'test-service',
  connector: 'test-connector',
);

int _appCount = 0;

/// An ID token without a signature (`alg: none`), as the emulator accepts it (PROBE, line 46):
/// emulator only. [claims] is the payload.
String _unsignedToken(Map<String, Object?> claims) {
  String part(Map<String, Object?> json) =>
      base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
  return '${part(<String, Object?>{'alg': 'none', 'typ': 'JWT'})}.${part(claims)}.';
}

/// A token whose payload names a user: the emulator accepts it (emulator only).
String _userToken(String uid) => _unsignedToken(<String, Object?>{
  'sub': uid,
  'user_id': uid,
  'aud': 'demo-test',
  'iss': 'https://securetoken.google.com/demo-test',
});

/// An Auth provider that always gives [token] for [uid].
final class _FixedAuth extends AuthTokenProvider {
  _FixedAuth(this.token, this._uid);

  final String token;
  final String? _uid;

  /// How many times a refresh was forced.
  int forcedRefreshes = 0;

  @override
  Future<GetTokenResult> getAccessToken({required bool forceRefresh}) async {
    if (forceRefresh) {
      forcedRefreshes++;
    }
    return GetTokenResult(token);
  }

  @override
  String? get uid => _uid;

  @override
  Stream<AuthTokenChange> get onTokenChanged =>
      const Stream<AuthTokenChange>.empty();
}

Future<void> main() async {
  // On the web, the emulator as `http://host:port` from the test page; the VM reads the
  // environment through `DataConnect.emulatorFromEnvironment`.
  Uri? webEmulator;
  String? skip;
  if (_isWeb) {
    await loadEmulatorHost();
    final String? address = emulatorHost;
    webEmulator = address == null ? null : Uri.parse('http://$address');
    skip = emulatorSkipReason;
  } else if (environmentVariable('FIREBASE_DATA_CONNECT_EMULATOR_HOST') ==
      null) {
    skip =
        'FIREBASE_DATA_CONNECT_EMULATOR_HOST is not set: start the emulator with '
        'tool/start_data_connect_emulator.sh and export the variable it prints.';
  }

  /// A client for the emulator, signed in as [token] when it is not null; closed with the test.
  DataConnect client({String? token, String? uid, _FixedAuth? auth}) {
    final FirebaseApp app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: 'fake-api-key',
        appId: '1:1234567890:web:integration',
        projectId: 'demo-test',
      ),
      name: 'integration-${_appCount++}',
    );
    if (auth != null) {
      app.authProvider = auth;
      // The setter warms the provider up with one forced call; count only the client's own.
      auth.forcedRefreshes = 0;
    } else if (token != null) {
      app.authProvider = _FixedAuth(token, uid);
    }
    final Uri? onWeb = webEmulator;
    final DataConnect dataConnect = onWeb == null
        ? DataConnect.emulatorFromEnvironment(app, connector: _connector)!
        : DataConnect.emulator(
            app,
            connector: _connector,
            host: onWeb.host,
            port: onWeb.port,
          );
    addTearDown(() async {
      await dataConnect.close();
      await app.delete();
    });
    return dataConnect;
  }

  List<Map<String, Object?>> itemsOf(Map<String, Object?> data) =>
      <Map<String, Object?>>[
        for (final Object? item in data['items']! as List<Object?>)
          (item! as Map<String, Object?>),
      ];

  String uniqueName(String label) =>
      '$label-${DateTime.now().microsecondsSinceEpoch}';

  Future<String> createItem(DataConnect dataConnect, String name) async {
    final Map<String, Object?> created = await dataConnect.executeMutation(
      'CreateItem',
      variables: <String, Object?>{'name': name},
    );
    return (created['item_insert']! as Map<String, Object?>)['id']! as String;
  }

  group('emulator', () {
    test('CreateItem returns the id of the new row', () async {
      final DataConnect dataConnect = client();
      final String id = await createItem(dataConnect, uniqueName('created'));
      expect(id, isNotEmpty);
    }, skip: skip);

    test('ListItems lists what CreateItem wrote', () async {
      // ListItems and CreateItem are @auth(level: PUBLIC): the emulator takes them without a
      // token (emulator only; the service answers the same for a public operation).
      final DataConnect dataConnect = client();
      final String name = uniqueName('listed');
      final String id = await createItem(dataConnect, name);

      final Map<String, Object?> data = await dataConnect.executeQuery(
        'ListItems',
      );

      expect(
        itemsOf(data),
        contains(equals(<String, Object?>{'id': id, 'name': name})),
      );
    }, skip: skip);

    test(
      'a typed query reads the same data and says it came from the server',
      () async {
        final DataConnect dataConnect = client();
        final String name = uniqueName('typed');
        await createItem(dataConnect, name);

        final QueryRef<List<String>, void> ref = dataConnect
            .query<List<String>, void>(
              'ListItems',
              decode: (Map<String, Object?> data) => <String>[
                for (final Map<String, Object?> item in itemsOf(data))
                  item['name']! as String,
              ],
            );
        final QueryResult<List<String>, void> result = await ref.execute();

        expect(result.data, contains(name));
      },
      skip: skip,
    );

    test(
      'concurrent identical queries share one response and its fetch time',
      () async {
        final DataConnect dataConnect = client();
        final String name = uniqueName('shared');
        await createItem(dataConnect, name);
        final DateTime before = DateTime.now();

        final List<QueryResult<Map<String, Object?>, void>> results =
            await Future.wait(<Future<QueryResult<Map<String, Object?>, void>>>[
              for (int i = 0; i < 3; i++)
                dataConnect
                    .query<Map<String, Object?>, void>(
                      'ListItems',
                      decode: (Map<String, Object?> data) => data,
                    )
                    .execute(),
            ]);

        for (final QueryResult<Map<String, Object?>, void> result in results) {
          expect(result.data, results.first.data);
          expect(result.fetchTime, results.first.fetchTime);
        }
        expect(results.first.fetchTime.isUtc, isTrue);
        expect(results.first.fetchTime.isBefore(before), isFalse);
      },
      skip: skip,
    );

    test('an unknown operation is not-found', () async {
      final DataConnect dataConnect = client();
      await expectLater(
        dataConnect.executeQuery('NoSuchOperation'),
        throwsA(
          isA<DataConnectException>()
              .having((DataConnectException e) => e.code, 'code', 'not-found')
              .having((DataConnectException e) => e.cause, 'cause', isNull),
        ),
      );
    }, skip: skip);

    test('a missing variable is a partial-error with no data', () async {
      // Emulator only: a missing required variable is a GraphQL error of an HTTP 200 / OK response,
      // with `data: null`, and the message names the variable; the real service words it its own way.
      final DataConnect dataConnect = client();
      await expectLater(
        dataConnect.executeMutation('CreateItem'),
        throwsA(
          isA<DataConnectOperationException<Object?>>()
              .having(
                (DataConnectOperationException<Object?> e) => e.code,
                'code',
                'partial-error',
              )
              .having(
                (DataConnectOperationException<Object?> e) => e.rawData,
                'rawData',
                isNull,
              )
              .having(
                (DataConnectOperationException<Object?> e) => e.errors,
                'errors',
                isNotEmpty,
              )
              .having(
                (DataConnectOperationException<Object?> e) =>
                    e.errors.first.message,
                'first message',
                contains('name'),
              ),
        ),
      );
    }, skip: skip);

    test('a token without a user id is unauthenticated', () async {
      // Emulator only: it takes any unsigned token, and refuses one whose payload has neither
      // `sub` nor `user_id`. The provider keeps giving the same token, so the one retry after
      // the refusal finds no new token and the call ends unauthenticated.
      final _FixedAuth auth = _FixedAuth(
        _unsignedToken(<String, Object?>{'aud': 'demo-test'}),
        null,
      );
      final DataConnect dataConnect = client(auth: auth);
      await expectLater(
        dataConnect.executeQuery('MyItems'),
        throwsA(
          isA<DataConnectException>().having(
            (DataConnectException e) => e.code,
            'code',
            'unauthenticated',
          ),
        ),
      );
      expect(auth.forcedRefreshes, 1, reason: 'one forced refresh, no more');
    }, skip: skip);

    test('MyItems with a token that has a user id gives an empty list', () async {
      // Emulator only: the token is not verified, only read for `sub`. The fixture's CreateItem
      // sets no `owner`, so no row belongs to this user.
      final DataConnect dataConnect = client(
        token: _userToken('integration-user'),
        uid: 'integration-user',
      );
      await createItem(dataConnect, uniqueName('unowned'));

      final Map<String, Object?> data = await dataConnect.executeQuery(
        'MyItems',
      );

      expect(itemsOf(data), isEmpty);
    }, skip: skip);

    test('DeleteItem removes the row', () async {
      final DataConnect dataConnect = client();
      final String id = await createItem(dataConnect, uniqueName('deleted'));
      expect(
        itemsOf(
          await dataConnect.executeQuery('ListItems'),
        ).map((Map<String, Object?> i) => i['id']),
        contains(id),
      );

      await dataConnect.executeMutation(
        'DeleteItem',
        variables: <String, Object?>{'id': id},
      );

      expect(
        itemsOf(
          await dataConnect.executeQuery('ListItems'),
        ).map((Map<String, Object?> i) => i['id']),
        isNot(contains(id)),
      );
    }, skip: skip);
  });
}
