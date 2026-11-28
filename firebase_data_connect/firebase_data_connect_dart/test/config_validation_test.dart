// What the DataConnect constructor refuses before anything is sent (spec 5.12 item 4, 5.6 rule 6):
// the three parts of the ConnectorConfig as host labels, the project id of the app, and the app
// id and API key as header values. Every error names the option and never repeats its value.
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:test/test.dart';

const String _marker = 'Marker_Value_X';

const ConnectorConfig _valid = ConnectorConfig(
  location: 'us-central1',
  serviceId: 'test-service',
  connector: 'test-connector',
);

int _appCount = 0;

final List<FirebaseApp> _apps = <FirebaseApp>[];

FirebaseApp _app({
  String? projectId = 'demo-test',
  String appId = '1:1234567890:web:configvalidation',
  String apiKey = 'fake-api-key',
}) {
  final FirebaseApp app = FirebaseApp.withOptions(
    FirebaseOptions(apiKey: apiKey, appId: appId, projectId: projectId),
    name: 'config-validation-${_appCount++}',
  );
  _apps.add(app);
  return app;
}

/// The instance for [app] and [connector], closed when the test ends.
DataConnect _client(FirebaseApp app, [ConnectorConfig connector = _valid]) {
  final DataConnect client = DataConnect(app, connector: connector);
  addTearDown(client.close);
  return client;
}

ConnectorConfig _with({
  String? location,
  String? serviceId,
  String? connector,
}) => ConnectorConfig(
  location: location ?? _valid.location,
  serviceId: serviceId ?? _valid.serviceId,
  connector: connector ?? _valid.connector,
);

/// Matches a call that throws an [ArgumentError] whose message holds [option] and not [_marker].
Matcher _refusing(String option) => throwsA(
  isA<ArgumentError>().having(
    (ArgumentError e) => e.toString(),
    'toString()',
    allOf(contains(option), isNot(contains(_marker))),
  ),
);

void main() {
  tearDown(() async {
    for (final FirebaseApp app in _apps) {
      await app.delete();
    }
    _apps.clear();
  });

  group('ConnectorConfig labels', () {
    final Map<String, ConnectorConfig Function(String)> parts =
        <String, ConnectorConfig Function(String)>{
          'location': (String value) => _with(location: value),
          'serviceId': (String value) => _with(serviceId: value),
          'connector': (String value) => _with(connector: value),
        };
    final List<String> accepted = <String>[
      'a',
      '0',
      'a-b',
      'us-central1',
      'a' * 63,
      'a${'-' * 61}b',
    ];
    final List<String> refused = <String>[
      '',
      'a' * 64,
      '-a',
      'a-',
      '-',
      'A',
      'aB',
      'a_b',
      'a.b',
      'a b',
      'a/b',
      ' a',
      'a\n',
      'é',
    ];
    parts.forEach((String part, ConnectorConfig Function(String) build) {
      group(part, () {
        for (final String value in accepted) {
          test('accepts ${value.length} characters: "${_shorten(value)}"', () {
            expect(() => _client(_app(), build(value)), returnsNormally);
          });
        }
        for (final String value in refused) {
          test('refuses "${_shorten(value)}" (${value.length} characters)', () {
            expect(
              () => DataConnect(_app(), connector: build(value)),
              _refusing('ConnectorConfig.$part'),
            );
          });
        }
        test('names the part and never repeats the value', () {
          expect(
            () => DataConnect(_app(), connector: build(_marker)),
            _refusing('ConnectorConfig.$part'),
          );
        });
      });
    });

    test('a refused connector reports the first bad part by its own name', () {
      expect(
        () => DataConnect(
          _app(),
          connector: _with(location: 'Bad', serviceId: 'Bad', connector: 'Bad'),
        ),
        _refusing('ConnectorConfig.location'),
      );
      expect(
        () => DataConnect(
          _app(),
          connector: _with(serviceId: 'Bad', connector: 'Bad'),
        ),
        _refusing('ConnectorConfig.serviceId'),
      );
    });
  });

  group('projectId', () {
    for (final String accepted in <String>[
      'my-project',
      'demo-test',
      'my.project',
      'p',
    ]) {
      test('accepts "$accepted"', () {
        expect(() => _client(_app(projectId: accepted)), returnsNormally);
      });
    }

    final Map<String, String?> refused = <String, String?>{
      'null': null,
      'empty': '',
      'with a slash': 'a/${_marker}b',
      'a slash alone': '/',
      'with a line feed': 'a\n$_marker',
      'with a NUL': 'a\u0000$_marker',
      'with DEL': 'a\u007f$_marker',
      'non-ASCII': 'é$_marker',
      'a dot': '.',
      'two dots': '..',
    };
    refused.forEach((String label, String? projectId) {
      test('refuses $label', () {
        expect(
          () => DataConnect(_app(projectId: projectId), connector: _valid),
          _refusing('projectId'),
        );
      });
    });
  });

  group('appId', () {
    final Map<String, String> refused = <String, String>{
      'with a line feed': '1:1:web:a\n$_marker',
      'with a carriage return': '1:1:web:a\r$_marker',
      'with a leading space': ' 1:1:web:$_marker',
      'with a trailing space': '1:1:web:$_marker ',
      'non-ASCII': '1:1:web:é$_marker',
    };
    refused.forEach((String label, String appId) {
      test('refuses an app id $label', () {
        expect(
          () => DataConnect(_app(appId: appId), connector: _valid),
          _refusing('appId'),
        );
      });
    });

    test('accepts the usual form', () {
      expect(
        () => _client(_app(appId: '1:123456789012:web:0123456789abcdef')),
        returnsNormally,
      );
    });
  });

  group('apiKey', () {
    final Map<String, String> refused = <String, String>{
      'with a line feed': 'key\n$_marker',
      'with a leading space': ' $_marker',
      'with a trailing space': '$_marker ',
      'non-ASCII': 'ké$_marker',
    };
    refused.forEach((String label, String apiKey) {
      test('refuses an API key $label', () {
        expect(
          () => DataConnect(_app(apiKey: apiKey), connector: _valid),
          _refusing('apiKey'),
        );
      });
    });

    test('an empty API key is not an error of the constructor', () {
      expect(() => _client(_app(apiKey: '')), returnsNormally);
    });
  });
}

String _shorten(String value) => value.length > 12
    ? '${value.substring(0, 6)}...'
    : value.replaceAll('\n', r'\n');
