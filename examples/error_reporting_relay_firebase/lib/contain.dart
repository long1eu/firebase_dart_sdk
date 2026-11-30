import 'dart:async';

import 'package:shelf/shelf.dart';

import 'build_id.dart';

/// [inner] in one error zone of its own, for all requests.
///
/// The runtime runs each request in its own error zone and logs the text of what is thrown there. Here an error
/// becomes 503 (which the clients of the relays keep and retry), and only its type reaches [log]: the text could
/// hold a URL with a secret. One zone for all, because the requests share futures (a fetch of public keys, an
/// access token), and an error of a future never crosses into another error zone: the second request would hang.
///
/// The answer carries the build id.
Handler contain(Handler inner, {required void Function(String message) log}) {
  final Zone zone = Zone.current.fork(
    specification: ZoneSpecification(
      handleUncaughtError:
          (Zone self, ZoneDelegate parent, Zone zone, Object e, StackTrace _) =>
              log('uncaught error (${e.runtimeType})'),
    ),
  );
  return (Request request) {
    // Completed with a value only, never an error.
    final Completer<Response> answer = Completer<Response>();
    zone.run(() async {
      Response response;
      try {
        response = await inner(request);
      } on Object catch (e) {
        log('the relay failed (${e.runtimeType})');
        response = Response(
          503,
          headers: <String, String>{'retry-after': '60', 'connection': 'close'},
        );
      }
      answer.complete(
        response.change(headers: <String, String>{'x-build': buildId}),
      );
    });
    return answer.future;
  };
}
