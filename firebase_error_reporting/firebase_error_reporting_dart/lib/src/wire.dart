// The wire formats of the package: the `ReportedErrorEvent` JSON the API takes, and the JSON the stores keep. Not
// exported: the public classes are values, and these functions are the only place that turns them into JSON.

import 'model.dart';

/// The longest URL sent, in characters. A URL cannot be cut safely, so a longer one is left out.
const int maxUrlLength = 2048;

/// [uri] without its query, fragment and user info, which may hold secrets (a token in a query parameter) and must
/// not reach Error Reporting or a log.
Uri withoutSecrets(Uri uri) => uri.hasAuthority
    ? Uri(
        scheme: uri.hasScheme ? uri.scheme : null,
        host: uri.host,
        port: uri.hasPort ? uri.port : null,
        path: uri.path,
      )
    : Uri(scheme: uri.hasScheme ? uri.scheme : null, path: uri.path);

/// [uri] as sent: without its secrets, and null when what is left is longer than [maxUrlLength].
String? sentUrl(Uri? uri) {
  if (uri == null) {
    return null;
  }
  final String text = withoutSecrets(uri).toString();
  return text.length <= maxUrlLength ? text : null;
}

/// The `ReportedErrorEvent` JSON of [event] for [service] and [version].
///
/// The request's URL and referrer are stripped here, whatever made the event: the reporter, a `beforeSend` that
/// put a query back, or a store written by an older version.
Map<String, Object?> reportJson(
  ErrorEvent event, {
  required String service,
  String? version,
}) {
  final Map<String, Object?> context = <String, Object?>{
    'user': ?event.user,
    'httpRequest': ?_requestJson(event.httpRequest, forReport: true),
    'reportLocation': ?_locationJson(event.reportLocation),
  };
  return <String, Object?>{
    'eventTime': event.eventTime.toUtc().toIso8601String(),
    'serviceContext': <String, Object?>{
      'service': service,
      'version': ?version,
    },
    'message': event.message,
    if (context.isNotEmpty) 'context': context,
  };
}

/// The JSON a store keeps for [event].
Map<String, Object?> storeJson(ErrorEvent event) => <String, Object?>{
  'eventTime': event.eventTime.toUtc().toIso8601String(),
  'message': event.message,
  'reportLocation': ?_locationJson(event.reportLocation),
  'user': ?event.user,
  'httpRequest': ?_requestJson(event.httpRequest, forReport: false),
  if (event.fatal) 'fatal': true,
  'trace': ?_traceJson(event.trace),
};

/// Decodes the JSON of [storeJson]. Throws a [FormatException] for anything else. Fields a store of an older
/// version wrote and this one does not know (`fingerprint`) are ignored.
ErrorEvent eventFromStoreJson(Map<String, Object?> json) {
  final Object? time = json['eventTime'];
  final Object? message = json['message'];
  if (time is! String || message is! String) {
    throw const FormatException('Not a stored error event.');
  }
  final Object? location = json['reportLocation'];
  final Object? request = json['httpRequest'];
  return ErrorEvent(
    eventTime: DateTime.parse(time).toUtc(),
    message: message,
    reportLocation: location is Map<String, Object?>
        ? _locationFromJson(location)
        : null,
    user: json['user'] as String?,
    httpRequest: request is Map<String, Object?>
        ? _requestFromJson(request)
        : null,
    fatal: json['fatal'] == true,
    trace: _traceFromJson(json['trace']),
  );
}

Map<String, Object?>? _locationJson(SourceLocation? location) =>
    location == null
    ? null
    : <String, Object?>{
        'filePath': location.filePath,
        'lineNumber': location.lineNumber,
        'functionName': location.functionName,
      };

SourceLocation _locationFromJson(Map<String, Object?> json) => SourceLocation(
  filePath: json['filePath'] as String? ?? '',
  lineNumber: _int(json['lineNumber']),
  functionName: json['functionName'] as String? ?? '',
);

/// The JSON of [request]; for the API ([forReport]) with the URLs stripped, for a store as they are (the store is
/// on the device, and the strip happens when the event is sent).
Map<String, Object?>? _requestJson(
  HttpRequestContext? request, {
  required bool forReport,
}) {
  if (request == null) {
    return null;
  }
  final Map<String, Object?> json = <String, Object?>{
    'method': ?request.method,
    'url': ?(forReport ? sentUrl(request.url) : request.url?.toString()),
    'userAgent': ?request.userAgent,
    'referrer': ?(forReport
        ? sentUrl(request.referrer)
        : request.referrer?.toString()),
    'responseStatusCode': ?request.responseStatusCode,
    'remoteIp': ?request.remoteIp,
  };
  return json;
}

HttpRequestContext _requestFromJson(Map<String, Object?> json) =>
    HttpRequestContext(
      method: json['method'] as String?,
      url: _uri(json['url']),
      userAgent: json['userAgent'] as String?,
      referrer: _uri(json['referrer']),
      responseStatusCode: json['responseStatusCode'] == null
          ? null
          : _int(json['responseStatusCode']),
      remoteIp: json['remoteIp'] as String?,
    );

Map<String, Object?>? _traceJson(TraceContext? trace) => trace == null
    ? null
    : <String, Object?>{
        'traceId': trace.traceId,
        'spanId': ?trace.spanId,
        'sampled': ?trace.sampled,
      };

TraceContext? _traceFromJson(Object? json) {
  if (json is! Map<String, Object?>) {
    return null;
  }
  final Object? traceId = json['traceId'];
  final Object? spanId = json['spanId'];
  final Object? sampled = json['sampled'];
  if (traceId is! String ||
      (spanId != null && spanId is! String) ||
      (sampled != null && sampled is! bool)) {
    return null;
  }
  try {
    return TraceContext(
      traceId: traceId,
      spanId: spanId as String?,
      sampled: sampled as bool?,
    );
  } on ArgumentError {
    return null;
  }
}

Uri? _uri(Object? value) => value is String ? Uri.tryParse(value) : null;

/// A whole number from JSON, which may come from a store someone else wrote: anything that is not a finite
/// number (on the web `1e999` reads as infinity and passes `is int`) becomes 0, and the value is kept within
/// the range of a 32-bit integer.
int _int(Object? value) {
  num? number;
  if (value is num) {
    number = value;
  } else if (value is String) {
    number = num.tryParse(value);
  }
  if (number == null || !number.isFinite) {
    return 0;
  }
  return number.clamp(-2147483648, 2147483647).toInt();
}
