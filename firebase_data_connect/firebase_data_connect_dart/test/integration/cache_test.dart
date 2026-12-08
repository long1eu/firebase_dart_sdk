// The query cache against the Data Connect emulator (tool/start_data_connect_emulator.sh, fixture
// tool/data_connect_emulator/dataconnect: service `test-service`, connector `test-connector`).
//
// The emulator cannot be asked how many requests it got, so "no request was made" is shown by a
// row that another client inserted in between and that the cached result does not have.
//
// On the VM the emulator is `FIREBASE_DATA_CONNECT_EMULATOR_HOST`; in Chrome it is the address in
// test/browser/emulator_host.txt. Without an address the tests skip with a reason.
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

const bool _isWeb = bool.fromEnvironment('dart.library.js_interop');

const ConnectorConfig _connector = ConnectorConfig(
  location: 'us-central1',
  serviceId: 'test-service',
  connector: 'test-connector',
);

int _appCount = 0;

/// An ID token without a signature that names [uid]: the emulator accepts it (emulator only).
String _userToken(String uid) {
  String part(Map<String, Object?> json) =>
      base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
  return '${part(<String, Object?>{'alg': 'none', 'typ': 'JWT'})}.'
      '${part(<String, Object?>{'sub': uid, 'user_id': uid, 'aud': 'demo-test', 'iss': 'https://securetoken.google.com/demo-test'})}.';
}

/// An Auth provider whose user a test changes.
final class _SwitchingAuth extends AuthTokenProvider {
  _SwitchingAuth(this.uid);

  final StreamController<AuthTokenChange> _changes =
      StreamController<AuthTokenChange>.broadcast(sync: true);

  @override
  String? uid;

  String get _token => uid == null ? '' : _userToken(uid!);

  void become(String? uid) {
    this.uid = uid;
    _changes.add(AuthTokenChange(_token));
  }

  @override
  Future<IdTokenResult> getAccessToken({required bool forceRefresh}) async =>
      IdTokenResult(_token);

  @override
  Stream<AuthTokenChange> get onTokenChanged => _changes.stream;
}

