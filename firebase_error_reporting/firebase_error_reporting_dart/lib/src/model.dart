import 'package:meta/meta.dart';

/// A place in the source code: the `reportLocation` of an Error Reporting event.
@immutable
final class SourceLocation {
  /// Creates a location. [lineNumber] is 1-based; 0 means unknown.
  const SourceLocation({
    required this.filePath,
    required this.lineNumber,
    required this.functionName,
  });

  /// Decodes the JSON of [toJson].
  @internal
  factory SourceLocation.fromJson(Map<String, Object?> json) => SourceLocation(
    filePath: json['filePath'] as String? ?? '',
    lineNumber: _int(json['lineNumber']),
    functionName: json['functionName'] as String? ?? '',
  );

  /// The file, as the stack trace names it (`package:app/src/x.dart`).
  final String filePath;

  /// The 1-based line; 0 when unknown.
  final int lineNumber;

  /// The function or method.
  final String functionName;

  /// The JSON of the API's `SourceLocation`.
  @internal
  Map<String, Object?> toJson() => <String, Object?>{
    'filePath': filePath,
    'lineNumber': lineNumber,
    'functionName': functionName,
  };

  @override
  bool operator ==(Object other) =>
      other is SourceLocation &&
      other.filePath == filePath &&
      other.lineNumber == lineNumber &&
      other.functionName == functionName;

  @override
  int get hashCode => Object.hash(filePath, lineNumber, functionName);

  @override
  String toString() => '$functionName ($filePath:$lineNumber)';
}

/// The HTTP request a server was handling when the error happened: the `httpRequest` of an Error Reporting
/// event.
@immutable
final class HttpRequestContext {
  /// Creates a request context. Every field is optional.
  const HttpRequestContext({
    this.method,
    this.url,
    this.userAgent,
    this.referrer,
    this.responseStatusCode,
    this.remoteIp,
  });

  /// Decodes the JSON of [toJson].
  @internal
  factory HttpRequestContext.fromJson(Map<String, Object?> json) =>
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

  /// The method, such as `GET`.
  final String? method;

  /// The URL of the request. The reporter sends it without its query, fragment and user info, which may hold
  /// secrets.
  final Uri? url;

  /// The `User-Agent` of the request.
  final String? userAgent;

  /// The `Referer` of the request. Sent without its query, fragment and user info, like [url].
  final Uri? referrer;

  /// The status the server answered with.
  final int? responseStatusCode;

  /// The IP address of the client. It is personal data in many places: send it only when you may.
  final String? remoteIp;

  /// The JSON of the API's `HttpRequestContext`, without the fields that are null.
  @internal
  Map<String, Object?> toJson() => <String, Object?>{
    'method': ?method,
    'url': ?url?.toString(),
    'userAgent': ?userAgent,
    'referrer': ?referrer?.toString(),
    'responseStatusCode': ?responseStatusCode,
    'remoteIp': ?remoteIp,
  };

  @override
  bool operator ==(Object other) =>
      other is HttpRequestContext &&
      other.method == method &&
      other.url == url &&
      other.userAgent == userAgent &&
      other.referrer == referrer &&
      other.responseStatusCode == responseStatusCode &&
      other.remoteIp == remoteIp;

  @override
  int get hashCode => Object.hash(
    method,
    url,
    userAgent,
    referrer,
    responseStatusCode,
    remoteIp,
  );

  @override
  String toString() =>
      'HttpRequestContext(${method ?? '-'} ${url == null ? '-' : withoutSecrets(url!)}, status: ${responseStatusCode ?? '-'})';

  /// [uri] without its query, fragment and user info, which may hold secrets and should not reach logs.
  @internal
  static Uri withoutSecrets(Uri uri) => uri.hasAuthority
      ? Uri(
          scheme: uri.hasScheme ? uri.scheme : null,
          host: uri.host,
          port: uri.hasPort ? uri.port : null,
          path: uri.path,
        )
      : Uri(scheme: uri.hasScheme ? uri.scheme : null, path: uri.path);

  static Uri? _uri(Object? value) =>
      value is String ? Uri.tryParse(value) : null;
}

/// The trace a server was handling when the error happened, for the structured-log transport: Cloud Logging links
/// the entry to the trace (`logging.googleapis.com/trace`, `spanId` and `trace_sampled`). The other transports do
/// not send it, because `events:report` has no trace field.
///
/// On Cloud Run and App Engine, take it from the request with [TraceContext.tryParseCloudTraceContext] or
/// [TraceContext.tryParseTraceparent].
@immutable
final class TraceContext {
  /// A trace [traceId] (32 hexadecimal digits, not all zero), with the [spanId] of the current span (16
  /// hexadecimal digits) and whether the trace was [sampled]. Anything else throws an [ArgumentError], so a
  /// value taken from a request cannot put arbitrary text into the log entry.
  TraceContext({required String traceId, String? spanId, this.sampled})
    : traceId = traceId.toLowerCase(),
      spanId = spanId?.toLowerCase() {
    if (!_traceId.hasMatch(this.traceId) || _zeros.hasMatch(this.traceId)) {
      throw ArgumentError.value(
        traceId,
        'traceId',
        'must be 32 hexadecimal digits, not all zero',
      );
    }
    final String? span = this.spanId;
    if (span != null && (!_spanId.hasMatch(span) || _zeros.hasMatch(span))) {
      throw ArgumentError.value(
        spanId,
        'spanId',
        'must be 16 hexadecimal digits, not all zero',
      );
    }
  }

