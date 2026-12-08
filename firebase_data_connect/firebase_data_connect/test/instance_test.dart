// FirebaseDataConnect.instanceFor of this package: the FlutterFire app it takes, the
// firebase_app_dart app it runs on, its cache, and FirebaseDataConnectDart.use. dartAppFor itself
// is a copy of Storage's and is tested there (firebase_storage_dart_platform/test/app_test.dart).
@TestOn('vm')
library;

import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_data_connect/firebase_data_connect.dart';
import 'package:firebase_data_connect/firebase_data_connect_dart_setup.dart';
import 'package:flutter_test/flutter_test.dart';

const FirebaseOptions _options = FirebaseOptions(
  apiKey: 'fake-dc-override-key',
  appId: '1:1234567890:web:dcinstance',
  messagingSenderId: '1234567890',
  projectId: 'demo-dc-instance',
);

final ConnectorConfig _connector = ConnectorConfig(
  'us-central1',
  'tests',
  'service',
);

int _count = 0;

Future<FirebaseApp> _newApp([FirebaseOptions options = _options]) =>
    Firebase.initializeApp(name: 'dc-instance-${_count++}', options: options);

void main() {
  setUpAll(() async {
    FirebaseDataConnectDart.use(useDartCore: true);
    await Firebase.initializeApp(options: _options);
  });

  tearDown(FirebaseDataConnect.resetInstancesForTesting);

  test('the default app is Firebase.app()', () {
    final FirebaseDataConnect dataConnect = FirebaseDataConnect.instanceFor(
      connectorConfig: _connector,
    );
    expect(dataConnect.app.name, defaultFirebaseAppName);
    expect(
      FirebaseDataConnect.instanceFor(
        app: Firebase.app(),
        connectorConfig: _connector,
      ),
      same(dataConnect),
    );
  });

  test('one instance per app and connector', () async {
    final FirebaseApp app = await _newApp();
    final FirebaseDataConnect first = FirebaseDataConnect.instanceFor(
      app: app,
      connectorConfig: _connector,
    );
    expect(first.app.name, app.name);
    expect(first.app.options.projectId, 'demo-dc-instance');
    expect(
      FirebaseDataConnect.instanceFor(app: app, connectorConfig: _connector),
      same(first),
    );
    final FirebaseDataConnect other = FirebaseDataConnect.instanceFor(
      app: app,
      connectorConfig: ConnectorConfig('us-central1', 'other', 'service'),
    );
    expect(other, isNot(same(first)));
    expect(other.app, same(first.app));
    final FirebaseDataConnect elsewhere = FirebaseDataConnect.instanceFor(
      connectorConfig: _connector,
    );
    expect(elsewhere, isNot(same(first)));
    expect(elsewhere.app, isNot(same(first.app)));
  });

  test(
    'an app deleted and created again with the same options gets a new instance',
    () async {
      final FirebaseApp app = await _newApp();
      final FirebaseDataConnect before = FirebaseDataConnect.instanceFor(
        app: app,
        connectorConfig: _connector,
      );
      final dart_app.FirebaseApp dartBefore = before.app;
      await app.delete();
      expect(
        dart_app.Firebase.apps.any(
          (dart_app.FirebaseApp a) => identical(a, dartBefore),
        ),
        isFalse,
      );
      expect(
        () => FirebaseDataConnect.instanceFor(
          app: app,
          connectorConfig: _connector,
        ),
        throwsA(
          isA<FirebaseException>().having(
            (FirebaseException e) => e.code,
            'code',
            'no-app',
          ),
        ),
      );
      final FirebaseApp again = await Firebase.initializeApp(
        name: app.name,
        options: _options,
      );
      final FirebaseDataConnect after = FirebaseDataConnect.instanceFor(
        app: again,
        connectorConfig: _connector,
      );
      expect(after, isNot(same(before)));
      expect(after.app, isNot(same(dartBefore)));
      expect(after.app.name, app.name);
    },
  );

  test(
    'a connector part that is not a host label is an ArgumentError',
    () async {
      final FirebaseApp app = await _newApp();
      expect(
        () => FirebaseDataConnect.instanceFor(
          app: app,
          connectorConfig: ConnectorConfig('us-central1', 'Not Valid', 's'),
        ),
        throwsArgumentError,
      );
    },
  );

  test('use() after the first instance is a StateError', () {
    FirebaseDataConnect.instanceFor(connectorConfig: _connector);
    expect(FirebaseDataConnectDart.use, throwsStateError);
  });

  test(
    'sdkType and cacheSettings are accepted as FlutterFire takes them',
    () async {
      final FirebaseApp app = await _newApp();
      final FirebaseDataConnect dataConnect = FirebaseDataConnect.instanceFor(
        app: app,
        connectorConfig: _connector,
        sdkType: CallerSDKType.generated,
        cacheSettings: CacheSettings(),
      );
      expect(dataConnect.connectorConfig, same(_connector));
    },
  );
}
