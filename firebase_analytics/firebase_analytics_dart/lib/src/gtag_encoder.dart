import 'dart:convert';
import 'dart:math';

import 'package:meta/meta.dart';

import 'consent.dart';
import 'device.dart';
import 'limits.dart';
import 'state.dart';
import 'transport.dart' show OutgoingRequest;

/// Everything the client knows about the wire format of gtag.js, in one place, as `ClientIdentity` holds
/// everything about the identifier.
///
/// `/g/collect` is not documented. Each rule here comes from one capture of gtag.js traffic
/// (docs/analytics_gtag.md, section 3, and test/fixtures/gtag_capture.json); where the client chose
/// something the capture does not show, the comment says so. When a later capture shows a change, this is
/// the class to change; nothing else in the package knows the format.
///
/// A request names the stream, the client, the session and the consent in its query. One event goes
/// whole in the query, with an empty body, unless the query would then pass [maxQueryBytes]. Several events
/// share the query, without `en`, and the body holds one URL-encoded line per event, joined by `\r\n`; an
/// event too long for the query goes the same way, as a body of one line. Events go in one request only
/// when everything in the query is the same for them.
// Source: docs/analytics_gtag.md, section 3.
@internal
class GtagEncoder {
  /// An encoder for one run of the client: [random] gives the page-load id `_p`, and the request counter
  /// `_s` starts at 1, as a new page load of gtag.js does.
  GtagEncoder({
    required this.measurementId,
    AnalyticsDevice? device,
    required Random random,
  }) : _language = device?.toRequest()?['language']?.toLowerCase(),
       _screen = device?.toRequest()?['screen_resolution'],
       pageLoadId = _newPageLoadId(random);

  /// The path of every request.
  static const String path = '/g/collect';

  /// The content type of a request with several events. One event has no body and no content type.
  static const String contentType = 'text/plain;charset=UTF-8';

  /// What separates the events of a body.
  static const String lineSeparator = '\r\n';

  /// The longest query, in bytes, of a request whose one event goes in the URL; a longer one goes in the
  /// body instead. The longest URL `/g/collect` accepts is not known: 8,000 bytes is below what common
  /// servers and proxies take (8 KiB).
  static const int maxQueryBytes = 8000;

  /// Room kept in the query for `_s` and `_fid`, which [url] adds: `&_s=` and up to ten digits, and
  /// `&_fid=` and a FID of 22 characters.
  static const int _requestNumberBytes = 14 + 28;

  /// The `tid` of every request.
  final String measurementId;

  /// The `_p` of every request of this run: a 13-digit number, as gtag.js makes one per page load.
  final String pageLoadId;

  final String? _language;
  final String? _screen;

  /// Called with each event before [encode] encodes it; a hook for tests, which make it throw to stand
  /// for an event the encoder cannot encode. Null outside tests.
  @visibleForTesting
  static void Function(QueuedEvent event)? debugBeforeEvent;

  /// Requests built by [url] so far; the next one is `_s=${_sent + 1}`.
  int _sent = 0;

  /// A 13-digit number, built from two draws so every value stays below 2^53 on the web.
  static String _newPageLoadId(Random random) =>
      (1000000000000 +
              random.nextInt(900000) * 10000000 +
              random.nextInt(10000000))
          .toString();

