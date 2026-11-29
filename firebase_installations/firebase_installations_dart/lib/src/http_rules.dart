import 'dart:async';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// A response read with a cap on its body.
final class CappedResponse {
  /// A response with [statusCode], [headers] (lowercase names) and [body].
  const CappedResponse({
    required this.statusCode,
    required this.headers,
    required this.body,
    this.truncated = false,
  });

  /// The HTTP status.
  final int statusCode;

  /// The response headers, names in lowercase.
  final Map<String, String> headers;

  /// The body bytes, at most the cap they were read with.
  final Uint8List body;

  /// True when a non-2xx body was cut at errorCap (the status stays meaningful).
  final bool truncated;

  /// True for a 2xx status.
  bool get isSuccess => statusCode >= 200 && statusCode < 300;
}

/// A 2xx body longer than its cap. Installations maps it to `invalid-response`.
final class CapExceededException implements Exception {
  /// The body was longer than [cap] bytes.
  const CapExceededException(this.cap);

  /// The cap in bytes.
  final int cap;

  @override
  String toString() =>
      'CapExceededException: the body is longer than $cap bytes';
}

/// Sends the request [build] makes and reads its body with caps.
///
/// Builds the request with an abort future (so it can be an `AbortableRequest`), sets followRedirects
/// to false, sends it with [deadline], and reads the body: a 2xx body past [successCap] aborts and throws
/// [CapExceededException]; a non-2xx body is cut at [errorCap] and returned with truncated = true. Past
/// the deadline it aborts and throws [TimeoutException].
Future<CappedResponse> sendCapped(
  http.Client client,
  http.BaseRequest Function(Future<void> abort) build, {
  required int successCap,
  required int errorCap,
  required Duration deadline,
}) async {
  final Completer<void> abort = Completer<void>();
  final _CappedReader reader = _CappedReader(
    abort,
    successCap: successCap,
    errorCap: errorCap,
  );
  final Timer timer = Timer(deadline, () {
    reader.fail(
      TimeoutException('The request took longer than its deadline', deadline),
      StackTrace.current,
    );
  });
  try {
    final http.BaseRequest request = build(abort.future)
      ..followRedirects = false;
    unawaited(client.send(request).then(reader.start, onError: reader.fail));
    return await reader.result.future;
  } finally {
    timer.cancel();
  }
}

/// Reads one response body against the caps of [sendCapped] and completes [result] once.
final class _CappedReader {
  _CappedReader(
    this._abort, {
    required this.successCap,
    required this.errorCap,
  });

  final Completer<void> _abort;
  final int successCap;
  final int errorCap;
  final Completer<CappedResponse> result = Completer<CappedResponse>();
  final BytesBuilder _builder = BytesBuilder(copy: false);
  StreamSubscription<List<int>>? _subscription;
  http.StreamedResponse? _response;

  void start(http.StreamedResponse response) {
    if (result.isCompleted) {
      unawaited(response.stream.listen(null).cancel());
      return;
    }
    _response = response;
    _subscription = response.stream.listen(
      _onChunk,
      onError: fail,
      onDone: () => _complete(truncated: false),
      cancelOnError: true,
    );
  }

  bool get _success {
    final int status = _response!.statusCode;
    return status >= 200 && status < 300;
  }

  void _onChunk(List<int> chunk) {
    if (result.isCompleted) {
      return;
    }
    final int cap = _success ? successCap : errorCap;
    final int room = cap - _builder.length;
    if (chunk.length <= room) {
      _builder.add(chunk);
      return;
    }
    if (_success) {
      fail(CapExceededException(successCap), StackTrace.current);
      return;
    }
    _builder.add(chunk.sublist(0, room));
    _stop();
    _complete(truncated: true);
  }

  void _complete({required bool truncated}) {
    if (result.isCompleted) {
      return;
    }
    final http.StreamedResponse response = _response!;
    result.complete(
      CappedResponse(
        statusCode: response.statusCode,
        headers: response.headers,
        body: _builder.takeBytes(),
        truncated: truncated,
      ),
    );
  }

  /// Completes [result] with [error] unless it is already complete, then aborts the request. The first
  /// failure wins: the deadline's timeout is recorded before the abort, so the failure the abort causes
  /// later is ignored.
  void fail(Object error, [StackTrace? stackTrace]) {
    if (!result.isCompleted) {
      result.completeError(error, stackTrace);
    }
    _stop();
  }

  void _stop() {
    if (!_abort.isCompleted) {
      _abort.complete();
    }
    final StreamSubscription<List<int>>? subscription = _subscription;
    _subscription = null;
    if (subscription != null) {
      unawaited(subscription.cancel());
    }
  }
}
