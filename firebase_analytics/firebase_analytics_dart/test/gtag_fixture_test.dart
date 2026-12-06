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

/// The parameters the encoder sends for [request]: the query as the server decodes it, and the lines, less
/// `ep.origin=firebase`. That one is what the Firebase JavaScript SDK adds to gtag.js
/// (test/fixtures/gtag_firebase_capture.json); this capture is of gtag.js alone.
({Map<String, String> query, List<Map<String, String>> lines}) _sent(
  GtagEncoder encoder,
  OutgoingRequest request,
) {
  Map<String, String> withoutOrigin(Map<String, String> parameters) =>
      <String, String>{...parameters}..removeWhere(
        (String k, String v) => k == 'ep.origin' && v == 'firebase',
      );
  final Uri url = encoder.url('region1.google-analytics.com', request);
  final String body = utf8.decode(request.body);
  return (
    query: withoutOrigin(url.queryParameters),
    lines: body.isEmpty
        ? <Map<String, String>>[]
        : <Map<String, String>>[
            for (final String line in body.split('\r\n'))
              withoutOrigin(Uri.splitQueryString(line)),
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

  // Whether the session was engaged at each event of the capture, request by request, by the client's own
  // rule (SessionEngagement) over the capture's events and their `_et`, in the order gtag.js sent them. The
  // `user_engagement` gtag.js added counts too: its `_et` is engagement of the session.
  final List<List<bool>> engagedByRule = <List<bool>>[];
  SessionEngagement? session;
  for (final _Captured request in captured) {
    final List<bool> engaged = <bool>[];
    for (final Map<String, String> e
        in request.lines.isEmpty
            ? <Map<String, String>>[request.query]
            : request.lines) {
      final Map<String, String> parameters = <String, String>{
        ...request.query,
        ...e,
      };
      final int et = int.tryParse(parameters['_et'] ?? '') ?? 0;
      // As the client does: a new session counts nothing spent before it (the first page view has no _et).
      session = parameters['_ss'] == '1' || session == null
          ? const SessionEngagement().after(parameters['en']!, 0)
          : session.after(parameters['en']!, et);
      engaged.add(session.engaged);
    }
    engagedByRule.add(engaged);
  }

  QueuedEvent event(
    String name, {
    Map<String, Object> parameters = const <String, Object>{},
    EventContext context = const EventContext(),
    bool start = false,
    required bool engaged,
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

  test('the client\'s engaged-session rule gives the seg of every request of '
      'the capture', () {
    for (int i = 0; i < captured.length; i++) {
      // Every event of a request shares its seg: the rule must not change within one.
      for (final bool engaged in engagedByRule[i]) {
        expect(
          engaged ? '1' : '0',
          captured[i].query['seg'],
          reason: 'request ${i + 1}',
        );
      }
    }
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
        event('page_view', start: true, engaged: engagedByRule[0][0]),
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
          engaged: engagedByRule[1][0],
        ),
        for (int i = 0; i < 5; i++)
          event(
            'capture_batch',
            parameters: <String, Object>{'capture_index': i},
            engaged: engagedByRule[1][i + 1],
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
          engaged: engagedByRule[2][0],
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
            engaged: engagedByRule[index][0],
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
          engaged: engagedByRule[6][0],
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
          engaged: engagedByRule[7][0],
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
          engaged: engagedByRule[7][1],
        ),
      ]).single;
      expect(request.contentType, captured[7].contentType);
      final sent = _sent(encoder, request);
      _expectSame(sent.query, captured[7].query);
      String strip(String line) => line
          .replaceAll('&_ee=1', '')
          .replaceAll('&ep.origin=firebase', '')
          .replaceAll(RegExp(r'&_et=\d+'), '');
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
        // The reload reset the page's consent to its defaults; the session goes on.
        session: SessionFacts(number: 1, engaged: engagedByRule[8][0]),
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

  // test/fixtures/gtag_firebase_capture.json: what the Firebase JavaScript SDK adds to gtag.js for a user in a
  // Remote Config experiment. The encoder sends the same Firebase parameters: `_fid` just before `cid`,
  // `ep.origin=firebase` on every event, and the experiment as the user property `up.firebase_exp_<n>`.
  final Map<String, Object?> firebaseFixture =
      jsonDecode(
            File('test/fixtures/gtag_firebase_capture.json').readAsStringSync(),
          )
          as Map<String, Object?>;
  for (final MapEntry<String, Object?> version
      in (firebaseFixture['captures']! as Map<String, Object?>).entries) {
    test('the Firebase JavaScript SDK ${version.key}: _fid, ep.origin and '
        'the experiment property', () {
      final List<_Captured> requests = <_Captured>[
        for (final Object? r
            in (version.value! as Map<String, Object?>)['requests']! as List)
          _Captured(r! as Map<String, Object?>),
      ];
      final _Captured experiment = requests.firstWhere(
        (_Captured r) => r.lines.isNotEmpty,
      );
      final String fid = experiment.query['_fid']!;
      final List<String> capturedKeys = experiment.query.keys.toList();
      expect(capturedKeys.indexOf('_fid') + 1, capturedKeys.indexOf('cid'));
      expect(experiment.lines.map((Map<String, String> l) => l['en']), <String>[
        'set_firebase_experiment_state',
        'linux_abt_variant',
        'linux_abt_goal',
      ]);

      final GtagEncoder encoder = GtagEncoder(
        measurementId: experiment.query['tid']!,
        random: Random(1),
      );
      const EventContext context = EventContext(
        userProperties: <String, String>{'firebase_exp_42': '1'},
      );
      final OutgoingRequest request = encoder.encode(clientId, <QueuedEvent>[
        for (final Map<String, String> line in experiment.lines)
          QueuedEvent(
            name: line['en']!,
            parameters: <String, Object>{
              for (final MapEntry<String, String> e in line.entries)
                if (e.key.startsWith('ep.') && e.key != 'ep.origin')
                  e.key.substring(3): e.value,
              'session_id': sessionId,
            },
            timestampMicros: sessionId * 1000000,
            context: context,
            session: const SessionFacts(number: 1, engaged: false),
          ),
      ]).single;
      final Uri url = encoder.url(
        'region1.google-analytics.com',
        request,
        firebaseInstallationId: fid,
      );
      final List<String> sentKeys = url.queryParameters.keys.toList();
      expect(url.queryParameters['_fid'], fid);
      expect(sentKeys.indexOf('_fid') + 1, sentKeys.indexOf('cid'));
      final List<Map<String, String>> lines = <Map<String, String>>[
        for (final String line in utf8.decode(request.body).split('\r\n'))
          Uri.splitQueryString(line),
      ];
      for (int i = 0; i < lines.length; i++) {
        expect(lines[i]['en'], experiment.lines[i]['en']);
        expect(lines[i]['ep.origin'], experiment.lines[i]['ep.origin']);
        for (final String key in experiment.lines[i].keys.where(
          (String k) => k.startsWith('ep.') || k.startsWith('up.'),
        )) {
          expect(lines[i][key], experiment.lines[i][key], reason: key);
        }
      }
      expect(experiment.lines.first['up.firebase_exp_42'], '1');
    });
  }
}
