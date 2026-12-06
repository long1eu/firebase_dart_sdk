// The host of emulator settings as a real browser reads it from the request URL: the host and the port that
// `Settings` accepted without TLS are the ones the browser would connect to (no decoding of `%`, no other
// spelling of a number, no IDNA mapping). No emulator is needed: the HTTP client only records.
//
//   dart test -p chrome test/browser/web_emulator_host_url_test.dart

@TestOn('browser')
library;

import 'dart:async';

import 'package:cloud_firestore_dart/lite.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/database_info.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/lite/firestore.dart'
    show liteTransportOverride;
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/channel_options_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/web/rest_transport.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import '../unit/firebase/firestore/remote/web/fake_http_client.dart';

/// The host and the port given, and the `hostname` the browser must read.
const List<(String, int, String)> _accepted = <(String, int, String)>[
  ('127.0.0.1', 8080, '127.0.0.1'),
  ('localhost', 8080, 'localhost'),
  ('LOCALHOST', 8080, 'localhost'),
  ('Example.TEST', 8080, 'example.test'),
  ('::1', 8080, '[::1]'),
  ('[::1]', 8080, '[::1]'),
  ('0:0:0:0:0:0:0:1', 8080, '[::1]'),
  ('fe80::1', 8080, '[fe80::1]'),
  ('::ffff:127.0.0.1', 8080, '[::ffff:7f00:1]'),
  ('10.0.2.2', 8080, '10.0.2.2'),
  ('my-mac.local', 8080, 'my-mac.local'),
  ('notgoogleapis.com', 8080, 'notgoogleapis.com'),
  ('firestore.xn--googleapis-.com', 443, 'firestore.xn--googleapis-.com'),
];

/// Hosts a browser would read as another host; `Settings` refuses each without TLS.
const List<(String, int)> _refused = <(String, int)>[
  ('firestore%2egoogleapis%2ecom', 443),
  ('%66irestore.googleapis.com', 443),
  ('nam5-firestore.googleapis.com.', 443),
  ('ｇoogleapis.com', 443),
  ('googleapis。com', 443),
  ('google­apis.com', 443),
  ('127.1', 8080),
  ('2130706433', 8080),
  ('0x7f.1', 8080),
  ('firestore_emulator', 8080),
  ('fe80::1%25en0', 8080),
];

void main() {
  int apps = 0;
  FirebaseApp newApp() {
    final FirebaseApp app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: 'key',
        appId: '1:1234567890:web:0123456789abcdef',
        projectId: 'emulator-host-url',
      ),
      dependencies: null,
      name: 'emulator-host-url-${apps++}',
    );
    addTearDown(app.delete);
    return app;
  }

  tearDown(() => liteTransportOverride = null);

  test('the browser reads the host and the port of the settings from the '
      'request URL', () async {
    final FakeHttpClient http = FakeHttpClient();
    liteTransportOverride =
        (DatabaseInfo info, ChannelOptionsProvider options) =>
            RestTransport(http, info, options);
    for (final (String host, int port, String hostname) in _accepted) {
      final FirebaseFirestore db = FirebaseFirestore.instanceFor(
        app: newApp(),
        settings: Settings().withEmulator(host, port),
      );
      unawaited(db.doc('c/d').get().then((_) {}, onError: (Object _) {}));
      final FakeRequest request = await http.next();
      final web.URL url = web.URL(request.url.toString());
      expect(url.protocol, 'http:', reason: host);
      expect(url.hostname, hostname, reason: host);
      expect(url.port, '$port', reason: host);
      expect(url.username, isEmpty, reason: host);
      expect(url.password, isEmpty, reason: host);
      request.fail(StateError('no server'));
      await db.terminate();
    }
  });

  test('a host the browser would read as another one is refused', () {
    for (final (String host, int port) in _refused) {
      expect(
        () => Settings().withEmulator(host, port),
        throwsArgumentError,
        reason: host,
      );
      expect(
        () => Settings(host: host, port: port, sslEnabled: false),
        throwsArgumentError,
        reason: host,
      );
    }
  });
}