  /// The requests that carry [events] (oldest first, all of one [EventContext]) under [clientId], in
  /// order. A request holds a run of consecutive events whose query is the same, at most
  /// [ProtocolLimits.maxEventsPerRequest] of them and a body shorter than [ProtocolLimits.maxBodyBytes]:
  /// the Measurement Protocol's limits, kept since those of `/g/collect` are not known.
  ///
  /// The size limit is on the body as sent, after percent-encoding, which can make a line of non-ASCII
  /// text nine times its length in characters: a run of events is split into as many requests as that
  /// takes. An event whose line alone (with the user properties of the first line) reaches the limit can go
  /// in no request; it is left out of every request and passed to [onTooLarge], whose caller drops it.
  ///
  /// [consent] is the consent in force now. It stands for what an event did not record: its
  /// `analytics_storage` (never denied while events are sent), and its `ad_storage` when the event did not
  /// record it (see [EventContext.knowsAdStorage]).
  List<OutgoingRequest> encode(
    String clientId,
    List<QueuedEvent> events, {
    ConsentState consent = const ConsentState(),
    void Function(QueuedEvent event)? onTooLarge,
  }) {
    final List<OutgoingRequest> requests = <OutgoingRequest>[];
    Map<String, String>? shared;
    final List<QueuedEvent> group = <QueuedEvent>[];
    final List<Map<String, String>> lines = <Map<String, String>>[];
    int bodyBytes = 0;

    void close() {
      if (group.isEmpty) {
        return;
      }
      requests.add(_request(shared!, group.toList(), lines.toList()));
      group.clear();
      lines.clear();
      bodyBytes = 0;
    }

    for (final QueuedEvent event in events) {
      debugBeforeEvent?.call(event);
      final Map<String, String> query = requestParameters(
        clientId,
        event,
        consent,
      );
      if (group.isNotEmpty && !_mapEquals(query, shared!)) {
        close();
      }
      Map<String, String> line = eventParameters(
        event,
        withUserProperties: group.isEmpty,
      );
      int lineBytes = _encode(line).length;
      if (group.isNotEmpty &&
          (group.length == ProtocolLimits.maxEventsPerRequest ||
              bodyBytes + lineSeparator.length + lineBytes >=
                  ProtocolLimits.maxBodyBytes)) {
        close();
        // The first line of a request carries the user properties.
        line = eventParameters(event, withUserProperties: true);
        lineBytes = _encode(line).length;
      }
      if (group.isEmpty && lineBytes >= ProtocolLimits.maxBodyBytes) {
        onTooLarge?.call(event);
        continue;
      }
      shared = query;
      bodyBytes += (group.isEmpty ? 0 : lineSeparator.length) + lineBytes;
      group.add(event);
      lines.add(line);
    }
    close();
    return requests;
  }

  OutgoingRequest _request(
    Map<String, String> shared,
    List<QueuedEvent> events,
    List<Map<String, String>> lines,
  ) {
    if (events.length == 1) {
      final Map<String, String> query = <String, String>{
        ...shared,
        ...lines.single,
      };
      if (_encode(query).length + _requestNumberBytes <= maxQueryBytes) {
        return OutgoingRequest(
          events: events,
          body: const <int>[],
          query: query,
        );
      }
      // Too long for the URL: the batch form, with a body of one line. The capture shows that form for
      // several events only; one line is that format applied to one event.
    }
    return OutgoingRequest(
      events: events,
      body: utf8.encode(lines.map(_encode).join(lineSeparator)),
      contentType: contentType,
      query: shared,
    );
  }

  /// The URL of [request] on [host], with the next request number, and the Firebase installation id as
  /// `_fid` when [firebaseInstallationId] is given: the Firebase JavaScript SDK configures gtag.js with
  /// `firebase_id`, which gtag.js sends as `_fid` before `cid` in every request (capture of Firebase JS SDK
  /// 12.8.0 and 13.4.0, docs/analytics_gtag.md, section 3). Call it once per attempt, just before sending.
  Uri url(
    String host,
    OutgoingRequest request, {
    String? firebaseInstallationId,
  }) {
    _sent++;
    final Map<String, String> query = <String, String>{};
    request.query.forEach((String key, String value) {
      if (key == 'cid' && firebaseInstallationId != null) {
        query['_fid'] = firebaseInstallationId;
      }
      query[key] = value;
      if (key == '_p') {
        query['_s'] = '$_sent';
      }
    });
    return Uri.parse('https://$host$path?${_encode(query)}');
  }

