// The encoder against every request of test/fixtures/gtag_capture.json (docs/analytics_gtag.md, section 3):
// each scenario of the capture is encoded, and what the encoder sends must be what gtag.js sent, less what
// the encoder leaves out on purpose. The file is read from disk, so this runs on the VM; gtag_test.dart
// checks the same strings on every platform.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:firebase_analytics_dart/firebase_analytics_dart.dart';
import 'package:firebase_analytics_dart/src/gtag_encoder.dart';
import 'package:firebase_analytics_dart/src/state.dart';
import 'package:firebase_analytics_dart/src/transport.dart'
    show OutgoingRequest;
import 'package:test/test.dart';

/// What gtag.js sends that the encoder does not: browser state, its build, its counters, the EEA flags
/// `dma` and `_eu`, the consent update marks `gcu` and `gcut`, and `_ee` (docs/analytics_gtag.md, section 5).
const Set<String> _notSent = <String>{
  'gtm',
  'tag_exp',
  'rcb',
  'frm',
  'tfd',
  'ngs',
  'pscdl',
  'dl',
  'dt',
  'dr',
  'uaa',
  'uab',
  'uafvl',
  'uam',
  'uamb',
  'uap',
  'uapv',
  'uaw',
  'dma',
  '_eu',
  'gcu',
  'gcut',
  '_ee',
};

/// Values that are times, counters of the page or random: compared by presence only.
const Set<String> _anyValue = <String>{'_p', '_s', '_et'};

class _Captured {
  _Captured(Map<String, Object?> json)
    : contentType = json['contentType'] as String?,
      query = (json['query']! as Map<String, Object?>).cast<String, String>(),
      lines = <Map<String, String>>[
        for (final Object? line in json['body']! as List)
          Uri.splitQueryString(line! as String),
      ],
      rawLines = (json['body']! as List).cast<String>();

  final String? contentType;
  final Map<String, String> query;
  final List<Map<String, String>> lines;
  final List<String> rawLines;
}

/// The parameters the encoder sends for [request]: the query as the server decodes it, and the lines.
({Map<String, String> query, List<Map<String, String>> lines}) _sent(
  GtagEncoder encoder,
  OutgoingRequest request,
) {
  final Uri url = encoder.url('region1.google-analytics.com', request);
  final String body = utf8.decode(request.body);
  return (
    query: url.queryParameters,
    lines: body.isEmpty
        ? <Map<String, String>>[]
        : <Map<String, String>>[
            for (final String line in body.split('\r\n'))
              Uri.splitQueryString(line),
          ],
  );
}

/// [captured] less what the encoder leaves out, with `upn.` read as `up.`: the client's user properties
/// are strings.
Map<String, String> _expected(
  Map<String, String> captured, {
  Set<String> ignore = const <String>{},
}) => <String, String>{
  for (final MapEntry<String, String> e in captured.entries)
    if (!_notSent.contains(e.key) && !ignore.contains(e.key))
      e.key.startsWith('upn.') ? 'up.${e.key.substring(4)}' : e.key: e.value,
};

void _expectSame(
  Map<String, String> sent,
  Map<String, String> captured, {
  Set<String> ignore = const <String>{},
  String? reason,
}) {
  final Map<String, String> expected = _expected(captured, ignore: ignore);
  expect(
    sent.keys.where((String k) => !ignore.contains(k)).toSet(),
    expected.keys.toSet(),
    reason: reason,
  );
  for (final MapEntry<String, String> e in expected.entries) {
    if (!_anyValue.contains(e.key)) {
      expect(sent[e.key], e.value, reason: '${reason ?? ''} ${e.key}');
    }
  }
}

