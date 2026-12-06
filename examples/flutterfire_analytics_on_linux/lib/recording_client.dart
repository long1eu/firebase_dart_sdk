import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// One event of a request, as the gtag transport encoded it.
@immutable
class SentEvent {
  const SentEvent(this.name, this.parameters, this.userProperties);

  /// The event name (`en`).
  final String name;

  /// The event parameters, without their `ep.`/`epn.` prefix.
  final Map<String, String> parameters;

  /// The user properties the line carried, without their `up.`/`upn.` prefix.
  final Map<String, String> userProperties;

  Map<String, Object> toJson() => <String, Object>{
    'name': name,
    'parameters': parameters,
    if (userProperties.isNotEmpty) 'userProperties': userProperties,
  };
}

/// One request the client made, and Google's answer.
@immutable
class SentRequest {
  const SentRequest({
    required this.endpoint,
    required this.events,
    this.statusCode,
    this.error,
  });

  /// Host and path, without the query (which holds the client id).
  final String endpoint;

  /// The events of the request, in order.
  final List<SentEvent> events;

  /// The HTTP status of the answer, or null when the request failed.
  final int? statusCode;

  /// Why the request failed, when it did.
  final String? error;

  bool get accepted =>
      statusCode != null && statusCode! >= 200 && statusCode! < 300;

  Map<String, Object?> toJson() => <String, Object?>{
    'endpoint': endpoint,
    'status': statusCode,
    if (error != null) 'error': error,
    'events': <Object>[for (final SentEvent e in events) e.toJson()],
  };
}

/// An [http.Client] that sends through [_inner] and keeps what each request
/// carried, so that the page can show what went to Google Analytics.
class RecordingClient extends http.BaseClient {
  RecordingClient(this._inner);

  final http.Client _inner;

  /// The requests so far, in order; listeners hear of each new one.
  final ValueNotifier<List<SentRequest>> requests =
      ValueNotifier<List<SentRequest>>(const <SentRequest>[]);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final String body = request is http.Request ? request.body : '';
    final List<SentEvent> events = decodeGtagEvents(body);
    final String endpoint = '${request.url.host}${request.url.path}';
    try {
      final http.StreamedResponse response = await _inner.send(request);
      _add(
        SentRequest(
          endpoint: endpoint,
          events: events,
          statusCode: response.statusCode,
        ),
      );
      return response;
    } catch (e) {
      _add(
        SentRequest(
          endpoint: endpoint,
          events: events,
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

/// The events of the body of a `/g/collect` request: one event per line, each
/// line a query string (`en=...&ep.<name>=...&epn.<name>=...`).
List<SentEvent> decodeGtagEvents(String body) => <SentEvent>[
  for (final String line in body.split('\n'))
    if (line.trim().isNotEmpty) _decodeLine(line.trim()),
];

SentEvent _decodeLine(String line) {
  final Map<String, String> fields = Uri.splitQueryString(line);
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
    } else if (key == '_fv' || key == '_ss' || key == '_nsi') {
      // What makes Google Analytics derive first_visit and session_start.
      parameters[key] = field.value;
    }
  }
  return SentEvent(fields['en'] ?? '?', parameters, userProperties);
}
