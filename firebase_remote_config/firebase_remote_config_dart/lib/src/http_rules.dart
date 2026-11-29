import 'dart:async';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// A response read with a cap on its body.
final class CappedResponse {
  /// Creates a response; the package creates them.
  const CappedResponse({
    required this.statusCode,
    required this.headers,
    required this.body,
    this.truncated = false,
  });

  /// The HTTP status.
  final int statusCode;

  /// The response headers, with lowercase names.
  final Map<String, String> headers;

  /// The body, at most the cap it was read with.
  final Uint8List body;

  /// True when a non-2xx body was cut at errorCap (the status stays meaningful).
  final bool truncated;
}

/// A 2xx body longer than its cap. Installations maps it to `invalid-response`, Remote Config to
/// `fetch-client-parse`.
final class CapExceededException implements Exception {
  /// Creates the exception for a body over [cap] bytes.
  const CapExceededException(this.cap);

  /// The cap, in bytes.
  final int cap;

  @override
  String toString() =>
      'CapExceededException: the body is longer than $cap bytes';
}

/// Builds the request with an abort future (so it can be an AbortableRequest), sets followRedirects to
/// false, sends it with [deadline], and reads the body: a 2xx body past [successCap] aborts and throws
/// CapExceededException; a non-2xx body is cut at [errorCap] and returned with truncated = true. Past the
/// deadline it aborts and throws TimeoutException.
Future<CappedResponse> sendCapped(
  http.Client client,
  http.BaseRequest Function(Future<void> abort) build, {
  required int successCap,
  required int errorCap,
  required Duration deadline,
}) async {
  final Completer<void> abort = Completer<void>();
  final Completer<CappedResponse> timedOut = Completer<CappedResponse>();
  final TimeoutException timeout = TimeoutException(
    'The request took longer than its deadline',
    deadline,
  );
  bool deadlinePassed = false;
  final Timer timer = Timer(deadline, () {
    deadlinePassed = true;
    timedOut.completeError(timeout);
    _complete(abort);
  });
  try {
    final http.BaseRequest request = build(abort.future)
      ..followRedirects = false;
    final Future<CappedResponse> work = _sendAndRead(
      client,
      request,
      abort,
      successCap: successCap,
      errorCap: errorCap,
    );
    // When the deadline wins, the aborted request fails later; that error is expected.
    work.ignore();
    return await Future.any(<Future<CappedResponse>>[work, timedOut.future]);
  } catch (error) {
    // The abort can fail the request synchronously, before the timeout reaches Future.any; past the
    // deadline every failure is the timeout.
    if (deadlinePassed) {
      throw timeout;
    }
    rethrow;
  } finally {
    timer.cancel();
  }
}

Future<CappedResponse> _sendAndRead(
  http.Client client,
  http.BaseRequest request,
  Completer<void> abort, {
  required int successCap,
  required int errorCap,
}) async {
  final http.StreamedResponse response = await client.send(request);
  final int status = response.statusCode;
  if (status >= 200 && status < 300) {
    final CappedResponse read = await readCapped(response, cap: successCap);
    if (read.truncated) {
      _complete(abort);
      throw CapExceededException(successCap);
    }
    return read;
  }
  return readCapped(response, cap: errorCap);
}

/// Realtime: builds the AbortableRequest with [abort], sets followRedirects to false, sends it with no
/// deadline and returns the streamed response; a non-200 body is read by the caller with
/// readCapped(errorCap).
Future<http.StreamedResponse> sendStreaming(
  http.Client client,
  http.BaseRequest Function(Future<void> abort) build,
  Future<void> abort,
) {
  final http.BaseRequest request = build(abort)..followRedirects = false;
  return client.send(request);
}

/// Reads the body of [response] up to [cap] bytes. A longer body is cut at [cap], the rest is not read,
/// and the result has `truncated` set; it never throws for size.
Future<CappedResponse> readCapped(
  http.StreamedResponse response, {
  required int cap,
}) async {
  final BytesBuilder bytes = BytesBuilder(copy: false);
  bool truncated = false;
  await for (final List<int> chunk in response.stream) {
    final int room = cap - bytes.length;
    if (chunk.length > room) {
      bytes.add(chunk.sublist(0, room));
      truncated = true;
      break;
    }
    bytes.add(chunk);
  }
  return CappedResponse(
    statusCode: response.statusCode,
    headers: response.headers,
    body: bytes.takeBytes(),
    truncated: truncated,
  );
}

void _complete(Completer<void> completer) {
  if (!completer.isCompleted) {
    completer.complete();
  }
}