void main() {
  final Map<String, Object?> fixture =
      jsonDecode(File('test/fixtures/gtag_capture.json').readAsStringSync())
          as Map<String, Object?>;
  final List<_Captured> captured = <_Captured>[
    for (final Object? r in fixture['requests']! as List)
      _Captured(r! as Map<String, Object?>),
  ];
  const String clientId = '1000000001.1700000000';
  const int sessionId = 1700000000;
  const AnalyticsDevice device = AnalyticsDevice(
    language: 'en-US',
    screenResolution: '2560x1440',
  );
  const Map<String, String> user = <String, String>{
    'capture_plan': 'pro',
    'capture_level': '3',
  };

  // After step 4 of the capture: ad_user_data and ad_personalization granted again.
  const Map<String, String> granted = <String, String>{
    'ad_user_data': 'GRANTED',
    'ad_personalization': 'GRANTED',
  };

  QueuedEvent event(
    String name, {
    Map<String, Object> parameters = const <String, Object>{},
    EventContext context = const EventContext(),
    bool start = false,
    bool engaged = true,
  }) => QueuedEvent(
    name: name,
    parameters: <String, Object>{
      ...parameters,
      'session_id': sessionId,
      'engagement_time_msec': 1,
    },
    timestampMicros: sessionId * 1000000,
    context: context,
    session: SessionFacts(
      number: 1,
      sessionStart: start,
      firstVisit: start,
      engaged: engaged,
    ),
  );

  test('the fixture holds the nine requests of the capture', () {
    expect(captured, hasLength(9));
  });

  group('each request of the capture', () {
    late GtagEncoder encoder;

    setUp(() {
      encoder = GtagEncoder(
        measurementId: 'G-TEST000000',
        device: device,
        random: Random(1),
      );
    });

    test('1: the first page view of a new client', () {
      final OutgoingRequest request = encoder.encode(clientId, <QueuedEvent>[
        event('page_view', start: true, engaged: false),
      ]).single;
      expect(request.contentType, captured[0].contentType);
      final sent = _sent(encoder, request);
      expect(sent.lines, isEmpty);
      // gtag.js sent no _et on the first event of the page; the client always counts at least 1 ms.
      _expectSame(sent.query, captured[0].query, ignore: <String>{'_et'});
      expect(sent.query['_s'], '1');
    });

    test('2: six events in one body', () {
      final OutgoingRequest request = encoder.encode(clientId, <QueuedEvent>[
        // The session is not engaged yet: about 8.4 s of engagement and one page view.
        event(
          'capture_event',
          parameters: <String, Object>{
            'capture_text': 'hello',
            'capture_number': 42,
          },
          engaged: false,
        ),
        for (int i = 0; i < 5; i++)
          event(
            'capture_batch',
            parameters: <String, Object>{'capture_index': i},
            engaged: false,
          ),
      ]).single;
      expect(request.contentType, captured[1].contentType);
      final sent = _sent(encoder, request);
      _expectSame(sent.query, captured[1].query);
      expect(sent.lines, hasLength(captured[1].lines.length));
      for (int i = 0; i < sent.lines.length; i++) {
        // The capture's fifth line has no _et.
        _expectSame(
          sent.lines[i],
          captured[1].lines[i],
          ignore: <String>{'_et'},
          reason: 'line $i',
        );
      }
    });

    test('3: the user id and user properties', () {
      final OutgoingRequest request = encoder.encode(clientId, <QueuedEvent>[
        event(
          'capture_after_user',
          context: const EventContext(
            userId: 'capture-user-1',
            userProperties: user,
          ),
        ),
      ]).single;
      _expectSame(_sent(encoder, request).query, captured[2].query);
    });

    test('4 and 6: consent denied, then granted again', () {
      for (final (int index, String name, String status)
          in <(int, String, String)>[
            (3, 'capture_after_deny', 'DENIED'),
            (5, 'capture_after_grant', 'GRANTED'),
          ]) {
        final OutgoingRequest request = encoder.encode(clientId, <QueuedEvent>[
          event(
            name,
            context: EventContext(
              userId: 'capture-user-1',
              consent: <String, String>{
                'ad_user_data': status,
                'ad_personalization': status,
              },
            ),
          ),
        ]).single;
        _expectSame(
          _sent(encoder, request).query,
          captured[index].query,
          reason: name,
        );
      }
    });

    test('5: the user_engagement gtag.js added is not something the client '
        'sends', () {
      expect(captured[4].query['en'], 'user_engagement');
    });

    test('7: the purchase', () {
      final OutgoingRequest request = encoder.encode(clientId, <QueuedEvent>[
        event(
          'purchase',
          context: const EventContext(
            userId: 'capture-user-1',
            consent: granted,
          ),
          parameters: <String, Object>{
            'currency': 'EUR',
            'items': <Map<String, Object>>[
              <String, Object>{
                'item_id': 'sku-1',
                'item_name': 'First',
                'price': 10,
                'quantity': 1,
              },
              <String, Object>{
                'item_id': 'sku-2',
                'item_name': 'Second',
                'price': 20,
                'quantity': 1,
                'capture_custom': 'x',
              },
            ],
            'transaction_id': 'capture-t1',
            'value': 30,
          },
        ),
      ]).single;
      _expectSame(_sent(encoder, request).query, captured[6].query);
    });

    test('8: debug mode, a long value and UTF-8, byte for byte', () {
      final OutgoingRequest request = encoder.encode(clientId, <QueuedEvent>[
        event(
          'capture_debug',
          context: const EventContext(
            userId: 'capture-user-1',
            consent: granted,
          ),
          parameters: <String, Object>{'debug_mode': true},
        ),
        event(
          'capture_long',
          context: const EventContext(
            userId: 'capture-user-1',
            consent: granted,
          ),
          parameters: <String, Object>{
            'capture_long': 'a' * 150,
            'capture_text': 'ăîșț € 日本',
          },
        ),
      ]).single;
      expect(request.contentType, captured[7].contentType);
      final sent = _sent(encoder, request);
      _expectSame(sent.query, captured[7].query);
      String strip(String line) =>
          line.replaceAll('&_ee=1', '').replaceAll(RegExp(r'&_et=\d+'), '');
      expect(
        utf8.decode(request.body).split('\r\n').map(strip),
        captured[7].rawLines.map(strip),
      );
    });

    test('9: a page view after a reload', () {
      final GtagEncoder reloaded = GtagEncoder(
        measurementId: 'G-TEST000000',
        device: device,
        random: Random(2),
      );
      final QueuedEvent pageView = QueuedEvent(
        name: 'page_view',
        parameters: const <String, Object>{'session_id': sessionId},
        timestampMicros: sessionId * 1000000,
        context: const EventContext(),
        // The session was engaged before the reload, and the reload reset the page's consent to its
        // defaults.
        session: const SessionFacts(number: 1, engaged: true),
      );
      final OutgoingRequest request = reloaded.encode(clientId, <QueuedEvent>[
        pageView,
      ]).single;
      final sent = _sent(reloaded, request);
      _expectSame(sent.query, captured[8].query);
      expect(sent.query['_s'], '1');
      expect(sent.query['_p'], isNot(encoder.pageLoadId));
    });
  });
}