  /// The query of a request that carries [event]: what must be the same for every event of one request.
  ///
  /// Not sent, though gtag.js sends them: the build `gtm`, the experiments `tag_exp`, the counters `rcb`
  /// and `tfd`, the frame `frm`, Google signals `ngs`, `pscdl`, the client hints `uaa` to `uaw`, the page
  /// `dl`, `dt` and `dr`, and the consent flags `dma` and `_eu`, which say whether the user is in the EEA:
  /// the client does not know.
  @visibleForTesting
  Map<String, String> requestParameters(
    String clientId,
    QueuedEvent event, [
    ConsentState consent = const ConsentState(),
  ]) {
    final EventContext context = event.context;
    final Object? sessionId = event.parameters['session_id'];
    final Object? currency = event.parameters['currency'];
    final int? sessionNumber = event.session.number;
    final bool? engaged = event.session.engaged;
    return <String, String>{
      'v': '2',
      'tid': measurementId,
      '_p': pageLoadId,
      'gcs': gcs(context, consent),
      'gcd': gcd(context, consent),
      'npa': npa(context),
      'dma_cps': dmaCps(context),
      'cid': clientId,
      'ul': ?_language,
      'sr': ?_screen,
      if (currency is String) 'cu': currency,
      if (sessionId is int) 'sid': '$sessionId',
      if (sessionNumber != null) 'sct': '$sessionNumber',
      // An event that does not know whether its session was engaged (queued by an earlier version, or of a
      // session whose stored progress was lost) goes as before the client had a rule: engaged unless it
      // starts the session.
      'seg': switch (engaged) {
        true => '1',
        false => '0',
        null => event.session.sessionStart ? '0' : '1',
      },
      'uid': ?context.userId,
      // gtag.js sent `_c=1` on `purchase`, and only there; its meaning is not known.
      if (event.name == 'purchase') '_c': '1',
    };
  }

  /// The parameters of [event] itself, with the user properties of its context when
  /// [withUserProperties]: the encoder sends them on the first event of each request, where gtag.js sends
  /// them once after they change.
  @visibleForTesting
  Map<String, String> eventParameters(
    QueuedEvent event, {
    required bool withUserProperties,
  }) {
    final Map<String, String> out = <String, String>{'en': event.name};
    if (event.session.firstVisit) {
      out['_fv'] = '1';
    }
    if (event.session.sessionStart) {
      out['_nsi'] = '1';
      out['_ss'] = '1';
    }
    // The Firebase JavaScript SDK configures gtag.js with `origin: 'firebase'`, which gtag.js sends with
    // every event; an event with an `origin` parameter of its own sends that one instead.
    if (!event.parameters.containsKey('origin')) {
      out['ep.origin'] = 'firebase';
    }
    final Object? items = event.parameters['items'];
    if (items is List) {
      int index = 0;
      for (final Object? item in items) {
        if (item is Map) {
          index++;
          out['pr$index'] = _item(item);
        }
      }
    }
    event.parameters.forEach((String name, Object value) {
      switch (name) {
        case 'session_id' || 'engagement_time_msec' || 'items':
          return;
        case 'currency' when value is String:
          return;
      }
      switch (value) {
        case final String text:
          out['ep.$name'] = text;
        case final bool flag:
          out['ep.$name'] = '$flag';
        case final num number:
          out['epn.$name'] = _number(number);
      }
    });
    final Object? engagement = event.parameters['engagement_time_msec'];
    if (engagement is int) {
      out['_et'] = '$engagement';
    }
    if (withUserProperties) {
      event.context.userProperties.forEach((String name, String value) {
        out['up.$name'] = value;
      });
    }
    return out;
  }

  /// `gcs`: `G1`, then `1` or `0` for `ad_storage` and for `analytics_storage`. A consent never set counts
  /// as granted: what gtag.js sends without a default is not captured (see [gcd]). `analytics_storage` is always `1`: while it is denied,
  /// the client queues and sends nothing.
  @visibleForTesting
  static String gcs(
    EventContext context, [
    ConsentState consent = const ConsentState(),
  ]) =>
      'G1${_adStorage(context, consent) == ConsentStatus.denied ? '0' : '1'}1';

  /// `gcd`: `13<ad_storage>3<analytics_storage>3<ad_user_data>2<ad_personalization>5l1`, one letter per
  /// consent type, from two captures. gtag.js wrote `t` for a type granted by default, `p` denied by
  /// default, `v` updated to granted and `u` updated to denied. The client has no default distinct from an
  /// update (`setConsent` is the only way to set one), so granted is `v` and denied is `u`.
  ///
  /// A type never set is `t`, and that is an inference, not something a capture shows: both captures set a
  /// default for every type, so `t` was only seen as "granted by default", and no capture shows what gtag.js
  /// writes for a type without a default, or for an update without one. The `l` of the fixed tail `5l1` may
  /// be gtag.js's letter for a type not set. Until a capture of a page without a default
  /// (`tool/gtag_capture.html?consent=none`) settles it, `t` stays: an unset type counts as granted
  /// everywhere else in the client.
  ///
  /// `ad_user_data` and `ad_personalization` are those of the event; `ad_storage` too, unless the event did
  /// not record it; `analytics_storage` is [consent], the one in force now.
  @visibleForTesting
  static String gcd(
    EventContext context, [
    ConsentState consent = const ConsentState(),
  ]) {
    String letter(ConsentStatus? status) => switch (status) {
      ConsentStatus.granted => 'v',
      ConsentStatus.denied => 'u',
      null => 't',
    };
    return '13${letter(_adStorage(context, consent))}'
        '3${letter(consent.analyticsStorage)}'
        '3${letter(_eventConsent(context, 'ad_user_data'))}'
        '2${letter(_eventConsent(context, 'ad_personalization'))}'
        '5l1';
  }

