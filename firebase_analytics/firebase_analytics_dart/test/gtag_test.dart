// The gtag transport: the encoder against the capture of docs/analytics_gtag.md (section 3), and the client
// sending over it. The expected strings below are taken from test/fixtures/gtag_capture.json, which
// gtag_fixture_test.dart reads on the VM; the browser cannot read the file.
import 'dart:async';
import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_analytics_dart/firebase_analytics_dart.dart';
import 'package:firebase_analytics_dart/src/gtag_encoder.dart';
import 'package:firebase_analytics_dart/src/state.dart';
import 'package:firebase_analytics_dart/src/transport.dart'
    show OutgoingRequest;
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

int _appCount = 0;

const String _measurementId = 'G-TEST000000';
const String _clientId = '1000000001.1700000000';

FirebaseApp _newApp() => FirebaseApp.withOptions(
  const FirebaseOptions(
    apiKey: 'key',
    appId: '1:123:dart:abc',
    projectId: 'demo-test',
  ),
  name: 'analytics-gtag-${_appCount++}',
);

final DateTime _start = DateTime.utc(2026, 3, 1, 12);
final int _startSeconds = _start.millisecondsSinceEpoch ~/ 1000;

QueuedEvent _event(
  String name, {
  Map<String, Object> parameters = const <String, Object>{},
  EventContext context = const EventContext(),
  SessionFacts session = const SessionFacts(number: 1),
  int sessionId = 1700000000,
  int engagement = 1,
}) => QueuedEvent(
  name: name,
  parameters: <String, Object>{
    ...parameters,
    'session_id': sessionId,
    'engagement_time_msec': engagement,
  },
  timestampMicros: 1700000000000000,
  context: context,
  session: session,
);

GtagEncoder _encoder({AnalyticsDevice? device, int seed = 1}) => GtagEncoder(
  measurementId: _measurementId,
  device: device,
  random: Random(seed),
);

/// The lines of a body, as sent.
List<String> _lines(OutgoingRequest request) =>
    String.fromCharCodes(request.body).split('\r\n');

/// A line without `_et`, whose value is a time.
String _withoutEt(String line) => line.replaceAll(RegExp(r'&_et=\d+'), '');

/// One request the mock client received.
class _Sent {
  _Sent(this.request, this.status);

  final http.Request request;
  final int? status;

  Map<String, String> get query => request.url.queryParameters;

  List<Map<String, String>> get lines => request.body.isEmpty
      ? <Map<String, String>>[]
      : <Map<String, String>>[
          for (final String line in request.body.split('\r\n'))
            Uri.splitQueryString(line),
        ];

  /// The parameters of each event: the query for one event, the lines for several.
  List<Map<String, String>> get events =>
      lines.isEmpty ? <Map<String, String>>[query] : lines;

  List<String> get names => <String>[
    for (final Map<String, String> e in events) e['en']!,
  ];
}

class _Env {
  _Env(this.fa, this.app);

  final FakeAsync fa;
  final FirebaseApp app;
  final List<_Sent> sent = <_Sent>[];
  final List<AnalyticsWarning> warnings = <AnalyticsWarning>[];
  int? status = 204;

  late final MockClient client = MockClient((http.Request request) async {
    final int? answer = status;
    sent.add(_Sent(request, answer));
    if (answer == null) {
      throw http.ClientException('network down');
    }
    return http.Response('', answer);
  });

  DateTime now() => _start.add(fa.elapsed);

  List<_Sent> get delivered => <_Sent>[
    for (final _Sent s in sent)
      if (s.status != null && s.status! >= 200 && s.status! < 300) s,
  ];

  FirebaseAnalytics create({
    AnalyticsStore? store,
    AnalyticsRegion region = AnalyticsRegion.global,
    AnalyticsDevice? device,
    int seed = 7,
    Future<String?> Function()? firebaseInstallationId,
  }) => FirebaseAnalytics.test(
    app,
    transport: AnalyticsTransport.gtag(
      measurementId: _measurementId,
      region: region,
      firebaseInstallationId: firebaseInstallationId,
    ),
    store: store ?? AnalyticsStore.memory(),
    device: device,
    onWarning: warnings.add,
    httpClient: client,
    clock: now,
    random: Random(seed),
  );

  T wait<T>(Future<T> future) {
    bool done = false;
    late T value;
    Object? error;
    StackTrace? stack;
    future.then(
      (T v) {
        value = v;
        done = true;
      },
      onError: (Object e, StackTrace s) {
        error = e;
        stack = s;
        done = true;
      },
    );
    fa.flushMicrotasks();
    if (!done) {
      fail('The future did not complete.');
    }
    if (error != null) {
      Error.throwWithStackTrace(error!, stack!);
    }
    return value;
  }
}