Future<void> main() async {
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

  /// A client for the emulator with [cache]; closed with the test.
  DataConnect client({CacheSettings? cache, AuthTokenProvider? auth}) {
    final FirebaseApp app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: 'fake-api-key',
        appId: '1:1234567890:web:integration',
        projectId: 'demo-test',
      ),
      name: 'cache-integration-${_appCount++}',
    );
    if (auth != null) {
      app.authProvider = auth;
    }
    final Uri? onWeb = webEmulator;
    final DataConnect dataConnect = onWeb == null
        ? DataConnect.emulatorFromEnvironment(
            app,
            connector: _connector,
            cache: cache,
          )!
        : DataConnect.emulator(
            app,
            connector: _connector,
            host: onWeb.host,
            port: onWeb.port,
            cache: cache,
          );
    addTearDown(() async {
      await dataConnect.close();
      await app.delete();
    });
    return dataConnect;
  }

  QueryRef<List<String>, void> names(
    DataConnect dataConnect, [
    String operation = 'ListItems',
  ]) => dataConnect.query<List<String>, void>(
    operation,
    decode: (Map<String, Object?> data) => <String>[
      for (final Object? item in data['items']! as List<Object?>)
        (item! as Map<String, Object?>)['name']! as String,
    ],
  );

  String uniqueName(String label) =>
      '$label-${DateTime.now().microsecondsSinceEpoch}';

  Future<void> createItem(DataConnect dataConnect, String name) =>
      dataConnect.executeMutation(
        'CreateItem',
        variables: <String, Object?>{'name': name},
      );

  const CacheSettings oneHour = CacheSettings(maxAge: Duration(hours: 1));

  group('cache against the emulator', () {
    test('preferCache with a maxAge of an hour: the second execute is '
        'answered from the cache, without a request', () async {
      final DataConnect cached = client(cache: oneHour);
      final DataConnect other = client();
      final QueryResult<List<String>, void> first = await names(
        cached,
      ).execute();
      expect(first.source, DataSource.server);

      final String name = uniqueName('unseen');
      await createItem(other, name);

      final QueryResult<List<String>, void> second = await names(
        cached,
      ).execute();
      expect(second.source, DataSource.cache);
      expect(second.data, first.data);
      expect(second.data, isNot(contains(name)));
      expect(second.fetchTime, first.fetchTime);

      final QueryResult<List<String>, void> server = await names(
        cached,
      ).execute(fetchPolicy: FetchPolicy.serverOnly);
      expect(server.source, DataSource.server);
      expect(server.data, contains(name));
    }, skip: skip);

    test('cacheOnly: cache-miss before a fetch, the fetched result '
        'after it', () async {
      final DataConnect cached = client(cache: const CacheSettings());
      await expectLater(
        names(cached).execute(fetchPolicy: FetchPolicy.cacheOnly),
        throwsA(
          isA<DataConnectException>().having(
            (DataConnectException e) => e.errorCode,
            'errorCode',
            DataConnectExceptionCode.cacheMiss,
          ),
        ),
      );
      final QueryResult<List<String>, void> fetched = await names(
        cached,
      ).execute();
      final QueryResult<List<String>, void> only = await names(
        cached,
      ).execute(fetchPolicy: FetchPolicy.cacheOnly);
      expect(only.source, DataSource.cache);
      expect(only.data, fetched.data);
      // maxAge is zero: preferCache asks the server every time.
      expect((await names(cached).execute()).source, DataSource.server);
    }, skip: skip);

    test('a mutation of the instance makes the next preferCache ask the '
        'server', () async {
      final DataConnect cached = client(cache: oneHour);
      await names(cached).execute();
      expect((await names(cached).execute()).source, DataSource.cache);

      final String name = uniqueName('written');
      await createItem(cached, name);

      final QueryResult<List<String>, void> after = await names(
        cached,
      ).execute();
      expect(after.source, DataSource.server);
      expect(after.data, contains(name));
      expect((await names(cached).execute()).source, DataSource.cache);
    }, skip: skip);

    test('without a cache every execute asks the server and cacheOnly is '
        'cache-miss', () async {
      final DataConnect plain = client();
      expect((await names(plain).execute()).source, DataSource.server);
      expect((await names(plain).execute()).source, DataSource.server);
      await expectLater(
        names(plain).execute(fetchPolicy: FetchPolicy.cacheOnly),
        throwsA(isA<DataConnectException>()),
      );
    }, skip: skip);

    test('the first event of subscribe() is the cached result, the second '
        'the answer of the server', () async {
      final DataConnect cached = client(cache: oneHour);
      final DataConnect other = client();
      final QueryResult<List<String>, void> first = await names(
        cached,
      ).execute();
      final String name = uniqueName('pushed');
      await createItem(other, name);

      final List<QueryResult<List<String>, void>> events = await names(
        cached,
      ).subscribe().take(2).toList();
      expect(events[0].source, DataSource.cache);
      expect(events[0].data, first.data);
      expect(events[1].source, DataSource.server);
      expect(events[1].data, contains(name));
    }, skip: skip);

    test('what one user fetched is not read by the next user or after the '
        'sign-out', () async {
      // MyItems is @auth(level: USER); the emulator takes an unsigned token (emulator only).
      final _SwitchingAuth auth = _SwitchingAuth('cache-user-a');
      final DataConnect cached = client(cache: oneHour, auth: auth);
      final QueryRef<List<String>, void> mine = names(cached, 'MyItems');
      expect((await mine.execute()).source, DataSource.server);
      expect((await mine.execute()).source, DataSource.cache);

      auth.become('cache-user-b');
      await expectLater(
        mine.execute(fetchPolicy: FetchPolicy.cacheOnly),
        throwsA(isA<DataConnectException>()),
      );
      expect((await mine.execute()).source, DataSource.server);

      auth.become(null);
      await expectLater(
        mine.execute(fetchPolicy: FetchPolicy.cacheOnly),
        throwsA(isA<DataConnectException>()),
      );
      auth.become('cache-user-a');
      await expectLater(
        mine.execute(fetchPolicy: FetchPolicy.cacheOnly),
        throwsA(isA<DataConnectException>()),
        reason: 'the results of a user are deleted when the user leaves',
      );
    }, skip: skip);
  });
}