  /// The trace of an `X-Cloud-Trace-Context` header (`TRACE_ID/SPAN_ID;o=OPTIONS`, the span id in decimal), or
  /// null when [header] holds no valid trace id. A span id that is not a decimal number from 1 to 2^64-1, or
  /// options other than `0` and `1`, are left out; the trace is kept.
  static TraceContext? tryParseCloudTraceContext(String? header) {
    final RegExpMatch? match = RegExp(
      r'^([0-9a-fA-F]{32})(?:/([^;\s]*))?(?:;o=(\S*))?$',
    ).firstMatch(header?.trim() ?? '');
    if (match == null) {
      return null;
    }
    String? span;
    final String decimal = match.group(2) ?? '';
    if (RegExp(r'^[0-9]{1,20}$').hasMatch(decimal)) {
      final BigInt value = BigInt.parse(decimal);
      if (value > BigInt.zero && value.bitLength <= 64) {
        span = value.toRadixString(16).padLeft(16, '0');
      }
    }
    final String? option = match.group(3);
    try {
      return TraceContext(
        traceId: match.group(1)!,
        spanId: span,
        sampled: switch (option) {
          '1' => true,
          '0' => false,
          _ => null,
        },
      );
    } on ArgumentError {
      // An all-zero trace id.
      return null;
    }
  }

  /// The trace of a W3C `traceparent` header (`00-TRACE_ID-SPAN_ID-FLAGS`), or null when [header] is not one.
  static TraceContext? tryParseTraceparent(String? header) {
    final RegExpMatch? match = RegExp(
      r'^([0-9a-f]{2})-([0-9a-f]{32})-([0-9a-f]{16})-([0-9a-f]{2})$',
    ).firstMatch(header?.trim().toLowerCase() ?? '');
    if (match == null || match.group(1) == 'ff') {
      return null;
    }
    try {
      return TraceContext(
        traceId: match.group(2)!,
        spanId: match.group(3),
        sampled: int.parse(match.group(4)!, radix: 16) & 1 == 1,
      );
    } on ArgumentError {
      return null;
    }
  }

  /// Decodes the JSON of [toJson], or null when [json] is not valid.
  @internal
  static TraceContext? tryFromJson(Object? json) {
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

  static final RegExp _traceId = RegExp(r'^[0-9a-f]{32}$');
  static final RegExp _spanId = RegExp(r'^[0-9a-f]{16}$');
  static final RegExp _zeros = RegExp(r'^0+$');

  /// The trace id: 32 lowercase hexadecimal digits.
  final String traceId;

  /// The span id: 16 lowercase hexadecimal digits, or null.
  final String? spanId;

  /// Whether the trace was sampled, or null when unknown.
  final bool? sampled;

  /// The JSON kept in the store.
  @internal
  Map<String, Object?> toJson() => <String, Object?>{
    'traceId': traceId,
    'spanId': ?spanId,
    'sampled': ?sampled,
  };

  @override
  bool operator ==(Object other) =>
      other is TraceContext &&
      other.traceId == traceId &&
      other.spanId == spanId &&
      other.sampled == sampled;

  @override
  int get hashCode => Object.hash(traceId, spanId, sampled);

  @override
  String toString() =>
      'TraceContext($traceId${spanId == null ? '' : '/$spanId'})';
}

/// An error, formatted and ready to be queued and sent.
///
/// `beforeSend` (see `ErrorReporter`) receives it and may return a changed copy made with [copyWith], or null to
/// drop it.
@immutable
final class ErrorEvent {
  /// Creates an event. The reporter creates them; you need this only in tests, in a custom store, and in
  /// `beforeSend`, where [copyWith] and the `without*` methods are usually enough.
  const ErrorEvent({
    required this.eventTime,
    required this.message,
    this.reportLocation,
    this.user,
    this.httpRequest,
    this.fatal = false,
    this.trace,
  }) : fingerprint = '';

  /// An event as the reporter records it, with the [fingerprint] its rate limit counts by.
  @internal
  const ErrorEvent.recorded({
    required this.eventTime,
    required this.message,
    required this.fingerprint,
    this.reportLocation,
    this.user,
    this.httpRequest,
    this.fatal = false,
    this.trace,
  });