void main() {
  group('encoder', () {
    test('one event: everything in the query, an empty body and no content '
        'type', () {
      final GtagEncoder encoder = _encoder(
        device: const AnalyticsDevice(
          language: 'en-US',
          screenResolution: '2560x1440',
        ),
      );
      final List<OutgoingRequest> requests = encoder
          .encode(_clientId, <QueuedEvent>[
            _event(
              'page_view',
              session: const SessionFacts(
                number: 1,
                sessionStart: true,
                firstVisit: true,
              ),
            ),
          ]);
      final OutgoingRequest request = requests.single;
      expect(request.body, isEmpty);
      expect(request.contentType, isNull);
      final Uri url = encoder.url('region1.google-analytics.com', request);
      expect(url.scheme, 'https');
      expect(url.host, 'region1.google-analytics.com');
      expect(url.path, '/g/collect');
      final Map<String, String> query = url.queryParameters;
      expect(query, <String, String>{
        'v': '2',
        'tid': _measurementId,
        '_p': encoder.pageLoadId,
        '_s': '1',
        'gcs': 'G111',
        'gcd': '13t3t3t2t5l1',
        'npa': '0',
        'dma_cps': 'a',
        'cid': _clientId,
        'ul': 'en-us',
        'sr': '2560x1440',
        'sid': '1700000000',
        'sct': '1',
        'seg': '0',
        'en': 'page_view',
        '_fv': '1',
        '_nsi': '1',
        '_ss': '1',
        'ep.origin': 'firebase',
        '_et': '1',
      });
      expect(encoder.pageLoadId, matches(RegExp(r'^[1-9]\d{12}$')));
    });

    test('several events: the shared query without en, and one line per event '
        'joined by CRLF', () {
      final GtagEncoder encoder = _encoder();
      final List<OutgoingRequest> requests = encoder.encode(
        _clientId,
        <QueuedEvent>[
          _event(
            'capture_event',
            parameters: <String, Object>{
              'capture_text': 'hello',
              'capture_number': 42,
            },
          ),
          for (int i = 0; i < 5; i++)
            _event(
              'capture_batch',
              parameters: <String, Object>{'capture_index': i},
            ),
        ],
      );
      final OutgoingRequest request = requests.single;
      expect(request.contentType, 'text/plain;charset=UTF-8');
      expect(request.query.containsKey('en'), isFalse);
      expect(request.query['seg'], '1');
      expect(String.fromCharCodes(request.body), contains('\r\n'));
      // The capture's lines, without `_ee` (not sent) and `_et` (a time), with the `ep.origin` the Firebase
      // JavaScript SDK adds.
      expect(_lines(request).map(_withoutEt), <String>[
        'en=capture_event&ep.origin=firebase&ep.capture_text=hello&epn.capture_number=42',
        for (int i = 0; i < 5; i++)
          'en=capture_batch&ep.origin=firebase&epn.capture_index=$i',
      ]);
    });

    test('UTF-8 is percent-encoded and a 150-character value is sent whole', () {
      final GtagEncoder encoder = _encoder();
      final List<OutgoingRequest> requests = encoder.encode(
        _clientId,
        <QueuedEvent>[
          _event(
            'capture_debug',
            parameters: <String, Object>{'debug_mode': true},
          ),
          _event(
            'capture_long',
            parameters: <String, Object>{
              'capture_long': 'a' * 150,
              'capture_text': 'ăîșț € 日本',
            },
          ),
        ],
      );
      expect(_lines(requests.single).map(_withoutEt), <String>[
        'en=capture_debug&ep.origin=firebase&ep.debug_mode=true',
        'en=capture_long&ep.origin=firebase&ep.capture_long=${'a' * 150}'
            '&ep.capture_text=%C4%83%C3%AE%C8%99%C8%9B%20%E2%82%AC%20%E6%97%A5%E6%9C%AC',
      ]);
    });

    test('the purchase of the capture: items, transaction id, value and '
        'currency', () {
      final GtagEncoder encoder = _encoder();
      final OutgoingRequest request = encoder.encode(_clientId, <QueuedEvent>[
        _event(
          'purchase',
          parameters: <String, Object>{
            'transaction_id': 'capture-t1',
            'value': 30,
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
          },
          context: const EventContext(userId: 'capture-user-1'),
        ),
      ]).single;
      expect(request.query, containsPair('cu', 'EUR'));
      expect(request.query, containsPair('uid', 'capture-user-1'));
      expect(request.query, containsPair('pr1', 'idsku-1~nmFirst~pr10~qt1'));
      expect(
        request.query,
        containsPair('pr2', 'idsku-2~nmSecond~pr20~qt1~k0capture_custom~v0x'),
      );
      expect(request.query, containsPair('ep.transaction_id', 'capture-t1'));
      expect(request.query, containsPair('epn.value', '30'));
      expect(request.query.containsKey('ep.currency'), isFalse);
      expect(request.query.containsKey('ep.items'), isFalse);
    });

    test('other item fields go as numbered pairs, counted per item', () {
      final OutgoingRequest request = _encoder().encode(
        _clientId,
        <QueuedEvent>[
          _event(
            'view_item',
            parameters: <String, Object>{
              'items': <Map<String, Object>>[
                <String, Object>{
                  'item_id': 'a',
                  'item_brand': 'B',
                  'discount': 1.5,
                  'on_sale': true,
                  'note': 'x~y',
                },
                <String, Object>{'item_name': 'n', 'price': 2.0, 'coupon': 'c'},
              ],
            },
          ),
        ],
      ).single;
      expect(
        request.query['pr1'],
        'ida~k0item_brand~v0B~k1discount~v11.5~k2on_sale~v2true~k3note~v3xy',
      );
      expect(request.query['pr2'], 'nmn~pr2~k0coupon~v0c');
    });

    test('numbers, booleans and strings', () {
      final OutgoingRequest request = _encoder().encode(
        _clientId,
        <QueuedEvent>[
          _event(
            'e',
            parameters: <String, Object>{
              'i': 3,
              'd': 1.5,
              'whole': 2.0,
              'yes': true,
              'no': false,
              's': 'a b&c=d+e',
            },
            engagement: 2637,
          ),
        ],
      ).single;
      final Uri url = _encoder().url('www.google-analytics.com', request);
      expect(url.query, contains('ep.s=a%20b%26c%3Dd%2Be'));
      final Map<String, String> query = url.queryParameters;
      expect(query['epn.i'], '3');
      expect(query['epn.d'], '1.5');
      expect(query['epn.whole'], '2');
      expect(query['ep.yes'], 'true');
      expect(query['ep.no'], 'false');
      expect(query['ep.s'], 'a b&c=d+e');
      expect(query['_et'], '2637');
      expect(query.containsKey('ep.session_id'), isFalse);
      expect(query.containsKey('epn.engagement_time_msec'), isFalse);
    });

    test('events go together only when their query is the same', () {
      final List<OutgoingRequest> requests = _encoder().encode(
        _clientId,
        <QueuedEvent>[
          _event(
            'first',
            session: const SessionFacts(number: 1, sessionStart: true),
          ),
          _event('a'),
          _event('b'),
          _event('buy', parameters: <String, Object>{'currency': 'EUR'}),
          _event('c'),
          _event(
            'next_session',
            sessionId: 1700009999,
            session: const SessionFacts(number: 2, sessionStart: true),
          ),
          _event(
            'd',
            sessionId: 1700009999,
            session: const SessionFacts(number: 2),
          ),
        ],
      );
      expect(
        <List<String>>[
          for (final OutgoingRequest r in requests)
            <String>[for (final QueuedEvent e in r.events) e.name],
        ],
        <List<String>>[
          <String>['first'],
          <String>['a', 'b'],
          <String>['buy'],
          <String>['c'],
          <String>['next_session'],
          <String>['d'],
        ],
      );
      expect(requests[0].query['seg'], '0');
      expect(requests[1].query['seg'], '1');
      expect(requests[2].query['cu'], 'EUR');
      expect(requests[4].query['sct'], '2');
      expect(requests[4].query['sid'], '1700009999');
    });

    test('at most 25 events in a request', () {
      final List<OutgoingRequest> requests = _encoder().encode(
        _clientId,
        <QueuedEvent>[for (int i = 0; i < 26; i++) _event('e$i')],
      );
      expect(requests.map((OutgoingRequest r) => r.events.length), <int>[
        25,
        1,
      ]);
    });

    test('a body stays below 128,000 bytes', () {
      // Each value is 100 characters of 日, 900 once percent-encoded: about 20 kB a line.
      final Map<String, Object> big = <String, Object>{
        for (int i = 0; i < 23; i++) 'p$i': '日' * 100,
      };
      final List<OutgoingRequest> requests = _encoder().encode(
        _clientId,
        <QueuedEvent>[
          for (int i = 0; i < 10; i++) _event('e$i', parameters: big),
        ],
      );
      expect(requests.length, greaterThan(1));
      for (final OutgoingRequest r in requests) {
        expect(r.body.length, lessThan(128000));
      }
      expect(requests.expand((OutgoingRequest r) => r.events).length, 10);
    });

    test('an event whose line alone reaches 128,000 bytes once encoded goes in '
        'no request and is reported', () {
      // 50 items of 500 characters of €: about 75 kB of UTF-8, about 225 kB percent-encoded.
      final QueuedEvent huge = _event(
        'huge',
        parameters: <String, Object>{
          'items': <Map<String, Object>>[
            for (int i = 0; i < 50; i++)
              <String, Object>{
                for (final String key in <String>[
                  'item_id',
                  'item_name',
                  'item_brand',
                  'item_category',
                  'item_variant',
                ])
                  key: '€' * 100,
              },
          ],
        },
      );
      final List<QueuedEvent> tooLarge = <QueuedEvent>[];
      final List<OutgoingRequest> requests = _encoder().encode(
        _clientId,
        <QueuedEvent>[_event('a'), huge, _event('b')],
        onTooLarge: tooLarge.add,
      );
      expect(tooLarge, <QueuedEvent>[huge]);
      expect(
        requests
            .expand((OutgoingRequest r) => r.events)
            .map((QueuedEvent e) => e.name),
        <String>['a', 'b'],
      );
    });

    test('user properties go on the first event of every request', () {
      const EventContext context = EventContext(
        userId: 'capture-user-1',
        userProperties: <String, String>{
          'capture_plan': 'pro',
          'capture_level': '3',
        },
      );
      final List<OutgoingRequest> requests = _encoder().encode(
        _clientId,
        <QueuedEvent>[
          for (int i = 0; i < 27; i++) _event('e$i', context: context),
        ],
      );
      expect(requests, hasLength(2));
      final List<String> lines = _lines(requests[0]);
      expect(lines.first, contains('up.capture_plan=pro&up.capture_level=3'));
      expect(lines.skip(1).where((String l) => l.contains('up.')), isEmpty);
      // The second request has two events: its first line carries them again.
      expect(_lines(requests[1]).first, contains('up.capture_plan=pro'));
    });

    test('consent: gcs from ad_storage, npa from ad_personalization', () {
      Map<String, String> query(EventContext context) => _encoder()
          .encode(_clientId, <QueuedEvent>[_event('e', context: context)])
          .single
          .query;

      expect(query(const EventContext())['gcs'], 'G111');
      expect(query(const EventContext())['npa'], '0');
      final Map<String, String> denied = query(
        const EventContext(
          consent: <String, String>{
            'ad_user_data': 'DENIED',
            'ad_personalization': 'DENIED',
          },
          adStorage: ConsentStatus.denied,
        ),
      );
      expect(denied['gcs'], 'G101');
      expect(denied['npa'], '1');
      final Map<String, String> granted = query(
        const EventContext(
          consent: <String, String>{'ad_personalization': 'GRANTED'},
          adStorage: ConsentStatus.granted,
        ),
      );
      expect(granted['gcs'], 'G111');
      expect(granted['npa'], '0');
      for (final String key in <String>['dma', '_eu']) {
        expect(denied.containsKey(key), isFalse, reason: key);
      }
    });

    test('consent: gcd has a letter per type, t never set, v granted, u '
        'denied, and dma_cps is - once an advertising consent is denied', () {
      Map<String, String> query(
        EventContext context, [
        ConsentState consent = const ConsentState(),
      ]) => _encoder()
          .encode(_clientId, <QueuedEvent>[
            _event('e', context: context),
          ], consent: consent)
          .single
          .query;

      // The capture: defaults all granted, then both advertising consents denied, then granted again.
      expect(query(const EventContext())['gcd'], '13t3t3t2t5l1');
      expect(query(const EventContext())['dma_cps'], 'a');
      final Map<String, String> denied = query(
        const EventContext(
          consent: <String, String>{
            'ad_user_data': 'DENIED',
            'ad_personalization': 'DENIED',
          },
        ),
      );
      expect(denied['gcd'], '13t3t3u2u5l1');
      expect(denied['dma_cps'], '-');
      final Map<String, String> granted = query(
        const EventContext(
          consent: <String, String>{
            'ad_user_data': 'GRANTED',
            'ad_personalization': 'GRANTED',
          },
        ),
      );
      expect(granted['gcd'], '13t3t3v2v5l1');
      expect(granted['dma_cps'], 'a');

      // Each type has its own place.
      expect(
        query(const EventContext(adStorage: ConsentStatus.denied))['gcd'],
        '13u3t3t2t5l1',
      );
      expect(
        query(
          const EventContext(),
          const ConsentState(analyticsStorage: ConsentStatus.granted),
        )['gcd'],
        '13t3v3t2t5l1',
      );
      final Map<String, String> userData = query(
        const EventContext(consent: <String, String>{'ad_user_data': 'DENIED'}),
      );
      expect(userData['gcd'], '13t3t3u2t5l1');
      expect(userData['dma_cps'], '-');
      expect(userData['npa'], '0');
      final Map<String, String> personalization = query(
        const EventContext(
          consent: <String, String>{
            'ad_user_data': 'GRANTED',
            'ad_personalization': 'DENIED',
          },
        ),
      );
      expect(personalization['gcd'], '13t3t3v2u5l1');
      expect(personalization['dma_cps'], '-');
      expect(personalization['npa'], '1');
    });

    test('an event that did not record ad_storage takes the consent in force '
        'when the batch is built', () {
      const EventContext unknown = EventContext(knowsAdStorage: false);
      Map<String, String> query(EventContext context, ConsentState consent) =>
          _encoder()
              .encode(_clientId, <QueuedEvent>[
                _event('e', context: context),
              ], consent: consent)
              .single
              .query;

      const ConsentState denied = ConsentState(adStorage: ConsentStatus.denied);
      expect(query(unknown, denied)['gcs'], 'G101');
      expect(query(unknown, denied)['gcd'], '13u3t3t2t5l1');
      expect(query(unknown, const ConsentState())['gcs'], 'G111');
      // An event that recorded it keeps its own, whatever holds now.
      expect(query(const EventContext(), denied)['gcs'], 'G111');
      expect(
        query(
          const EventContext(adStorage: ConsentStatus.granted),
          denied,
        )['gcs'],
        'G111',
      );
    });

    test('_c=1 goes on purchase only', () {
      Map<String, String> query(String name) => _encoder()
          .encode(_clientId, <QueuedEvent>[_event(name)])
          .single
          .query;
      expect(query('purchase'), containsPair('_c', '1'));
      expect(query('refund').containsKey('_c'), isFalse);
      expect(query('e').containsKey('_c'), isFalse);
    });

    test('seg follows the event\'s engagement, and an event that does not '
        'know goes as before', () {
      String seg(SessionFacts session) => _encoder()
          .encode(_clientId, <QueuedEvent>[_event('e', session: session)])
          .single
          .query['seg']!;
      expect(seg(const SessionFacts(number: 1, engaged: false)), '0');
      expect(seg(const SessionFacts(number: 1, engaged: true)), '1');
      expect(
        seg(const SessionFacts(number: 1, sessionStart: true, engaged: true)),
        '1',
      );
      expect(seg(const SessionFacts(number: 1)), '1');
      expect(seg(const SessionFacts(number: 1, sessionStart: true)), '0');
      expect(seg(const SessionFacts()), '1');
    });

    test('one event whose query would pass 8,000 bytes goes as a body of '
        'one line', () {
      QueuedEvent purchase(int count) => _event(
        'purchase',
        parameters: <String, Object>{
          'transaction_id': 't-1',
          'currency': 'EUR',
          'value': 10 * count,
          'items': <Map<String, Object>>[
            for (int i = 0; i < count; i++)
              <String, Object>{
                'item_id': 'sku-$i',
                'item_name': 'An item with a long name, number $i',
                'item_category': 'Category',
                'price': 10,
                'quantity': 1,
              },
          ],
        },
      );
      final GtagEncoder encoder = _encoder();

      final OutgoingRequest small = encoder.encode(_clientId, <QueuedEvent>[
        purchase(2),
      ]).single;
      expect(small.body, isEmpty);
      expect(small.query['en'], 'purchase');

      final OutgoingRequest big = encoder.encode(_clientId, <QueuedEvent>[
        purchase(100),
      ]).single;
      expect(big.contentType, 'text/plain;charset=UTF-8');
      expect(big.query.containsKey('en'), isFalse);
      expect(big.query.containsKey('pr1'), isFalse);
      // The request-level parameters stay in the query.
      expect(big.query, containsPair('cu', 'EUR'));
      expect(big.query, containsPair('_c', '1'));
      final List<String> lines = _lines(big);
      expect(lines, hasLength(1));
      final Map<String, String> line = Uri.splitQueryString(lines.single);
      expect(line['en'], 'purchase');
      expect(line['pr1'], startsWith('idsku-0~'));
      expect(line['pr100'], startsWith('idsku-99~'));
      expect(line['ep.transaction_id'], 't-1');
      final Uri url = encoder.url('www.google-analytics.com', big);
      expect(url.query.length, lessThan(GtagEncoder.maxQueryBytes));

      // The query of one event in the URL never passes the cap.
      for (int count = 1; count < 100; count++) {
        final OutgoingRequest request = encoder.encode(_clientId, <QueuedEvent>[
          purchase(count),
        ]).single;
        final Uri sent = encoder.url('www.google-analytics.com', request);
        expect(sent.query.length, lessThanOrEqualTo(GtagEncoder.maxQueryBytes));
        if (request.body.isNotEmpty) {
          expect(_lines(request), hasLength(1));
        }
      }
    });

    test('_s counts the requests of the run, and _p stays', () {
      final GtagEncoder encoder = _encoder();
      final OutgoingRequest request = encoder.encode(_clientId, <QueuedEvent>[
        _event('e'),
      ]).single;
      final Uri first = encoder.url('www.google-analytics.com', request);
      final Uri second = encoder.url('www.google-analytics.com', request);
      expect(first.queryParameters['_s'], '1');
      expect(second.queryParameters['_s'], '2');
      expect(second.queryParameters['_p'], first.queryParameters['_p']);
      expect(_encoder(seed: 2).pageLoadId, isNot(encoder.pageLoadId));
    });

    test('every event carries ep.origin=firebase, unless it has an origin of '
        'its own', () {
      final GtagEncoder encoder = _encoder();
      final OutgoingRequest request = encoder.encode(_clientId, <QueuedEvent>[
        _event('a'),
        _event('b', parameters: <String, Object>{'origin': 'mine'}),
        _event('c', parameters: <String, Object>{'origin': 3}),
      ]).single;
      final List<Map<String, String>> lines = <Map<String, String>>[
        for (final String line in _lines(request)) Uri.splitQueryString(line),
      ];
      expect(lines[0]['ep.origin'], 'firebase');
      expect(lines[1]['ep.origin'], 'mine');
      expect(lines[2].containsKey('ep.origin'), isFalse);
      expect(lines[2]['epn.origin'], '3');
    });

    test('_fid goes just before cid when given, as from the Firebase '
        'JavaScript SDK', () {
      final GtagEncoder encoder = _encoder();
      final OutgoingRequest request = encoder.encode(_clientId, <QueuedEvent>[
        _event('e'),
      ]).single;
      const String fid = 'fAAAAAAAAAAAAAAAAAAAAA';
      final Uri withFid = encoder.url(
        'www.google-analytics.com',
        request,
        firebaseInstallationId: fid,
      );
      final List<String> keys = withFid.queryParameters.keys.toList();
      expect(withFid.queryParameters['_fid'], fid);
      expect(keys.indexOf('_fid') + 1, keys.indexOf('cid'));
      expect(
        encoder
            .url('www.google-analytics.com', request)
            .queryParameters
            .containsKey('_fid'),
        isFalse,
      );
    });

    test('nothing the browser alone knows is sent', () {
      final OutgoingRequest request = _encoder().encode(
        _clientId,
        <QueuedEvent>[_event('e')],
      ).single;
      for (final String key in <String>[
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
      ]) {
        expect(request.query.containsKey(key), isFalse, reason: key);
      }
    });
  });

  group('client', () {
    late FirebaseApp app;

    setUp(() => app = _newApp());
    tearDown(() => app.delete());

    void fakeTest(String name, void Function(_Env env) body) {
      test(name, () {
        fakeAsync((FakeAsync fa) => body(_Env(fa, app)));
      });
    }

    fakeTest('the FID of firebaseInstallationId goes as _fid; a request goes '
        'without it while the provider fails, and it is asked again', (
      _Env env,
    ) {
      const String fid = 'fAAAAAAAAAAAAAAAAAAAAA';
      int asked = 0;
      final List<Object? Function()> answers = <Object? Function()>[
        () => throw StateError('not yet'),
        () => null,
        () => 'not a fid',
        () => fid,
      ];
      final FirebaseAnalytics analytics = env.create(
        firebaseInstallationId: () async {
          final Object? answer = answers[asked++]();
          return answer as String?;
        },
      );
      for (int i = 0; i < 5; i++) {
        env.wait(analytics.logEvent(name: 'e$i'));
        env.wait(analytics.flush());
      }
      expect(env.sent, hasLength(5));
      expect(
        <String?>[for (final _Sent s in env.sent) s.query['_fid']],
        <String?>[null, null, null, fid, fid],
      );
      // Once it answered a FID, the provider is not asked again.
      expect(asked, 4);
      expect(env.sent.last.events.single['ep.origin'], 'firebase');
    });

    fakeTest('a provider that never answers holds a request 10 seconds at '
        'most; it goes without _fid and the provider is asked again', (
      _Env env,
    ) {
      const String fid = 'fAAAAAAAAAAAAAAAAAAAAA';
      int asked = 0;
      final FirebaseAnalytics analytics = env.create(
        firebaseInstallationId: () =>
            asked++ == 0 ? Completer<String?>().future : Future.value(fid),
      );
      env.wait(analytics.logEvent(name: 'a'));
      final Future<void> flushed = analytics.flush();
      env.fa.elapse(const Duration(seconds: 9));
      expect(env.sent, isEmpty);
      env.fa.elapse(const Duration(seconds: 1));
      env.wait(flushed);
      expect(env.sent.single.query.containsKey('_fid'), isFalse);
      env.wait(analytics.logEvent(name: 'b'));
      env.wait(analytics.flush());
      expect(env.sent.last.query['_fid'], fid);
      expect(asked, 2);
    });

    fakeTest('posts to /g/collect with no secret and no token', (_Env env) {
      final FirebaseAnalytics analytics = env.create();
      env.wait(analytics.logEvent(name: 'level_up'));
      env.wait(analytics.flush());
      final http.Request request = env.sent.single.request;
      expect(request.method, 'POST');
      expect(
        request.url.toString(),
        startsWith('https://www.google-analytics.com/g/collect?'),
      );
      expect(request.url.queryParameters['tid'], _measurementId);
      expect(request.url.queryParameters['en'], 'level_up');
      expect(request.body, isEmpty);
      expect(request.headers.containsKey('content-type'), isFalse);
      for (final String key in request.headers.keys) {
        expect(
          key.toLowerCase(),
          isNot(
            anyOf('authorization', 'x-firebase-appcheck', 'x-firebase-gmpid'),
          ),
        );
      }
      final String everything =
          '${request.url}\n${request.headers}\n${request.body}';
      expect(everything, isNot(contains('api_secret')));
      expect(everything, isNot(contains('measurement_id')));
    });

    fakeTest('the EU region goes to region1', (_Env env) {
      final FirebaseAnalytics analytics = env.create(
        region: AnalyticsRegion.eu,
      );
      env.wait(analytics.logEvent(name: 'e'));
      env.wait(analytics.flush());
      expect(env.sent.single.request.url.host, 'region1.google-analytics.com');
    });

    fakeTest('a new client, its later events, a new session and a reload', (
      _Env env,
    ) {
      final AnalyticsStore store = AnalyticsStore.memory();
      final FirebaseAnalytics first = env.create(store: store);
      env.wait(first.setUserProperty(name: 'plan', value: 'pro'));
      env.wait(first.logEvent(name: 'a'));
      env.fa.elapse(const Duration(seconds: 1));
      env.wait(first.logEvent(name: 'b'));
      env.wait(first.logEvent(name: 'c'));
      env.wait(first.flush());
      // The session is not engaged yet, so the three events share their query and go together.
      final _Sent opening = env.sent.single;
      expect(opening.names, <String>['a', 'b', 'c']);
      expect(
        opening.request.headers['content-type'],
        'text/plain;charset=UTF-8',
      );
      expect(opening.lines.first, containsPair('_fv', '1'));
      expect(opening.lines.first, containsPair('_ss', '1'));
      expect(opening.lines.first, containsPair('_nsi', '1'));
      expect(opening.lines.first, containsPair('up.plan', 'pro'));
      expect(opening.query, containsPair('seg', '0'));
      expect(opening.query, containsPair('sct', '1'));
      expect(opening.query, containsPair('sid', '$_startSeconds'));
      expect(opening.query, containsPair('_s', '1'));
      for (final Map<String, String> line in opening.lines.skip(1)) {
        expect(line.keys, isNot(contains('_fv')));
        expect(line.keys, isNot(contains('_ss')));
      }

      // A new session, after the timeout.
      env.fa.elapse(const Duration(minutes: 31));
      env.wait(first.logEvent(name: 'd'));
      env.wait(first.close());
      final _Sent second = env.sent.last;
      expect(second.query, containsPair('_ss', '1'));
      expect(second.query, containsPair('_nsi', '1'));
      expect(second.query.containsKey('_fv'), isFalse);
      expect(second.query, containsPair('sct', '2'));
      expect(second.query, containsPair('seg', '0'));
      final String sessionId = second.query['sid']!;
      expect(sessionId, isNot('$_startSeconds'));

      // A reload: a new run on the same store, within the session.
      env.fa.elapse(const Duration(minutes: 1));
      final FirebaseAnalytics reloaded = env.create(store: store, seed: 99);
      env.wait(reloaded.logEvent(name: 'e'));
      env.wait(reloaded.close());
      final _Sent after = env.sent.last;
      expect(after.query, containsPair('_s', '1'));
      expect(after.query['_p'], isNot(opening.query['_p']));
      expect(after.query, containsPair('sid', sessionId));
      expect(after.query, containsPair('sct', '2'));
      expect(after.query, containsPair('seg', '0'));
      expect(after.query.containsKey('_ss'), isFalse);
      expect(after.query.containsKey('_fv'), isFalse);
      expect(after.query['cid'], opening.query['cid']);
    });

    fakeTest('an event queued in one run keeps its session marks in the '
        'next', (_Env env) {
      final AnalyticsStore store = AnalyticsStore.memory();
      env.status = 503;
      final FirebaseAnalytics first = env.create(store: store);
      env.wait(first.logEvent(name: 'a'));
      env.wait(first.close());
      env.status = 204;
      final FirebaseAnalytics second = env.create(store: store, seed: 8);
      env.wait(second.flush());
      final Map<String, String> query = env.delivered.single.query;
      expect(query['en'], 'a');
      expect(query['_fv'], '1');
      expect(query['_ss'], '1');
      expect(query['sct'], '1');
      expect(query['_s'], '1');
      env.wait(second.close());
    });

    fakeTest('a state stored before sessions were counted is not a new '
        'client', (_Env env) {
      final AnalyticsStore store = AnalyticsStore.memory();
      final int last = _start.microsecondsSinceEpoch;
      env.wait(
        store.write(
          '${env.app.name}/$_measurementId/state',
          '{"v":1,"clientId":"$_clientId","consent":{},'
              '"sessionId":$_startSeconds,"lastEventMicros":$last}',
        ),
      );
      env.fa.elapse(const Duration(hours: 1));
      final FirebaseAnalytics analytics = env.create(store: store);
      env.wait(analytics.logEvent(name: 'e'));
      env.wait(analytics.close());
      final Map<String, String> query = env.sent.single.query;
      expect(query['cid'], _clientId);
      expect(query.containsKey('_fv'), isFalse);
      expect(query['_ss'], '1');
      expect(query['sct'], '2');
    });

    fakeTest('a reset starts a new client', (_Env env) {
      final FirebaseAnalytics analytics = env.create();
      env.wait(analytics.logEvent(name: 'a'));
      env.wait(analytics.resetAnalyticsData());
      env.wait(analytics.logEvent(name: 'b'));
      env.wait(analytics.close());
      final Map<String, String> query = env.sent.single.query;
      expect(query['en'], 'b');
      expect(query['_fv'], '1');
      expect(query['sct'], '1');
    });

    fakeTest('consent goes in gcs and npa; analytics storage denied sends '
        'nothing', (_Env env) {
      final FirebaseAnalytics analytics = env.create();
      env.wait(
        analytics.setConsent(
          adStorage: ConsentStatus.denied,
          adPersonalization: ConsentStatus.denied,
        ),
      );
      env.wait(analytics.logEvent(name: 'a'));
      env.wait(analytics.flush());
      expect(env.sent.single.query['gcs'], 'G101');
      expect(env.sent.single.query['npa'], '1');

      env.wait(analytics.setConsent(analyticsStorage: ConsentStatus.denied));
      env.wait(analytics.logEvent(name: 'b'));
      env.wait(analytics.close());
      expect(env.sent, hasLength(1));
    });

    fakeTest('a bool parameter is sent as true or false text', (_Env env) {
      final FirebaseAnalytics analytics = env.create();
      env.wait(
        analytics.logEvent(
          name: 'e',
          parameters: <String, Object?>{'debug_mode': true, 'off': false},
        ),
      );
      env.wait(analytics.close());
      expect(env.sent.single.query['ep.debug_mode'], 'true');
      expect(env.sent.single.query['ep.off'], 'false');
    });

    fakeTest('a screen view keeps its page parameters as event parameters', (
      _Env env,
    ) {
      final FirebaseAnalytics analytics = env.create();
      env.wait(analytics.logScreenView(screenName: 'home'));
      env.wait(analytics.close());
      final Map<String, String> query = env.sent.single.query;
      expect(query['en'], 'page_view');
      expect(query['ep.page_title'], 'home');
      expect(query['ep.page_location'], 'app://1:123:dart:abc/home');
      expect(query.containsKey('dl'), isFalse);
      expect(query.containsKey('dt'), isFalse);
    });

    for (final int status in <int>[401, 403, 408, 429, 500, 503]) {
      fakeTest('$status keeps the events and retries', (_Env env) {
        env.status = status;
        final FirebaseAnalytics analytics = env.create();
        env.wait(analytics.logEvent(name: 'e'));
        env.wait(analytics.flush());
        expect(env.wait(analytics.queuedEventCount), 1);
        env.status = 204;
        env.fa.elapse(const Duration(seconds: 3));
        expect(env.delivered.single.names, <String>['e']);
        expect(env.wait(analytics.queuedEventCount), 0);
        // A retry is a new request of the run.
        expect(env.sent.map((_Sent s) => s.query['_s']), <String>['1', '2']);
        env.wait(analytics.close());
      });
    }

    for (final int status in <int>[400, 404, 413]) {
      fakeTest('$status drops the request', (_Env env) {
        env.status = status;
        final FirebaseAnalytics analytics = env.create();
        env.wait(analytics.logEvent(name: 'e'));
        env.wait(analytics.flush());
        expect(env.wait(analytics.queuedEventCount), 0);
        expect(env.warnings.whereType<RequestRejected>(), hasLength(1));
        env.wait(analytics.close());
      });
    }

    fakeTest('a network error keeps the events', (_Env env) {
      env.status = null;
      final FirebaseAnalytics analytics = env.create();
      env.wait(analytics.logEvent(name: 'e'));
      env.wait(analytics.flush());
      expect(env.wait(analytics.queuedEventCount), 1);
      env.status = 204;
      env.wait(analytics.close());
      expect(env.delivered.single.names, <String>['e']);
    });

    fakeTest('when one request of a batch fails, the delivered ones leave the '
        'queue and the rest stay', (_Env env) {
      // The first request of the batch is answered 204, the second 503.
      final List<int> answers = <int>[204, 503];
      int answered = 0;
      final MockClient client = MockClient((http.Request request) async {
        final int answer = answers[answered++];
        env.sent.add(_Sent(request, answer));
        return http.Response('', answer);
      });
      final FirebaseAnalytics analytics = FirebaseAnalytics.test(
        env.app,
        transport: AnalyticsTransport.gtag(measurementId: _measurementId),
        onWarning: env.warnings.add,
        httpClient: client,
        clock: env.now,
        random: Random(3),
      );
      // b and c have a currency, which a's query has not.
      env.wait(analytics.logEvent(name: 'a'));
      for (final String name in <String>['b', 'c']) {
        env.wait(
          analytics.logEvent(
            name: name,
            parameters: <String, Object>{'currency': 'EUR'},
          ),
        );
      }
      env.wait(analytics.flush());
      expect(answered, 2);
      expect(env.sent[0].names, <String>['a']);
      expect(env.sent[1].names, <String>['b', 'c']);
      expect(env.wait(analytics.queuedEventCount), 2);
      answers.add(204);
      env.wait(analytics.close());
      expect(env.sent.last.names, <String>['b', 'c']);
      expect(answered, 3);
    });

    fakeTest('a session is engaged once it has 10 s of engagement', (_Env env) {
      final FirebaseAnalytics analytics = env.create();
      env.wait(analytics.logEvent(name: 'a'));
      env.fa.elapse(const Duration(seconds: 6));
      env.wait(analytics.logEvent(name: 'b'));
      env.fa.elapse(const Duration(seconds: 3));
      env.wait(analytics.logEvent(name: 'c'));
      env.fa.elapse(const Duration(seconds: 1));
      env.wait(analytics.logEvent(name: 'd'));
      env.wait(analytics.logEvent(name: 'e'));
      env.wait(analytics.close());
      final Map<String, String> seg = <String, String>{
        for (final _Sent sent in env.sent)
          for (final String name in sent.names) name: sent.query['seg']!,
      };
      expect(seg, <String, String>{
        'a': '0',
        'b': '0',
        'c': '0',
        'd': '1',
        'e': '1',
      });
    });

    fakeTest('a session is engaged at its second page view, or at a key '
        'event', (_Env env) {
      final FirebaseAnalytics analytics = env.create();
      env.wait(analytics.logScreenView(screenName: 'home'));
      env.wait(analytics.logEvent(name: 'a'));
      env.wait(analytics.logScreenView(screenName: 'cart'));
      env.wait(analytics.logEvent(name: 'b'));
      // A new session, then a purchase.
      env.fa.elapse(const Duration(minutes: 31));
      env.wait(analytics.logEvent(name: 'c'));
      env.wait(
        analytics.logEvent(
          name: 'purchase',
          parameters: <String, Object>{'transaction_id': 't'},
        ),
      );
      env.wait(analytics.logEvent(name: 'd'));
      env.wait(analytics.close());
      final List<String> seg = <String>[
        for (final _Sent sent in env.sent)
          for (final String name in sent.names) '$name=${sent.query['seg']}',
      ];
      expect(seg, <String>[
        'page_view=0',
        'a=0',
        'page_view=1',
        'b=1',
        'c=0',
        'purchase=1',
        'd=1',
      ]);
      final _Sent purchase = env.sent.firstWhere(
        (_Sent s) => s.names.contains('purchase'),
      );
      expect(purchase.query['_c'], '1');
    });

    fakeTest('how far a session came towards engaged survives a restart', (
      _Env env,
    ) {
      final AnalyticsStore store = AnalyticsStore.memory();
      final FirebaseAnalytics first = env.create(store: store);
      env.wait(first.logEvent(name: 'a'));
      env.fa.elapse(const Duration(seconds: 6));
      env.wait(first.logEvent(name: 'b'));
      env.wait(first.close());

      // 6 s so far; 5 more in the next run make the session engaged.
      final FirebaseAnalytics second = env.create(store: store, seed: 8);
      env.fa.elapse(const Duration(seconds: 5));
      env.wait(second.logEvent(name: 'c'));
      env.wait(second.close());
      expect(env.sent.last.names, <String>['c']);
      expect(env.sent.last.query['seg'], '1');

      // An engaged session stays engaged in the next run.
      final FirebaseAnalytics third = env.create(store: store, seed: 9);
      env.wait(third.logEvent(name: 'd'));
      env.wait(third.close());
      expect(env.sent.last.query['seg'], '1');
      expect(env.sent.last.query.containsKey('_ss'), isFalse);
    });

    fakeTest('consent goes in gcd and dma_cps', (_Env env) {
      final FirebaseAnalytics analytics = env.create();
      env.wait(analytics.logEvent(name: 'a'));
      env.wait(analytics.flush());
      env.wait(
        analytics.setConsent(
          analyticsStorage: ConsentStatus.granted,
          adUserData: ConsentStatus.denied,
        ),
      );
      env.wait(analytics.logEvent(name: 'b'));
      env.wait(analytics.flush());
      env.wait(
        analytics.setConsent(
          adStorage: ConsentStatus.granted,
          adUserData: ConsentStatus.granted,
          adPersonalization: ConsentStatus.granted,
        ),
      );
      env.wait(analytics.logEvent(name: 'c'));
      env.wait(analytics.close());
      expect(
        env.sent.map((_Sent s) => '${s.query['gcd']} ${s.query['dma_cps']}'),
        <String>['13t3t3t2t5l1 a', '13t3v3u2t5l1 -', '13v3v3v2v5l1 a'],
      );
      for (final _Sent sent in env.sent) {
        expect(sent.query.containsKey('dma'), isFalse);
        expect(sent.query.containsKey('_eu'), isFalse);
      }
    });

    fakeTest('a purchase too long for the URL goes in the body', (_Env env) {
      final FirebaseAnalytics analytics = env.create();
      env.wait(
        analytics.logEvent(
          name: 'purchase',
          parameters: <String, Object>{
            'transaction_id': 't-1',
            'currency': 'EUR',
            'value': 1000,
            'items': <Map<String, Object>>[
              for (int i = 0; i < 150; i++)
                <String, Object>{
                  'item_id': 'sku-$i',
                  'item_name': 'Item number $i of the order',
                  'price': 10,
                  'quantity': 1,
                },
            ],
          },
        ),
      );
      env.wait(analytics.close());
      final _Sent sent = env.sent.single;
      expect(
        sent.request.url.query.length,
        lessThan(GtagEncoder.maxQueryBytes),
      );
      expect(sent.request.headers['content-type'], 'text/plain;charset=UTF-8');
      expect(sent.query.containsKey('en'), isFalse);
      expect(sent.query['cu'], 'EUR');
      expect(sent.lines, hasLength(1));
      expect(sent.names, <String>['purchase']);
      expect(
        sent.lines.single['pr150'],
        'idsku-149~nmItem number 149 of the order~pr10~qt1',
      );
    });

    group('an event the encoder cannot encode', () {
      setUp(() {
        GtagEncoder.debugBeforeEvent = (QueuedEvent event) {
          if (event.name == 'bad') {
            throw StateError('cannot encode');
          }
        };
      });
      tearDown(() => GtagEncoder.debugBeforeEvent = null);

      fakeTest('is dropped with its own warning, and the rest of its batch is '
          'sent', (_Env env) {
        final FirebaseAnalytics analytics = env.create();
        for (final String name in <String>['a', 'bad', 'c']) {
          env.wait(analytics.logEvent(name: name));
        }
        env.wait(analytics.flush());
        expect(env.delivered.expand((_Sent s) => s.names), <String>['a', 'c']);
        expect(env.wait(analytics.queuedEventCount), 0);
        final EventNotEncoded warning = env.warnings
            .whereType<EventNotEncoded>()
            .single;
        expect(warning.eventName, 'bad');
        expect(warning.errorType, StateError);
        expect(warning.message, isNot(contains('cannot encode')));
        expect(env.warnings.whereType<RequestFailed>(), isEmpty);
        env.wait(analytics.close());
      });

      fakeTest('at the head of the queue, does not hold back later events', (
        _Env env,
      ) {
        final FirebaseAnalytics analytics = env.create();
        env.wait(analytics.logEvent(name: 'bad'));
        env.wait(analytics.flush());
        expect(env.sent, isEmpty);
        expect(env.wait(analytics.queuedEventCount), 0);
        env.wait(analytics.logEvent(name: 'later'));
        env.wait(analytics.flush());
        expect(env.delivered.single.names, <String>['later']);
        expect(env.warnings.whereType<EventNotEncoded>(), hasLength(1));
        env.wait(analytics.close());
      });
    });

    fakeTest('non-ASCII text is split by its encoded size, and an event too '
        'large once encoded is dropped', (_Env env) {
      final FirebaseAnalytics analytics = env.create();
      // The longest value the client takes: 11 €, 33 bytes of UTF-8, 99 once percent-encoded.
      final String euros = '€' * 11;
      List<Map<String, Object>> items(int count) => <Map<String, Object>>[
        for (int i = 0; i < count; i++)
          <String, Object>{
            for (final String key in <String>[
              'item_id',
              'item_name',
              'item_brand',
              'item_category',
              'item_variant',
            ])
              key: euros,
          },
      ];
      // About 10 kB of JSON an event, so a Measurement Protocol batch holds a dozen of them, but about
      // 22 kB once percent-encoded, so a gtag request holds five.
      for (int i = 0; i < 20; i++) {
        env.wait(
          analytics.logEvent(
            name: 'e$i',
            parameters: <String, Object>{'items': items(40)},
          ),
        );
      }
      // About 75 kB of JSON, under the limit, but over 160 kB once encoded: no request can carry it.
      env.wait(
        analytics.logEvent(
          name: 'huge',
          parameters: <String, Object>{'items': items(300)},
        ),
      );
      env.wait(analytics.logEvent(name: 'after'));
      env.wait(analytics.flush());
      expect(env.wait(analytics.queuedEventCount), 0);
      env.wait(analytics.close());
      expect(env.delivered.length, greaterThan(4));
      for (final _Sent sent in env.delivered) {
        expect(sent.request.bodyBytes.length, lessThan(128000));
      }
      expect(env.delivered.expand((_Sent s) => s.names), <String>[
        for (int i = 0; i < 20; i++) 'e$i',
        'after',
      ]);
      expect(env.warnings.whereType<StoredEventTooLarge>(), hasLength(1));
    });

    fakeTest('a session started on a resume counts the engagement since the '
        'resume', (_Env env) {
      final FirebaseAnalytics analytics = env.create();
      env.wait(analytics.logEvent(name: 'a'));
      // 8 s in the old session, then away past the timeout, then 4 s in the new one.
      env.fa.elapse(const Duration(seconds: 8));
      analytics.setAppActive(false);
      env.fa.elapse(const Duration(minutes: 31));
      analytics.setAppActive(true);
      env.fa.elapse(const Duration(seconds: 4));
      env.wait(analytics.logEvent(name: 'b'));
      env.fa.elapse(const Duration(seconds: 7));
      env.wait(analytics.logEvent(name: 'c'));
      env.wait(analytics.close());
      final Map<String, Map<String, String>> byName =
          <String, Map<String, String>>{
            for (final _Sent sent in env.sent)
              for (final Map<String, String> e in sent.events)
                e['en']!: <String, String>{...sent.query, ...e},
          };
      // b carries all 12 s since a, but only the 4 s after the resume count towards its session.
      expect(byName['b']!['_ss'], '1');
      expect(byName['b']!['_et'], '12000');
      expect(byName['b']!['seg'], '0');
      // 4 + 7 s: engaged.
      expect(byName['c']!['seg'], '1');
    });

    fakeTest('a session started in a new run counts the engagement since the '
        'run started, and one started while active does not', (_Env env) {
      final AnalyticsStore store = AnalyticsStore.memory();
      final FirebaseAnalytics first = env.create(store: store);
      env.wait(first.logEvent(name: 'a'));
      // Active all along: the gap ends the session, and none of it counts.
      env.fa.elapse(const Duration(minutes: 31));
      env.wait(first.logEvent(name: 'b'));
      env.wait(first.close());
      expect(env.sent.last.names, <String>['b']);
      expect(env.sent.last.query['_ss'], '1');
      expect(env.sent.last.query['seg'], '0');

      env.fa.elapse(const Duration(minutes: 31));
      final FirebaseAnalytics second = env.create(store: store, seed: 8);
      env.fa.elapse(const Duration(seconds: 11));
      env.wait(second.logEvent(name: 'c'));
      env.wait(second.close());
      expect(env.sent.last.names, <String>['c']);
      expect(env.sent.last.query['_ss'], '1');
      expect(env.sent.last.query['seg'], '1');
    });

    fakeTest('a session started while inactive counts the last active '
        'stretch', (_Env env) {
      final FirebaseAnalytics analytics = env.create();
      env.wait(analytics.logEvent(name: 'a'));
      analytics.setAppActive(false);
      env.fa.elapse(const Duration(minutes: 31));
      analytics.setAppActive(true);
      env.fa.elapse(const Duration(seconds: 11));
      analytics.setAppActive(false);
      env.fa.elapse(const Duration(seconds: 30));
      env.wait(analytics.logEvent(name: 'b'));
      env.wait(analytics.close());
      expect(env.sent.last.names, <String>['b']);
      expect(env.sent.last.query['_ss'], '1');
      expect(env.sent.last.query['seg'], '1');
    });

    test('the transport checks its measurement id, and the client checks it '
        'against its own', () async {
      expect(
        () => AnalyticsTransport.gtag(measurementId: 'UA-1'),
        throwsArgumentError,
      );
      final FirebaseApp app = _newApp();
      addTearDown(app.delete);
      expect(
        () => FirebaseAnalytics(
          app,
          measurementId: 'G-OTHER1234',
          transport: AnalyticsTransport.gtag(measurementId: _measurementId),
        ),
        throwsArgumentError,
      );
      final FirebaseAnalytics analytics = FirebaseAnalytics(
        app,
        transport: AnalyticsTransport.gtag(measurementId: _measurementId),
        httpClient: MockClient((_) async => http.Response('', 204)),
      );
      expect(analytics.measurementId, _measurementId);
      expect(
        analytics.transport.toString(),
        'AnalyticsTransport.gtag(measurementId: $_measurementId, region: global)',
      );
      await analytics.close();
    });
  });
}
