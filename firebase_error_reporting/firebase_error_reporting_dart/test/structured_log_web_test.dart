// In a browser there is no standard output a logging agent reads: the structured-log transport refuses to be
// created, with or without a sink.
@TestOn('browser')
library;

import 'package:firebase_error_reporting_dart/firebase_error_reporting_dart.dart';
import 'package:test/test.dart';

void main() {
  test('structuredLog throws UnsupportedError on the web', () {
    expect(ErrorReportingTransport.structuredLog, throwsUnsupportedError);
    expect(
      () => ErrorReportingTransport.structuredLog(sink: StringBuffer()),
      throwsUnsupportedError,
    );
  });
}
