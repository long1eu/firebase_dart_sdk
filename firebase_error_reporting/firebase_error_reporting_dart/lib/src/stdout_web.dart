/// Whether the structured-log transport can run here: not in a browser, which has no standard output a logging
/// agent reads.
const bool structuredLogSupported = false;

/// Never called on the web.
StringSink standardOutput() => throw UnsupportedError(
  'ErrorReportingTransport.structuredLog is not available on the web.',
);

/// Nothing to flush on the web.
Future<Object?> flushSink(StringSink sink, Duration timeout) async => null;