  /// `dma_cps`: `a` while `ad_user_data` and `ad_personalization` are both granted or never set, `-`
  /// otherwise, as both captures showed.
  @visibleForTesting
  static String dmaCps(EventContext context) =>
      _eventConsent(context, 'ad_user_data') == ConsentStatus.denied ||
          _eventConsent(context, 'ad_personalization') == ConsentStatus.denied
      ? '-'
      : 'a';

  /// `npa`: `1` while `ad_personalization` is denied, `0` otherwise.
  @visibleForTesting
  static String npa(EventContext context) =>
      _eventConsent(context, 'ad_personalization') == ConsentStatus.denied
      ? '1'
      : '0';

  /// The `ad_storage` of [context], or the one of [consent] when the event did not record it.
  static ConsentStatus? _adStorage(
    EventContext context,
    ConsentState consent,
  ) => context.knowsAdStorage ? context.adStorage : consent.adStorage;

  /// The consent [type] of the Measurement Protocol `consent` field of [context]; null when never set.
  static ConsentStatus? _eventConsent(EventContext context, String type) =>
      switch (context.consent?[type]) {
        'GRANTED' => ConsentStatus.granted,
        'DENIED' => ConsentStatus.denied,
        _ => null,
      };

  /// One item: `id`, `nm`, `pr` and `qt` for the four fields the capture shows, then every other field as
  /// a pair `k<i><key>~v<i><value>`, `i` counting from 0 within the item. The capture showed the pair for a
  /// custom field only; the documented fields other than the four go the same way until a capture shows
  /// their codes.
  static String _item(Map<Object?, Object?> item) {
    final List<String> parts = <String>[];
    const Map<String, String> codes = <String, String>{
      'item_id': 'id',
      'item_name': 'nm',
      'price': 'pr',
      'quantity': 'qt',
    };
    codes.forEach((String key, String code) {
      final Object? value = item[key];
      if (value != null) {
        parts.add('$code${_itemValue(value)}');
      }
    });
    int custom = 0;
    for (final MapEntry<Object?, Object?> entry in item.entries) {
      final Object? value = entry.value;
      if (codes.containsKey(entry.key) || value == null) {
        continue;
      }
      parts
        ..add('k$custom${entry.key}')
        ..add('v$custom${_itemValue(value)}');
      custom++;
    }
    return parts.join('~');
  }

  /// A value inside an item. `~` separates the fields, and how gtag.js escapes one in a value is not
  /// known, so it is left out.
  static String _itemValue(Object value) => switch (value) {
    final num number => _number(number),
    final bool flag => '$flag',
    _ => value.toString().replaceAll('~', ''),
  };

  /// A number as gtag.js writes a JavaScript number: a whole double without `.0`, so the VM and the web
  /// send the same text.
  static String _number(num value) {
    if (value is double &&
        value == value.truncateToDouble() &&
        value.abs() < 9007199254740992) {
      return value.toInt().toString();
    }
    return value.toString();
  }

  /// `key=value&…`, each part percent-encoded as UTF-8 (a space as `%20`).
  static String _encode(Map<String, String> parameters) => parameters.entries
      .map(
        (MapEntry<String, String> e) =>
            '${Uri.encodeComponent(e.key)}=${Uri.encodeComponent(e.value)}',
      )
      .join('&');

  static bool _mapEquals(Map<String, String> a, Map<String, String> b) {
    if (a.length != b.length) {
      return false;
    }
    for (final MapEntry<String, String> entry in a.entries) {
      if (b[entry.key] != entry.value) {
        return false;
      }
    }
    return true;
  }
}
