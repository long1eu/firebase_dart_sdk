// The A/B testing hand-off through the official firebase_remote_config API:
// the connector that `use(analyticsFor: ...)` gives each app receives the
// experiments of the template an activate makes active.

@TestOn('vm')
library;

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_remote_config/firebase_remote_config.dart';
import 'package:firebase_remote_config_dart_platform/firebase_remote_config_dart_platform.dart';
import 'package:firebase_remote_config_dart_platform/src/firebase_remote_config_platform.dart'
    show DartFirebaseRemoteConfig, DartRemoteConfigConfig;
import 'package:flutter_test/flutter_test.dart';

import 'harness.dart';

/// Records what Remote Config hands it.
class RecordingConnector implements RemoteConfigAnalytics {
  RecordingConnector(this.app);

  final FirebaseApp app;

  /// Every call, in order: the properties map, or the event name.
  final List<Object> calls = <Object>[];

  @override
  Future<void> setUserProperties(Map<String, String?> properties) async {
    calls.add(Map<String, String?>.of(properties));
  }

  @override
  Future<void> logEvent(String name) async {
    calls.add(name);
  }
}

/// The connector of each app, by app name.
final Map<String, RecordingConnector> connectors =
    <String, RecordingConnector>{};

RecordingConnector connectorFor(FirebaseApp app) =>
    connectors.putIfAbsent(app.name, () => RecordingConnector(app));

void main() {
  setUpAll(() {
    FirebaseRemoteConfigDart.use(
      store: store,
      httpClient: backend.client,
      languageCode: languageCode,
      useDartCore: true,
      analyticsFor: connectorFor,
    );
  });
  setUp(() {
    backend.reset();
    freshStore();
    store.failure = null;
    connectors.clear();
  });

  test('an activate that returns true hands the experiments to the '
      'connector of the app', () async {
    final FirebaseApp app = await newApp();
    final FirebaseRemoteConfig remoteConfig = FirebaseRemoteConfig.instanceFor(
      app: app,
    );
    backend
      ..entries = <String, String>{'abt_flag': 'variant_a'}
      ..experiments = <Map<String, Object?>>[
        <String, Object?>{'experimentId': '_exp_1', 'variantId': '1'},
        <String, Object?>{'experimentId': '_exp_2', 'variantId': '0'},
      ];

    await remoteConfig.fetch();
    expect(connectors[app.name]?.calls ?? const <Object>[], isEmpty);

    expect(await remoteConfig.activate(), isTrue);
    expect(remoteConfig.getString('abt_flag'), 'variant_a');
    final RecordingConnector connector = connectors[app.name]!;
    expect(connector.app.name, app.name);
    expect(connector.calls, <Object>[
      <String, String?>{'firebase_exp_1': '1', 'firebase_exp_2': '0'},
      'set_firebase_experiment_state',
    ]);
    await app.delete();
  });

  test('each app gets its own connector', () async {
    final FirebaseApp first = await newApp();
    final FirebaseApp second = await newApp();
    backend.experiments = <Map<String, Object?>>[
      <String, Object?>{'experimentId': '_exp_7', 'variantId': '2'},
    ];

    expect(
      await FirebaseRemoteConfig.instanceFor(app: first).fetchAndActivate(),
      isTrue,
    );
    expect(connectors.keys, <String>[first.name]);
    expect(
      await FirebaseRemoteConfig.instanceFor(app: second).fetchAndActivate(),
      isTrue,
    );
    expect(connectors[second.name]!.calls, <Object>[
      <String, String?>{'firebase_exp_7': '2'},
      'set_firebase_experiment_state',
    ]);
    expect(connectors[first.name]!.calls, hasLength(2));
    await first.delete();
    await second.delete();
  });

  test('without a connector an activate hands nothing over', () async {
    final DartRemoteConfigConfig saved = DartFirebaseRemoteConfig.config;
    // What use() without analyticsFor stores; it is read when the app's
    // clients are created.
    DartFirebaseRemoteConfig.config = DartRemoteConfigConfig(
      store: store,
      httpClient: backend.client,
      languageCode: languageCode,
    );
    addTearDown(() => DartFirebaseRemoteConfig.config = saved);
    final FirebaseApp app = await newApp();
    backend.experiments = <Map<String, Object?>>[
      <String, Object?>{'experimentId': '_exp_1', 'variantId': '1'},
    ];

    expect(
      await FirebaseRemoteConfig.instanceFor(app: app).fetchAndActivate(),
      isTrue,
    );
    expect(connectors, isEmpty);
    await app.delete();
  });

  test('installationIdFor answers the FID the fetches send as '
      'app_instance_id', () async {
    final FirebaseApp app = await newApp();
    final String fid = await FirebaseRemoteConfigDart.installationIdFor(app);
    expect(fid, matches(RegExp(r'^[A-Za-z0-9_-]{22}$')));
    await FirebaseRemoteConfig.instanceFor(app: app).fetchAndActivate();
    expect(backend.fetches.single.json['app_instance_id'], fid);
    expect(await FirebaseRemoteConfigDart.installationIdFor(app), fid);
    await app.delete();
  });
}
