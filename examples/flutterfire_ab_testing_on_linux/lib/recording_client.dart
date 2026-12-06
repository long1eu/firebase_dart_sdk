import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// One event of a `/g/collect` request, as the gtag transport encoded it.
@immutable
class SentEvent {
  const SentEvent(this.name, this.parameters, this.userProperties);

  /// The event name (`en`).
  final String name;

  /// The event parameters, without their `ep.`/`epn.` prefix.
  final Map<String, String> parameters;

  /// The user properties the event carried, without their `up.` prefix.
  final Map<String, String> userProperties;

  Map<String, Object> toJson() => <String, Object>{
    'name': name,
    'parameters': parameters,
    if (userProperties.isNotEmpty) 'userProperties': userProperties,
  };
}

/// One request the app made (Analytics, Installations or Remote Config), and
/// the answer.
@immutable
class SentRequest {
  const SentRequest({
    required this.endpoint,
    this.events = const <SentEvent>[],
    this.fidSent = false,
    this.statusCode,
    this.error,
  });

  /// Host and path, without the query (which holds the client id, the FID or
  /// the API key).
  final String endpoint;

  /// The events of a `/g/collect` request, in order; empty for the others.
  final List<SentEvent> events;

  /// Whether a `/g/collect` request carried `_fid`, the Firebase installation
  /// id, as the Firebase JavaScript SDK sends it. The id itself is not kept.
  final bool fidSent;

  /// The HTTP status of the answer, or null when the request failed.
  final int? statusCode;

  /// Why the request failed, when it did.
  final String? error;

  bool get isAnalytics => endpoint.endsWith('/g/collect');

  bool get accepted =>
      statusCode != null && statusCode! >= 200 && statusCode! < 300;

  Map<String, Object?> toJson() => <String, Object?>{
    'endpoint': endpoint,
    'status': statusCode,
    if (error != null) 'error': error,
    if (isAnalytics) 'fidSent': fidSent,
    if (isAnalytics)
      'events': <Object>[for (final SentEvent e in events) e.toJson()],
  };
}

/// An [http.Client] that sends through [_inner] and keeps what each request
/// carried, so that the page and the report can show what went out.
class RecordingClient extends http.BaseClient {
  RecordingClient(this._inner);

  final http.Client _inner;

  /// The requests so far, in order; listeners hear of each new one.
  final ValueNotifier<List<SentRequest>> requests =
      ValueNotifier<List<SentRequest>>(const <SentRequest>[]);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final Uri url = request.url;
    final String endpoint = '${url.host}${url.path}';
    final bool analytics = url.path == '/g/collect';
    final List<SentEvent> events = analytics
        ? decodeGtagEvents(
            url.queryParameters,
            request is http.Request ? request.body : '',
          )
        : const <SentEvent>[];
    final bool fidSent = analytics && url.queryParameters.containsKey('_fid');
    try {
      final http.StreamedResponse response = await _inner.send(request);
      _add(
        SentRequest(
          endpoint: endpoint,
          events: events,
          fidSent: fidSent,
          statusCode: response.statusCode,
        ),
      );
      return response;
    } catch (e) {
      _add(
        SentRequest(
          endpoint: endpoint,
          events: events,
          fidSent: fidSent,
          error: e.runtimeType.toString(),
        ),
      );
      rethrow;
    }
  }

  void _add(SentRequest request) =>
      requests.value = <SentRequest>[...requests.value, request];

  @override
  void close() {
    _inner.close();
    super.close();
  }
}

/// The events of a `/g/collect` request: one event in the [query] when the
/// [body] is empty, otherwise one per line of the body, each a query string.
List<SentEvent> decodeGtagEvents(Map<String, String> query, String body) {
  if (body.trim().isEmpty) {
    return query.containsKey('en') ? <SentEvent>[_decode(query)] : const [];
  }
  return <SentEvent>[
    for (final String line in body.split('\n'))
      if (line.trim().isNotEmpty) _decode(Uri.splitQueryString(line.trim())),
  ];
}

SentEvent _decode(Map<String, String> fields) {
  final Map<String, String> parameters = <String, String>{};
  final Map<String, String> userProperties = <String, String>{};
  for (final MapEntry<String, String> field in fields.entries) {
    final String key = field.key;
    if (key.startsWith('ep.')) {
      parameters[key.substring(3)] = field.value;
    } else if (key.startsWith('epn.')) {
      parameters[key.substring(4)] = field.value;
    } else if (key.startsWith('up.')) {
      userProperties[key.substring(3)] = field.value;
    } else if (key.startsWith('upn.')) {
      userProperties[key.substring(4)] = field.value;
    }
  }
  return SentEvent(fields['en'] ?? '?', parameters, userProperties);
}