  /// Decodes the JSON of [toStoreJson]. Throws a [FormatException] for anything else.
  @internal
  factory ErrorEvent.fromStoreJson(Map<String, Object?> json) {
    final Object? time = json['eventTime'];
    final Object? message = json['message'];
    if (time is! String || message is! String) {
      throw const FormatException('Not a stored error event.');
    }
    final Object? location = json['reportLocation'];
    final Object? request = json['httpRequest'];
    return ErrorEvent.recorded(
      eventTime: DateTime.parse(time).toUtc(),
      message: message,
      fingerprint: json['fingerprint'] as String? ?? '',
      reportLocation: location is Map<String, Object?>
          ? SourceLocation.fromJson(location)
          : null,
      user: json['user'] as String?,
      httpRequest: request is Map<String, Object?>
          ? HttpRequestContext.fromJson(request)
          : null,
      fatal: json['fatal'] == true,
      trace: TraceContext.tryFromJson(json['trace']),
    );
  }

  /// When the error was recorded, in UTC.
  final DateTime eventTime;

  /// The `message` sent to Error Reporting: the header line and the stack trace, in the reporter's
  /// `MessageFormat`.
  final String message;

  /// The `reportLocation`: the first frame of the program's own code, when one is known.
  final SourceLocation? reportLocation;

  /// The `context.user`, set by `ErrorReporter.setUser`.
  final String? user;

  /// The `context.httpRequest`, given to `ErrorReporter.recordError`.
  final HttpRequestContext? httpRequest;

  /// Whether the error was recorded as fatal.
  final bool fatal;

  /// The error type and the top frame, which the reporter's rate limit counts by; empty for an event made with
  /// the public constructor. Not sent.
  @internal
  final String fingerprint;

  /// The trace of the request, sent only by the structured-log transport.
  final TraceContext? trace;

  /// A copy with the given fields replaced; a field passed as null keeps its value. To remove one, use
  /// [withoutUser], [withoutHttpRequest], [withoutReportLocation] or [withoutTrace].
  ErrorEvent copyWith({
    String? message,
    SourceLocation? reportLocation,
    String? user,
    HttpRequestContext? httpRequest,
    TraceContext? trace,
  }) => _copy(
    message: message ?? this.message,
    reportLocation: reportLocation ?? this.reportLocation,
    user: user ?? this.user,
    httpRequest: httpRequest ?? this.httpRequest,
    trace: trace ?? this.trace,
  );

  /// A copy without the user.
  ErrorEvent withoutUser() => _copy(
    message: message,
    reportLocation: reportLocation,
    user: null,
    httpRequest: httpRequest,
    trace: trace,
  );

  /// A copy without the HTTP request.
  ErrorEvent withoutHttpRequest() => _copy(
    message: message,
    reportLocation: reportLocation,
    user: user,
    httpRequest: null,
    trace: trace,
  );

  /// A copy without the report location. An event whose message holds no stack trace that Error Reporting
  /// parses needs a location, or the API refuses it.
  ErrorEvent withoutReportLocation() => _copy(
    message: message,
    reportLocation: null,
    user: user,
    httpRequest: httpRequest,
    trace: trace,
  );

  /// A copy without the trace.
  ErrorEvent withoutTrace() => _copy(
    message: message,
    reportLocation: reportLocation,
    user: user,
    httpRequest: httpRequest,
    trace: null,
  );

  ErrorEvent _copy({
    required String message,
    required SourceLocation? reportLocation,
    required String? user,
    required HttpRequestContext? httpRequest,
    required TraceContext? trace,
  }) => ErrorEvent.recorded(
    eventTime: eventTime,
    message: message,
    fingerprint: fingerprint,
    reportLocation: reportLocation,
    user: user,
    httpRequest: httpRequest,
    fatal: fatal,
    trace: trace,
  );

  /// The `ReportedErrorEvent` JSON for [service] and [version].
  @internal
  Map<String, Object?> toReportJson({
    required String service,
    String? version,
  }) {
    final Map<String, Object?> context = <String, Object?>{
      'user': ?user,
      'httpRequest': ?httpRequest?.toJson(),
      'reportLocation': ?reportLocation?.toJson(),
    };
    return <String, Object?>{
      'eventTime': eventTime.toUtc().toIso8601String(),
      'serviceContext': <String, Object?>{
        'service': service,
        'version': ?version,
      },
      'message': message,
      if (context.isNotEmpty) 'context': context,
    };
  }

  /// The JSON the stores keep.
  @internal
  Map<String, Object?> toStoreJson() => <String, Object?>{
    'eventTime': eventTime.toUtc().toIso8601String(),
    'message': message,
    'fingerprint': fingerprint,
    'reportLocation': ?reportLocation?.toJson(),
    'user': ?user,
    'httpRequest': ?httpRequest?.toJson(),
    if (fatal) 'fatal': true,
    'trace': ?trace?.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      other is ErrorEvent &&
      other.eventTime == eventTime &&
      other.message == message &&
      other.fingerprint == fingerprint &&
      other.reportLocation == reportLocation &&
      other.user == user &&
      other.httpRequest == httpRequest &&
      other.fatal == fatal &&
      other.trace == trace;

  @override
  int get hashCode => Object.hash(
    eventTime,
    message,
    fingerprint,
    reportLocation,
    user,
    httpRequest,
    fatal,
    trace,
  );

  @override
  String toString() {
    final int end = message.indexOf('\n');
    return 'ErrorEvent(${end < 0 ? message : message.substring(0, end)})';
  }
}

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
