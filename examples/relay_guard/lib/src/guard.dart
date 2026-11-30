import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:shelf/shelf.dart';

import 'caller.dart';
import 'checks.dart';

const String _callerKey = 'relay_guard.caller';
const String _bodyKey = 'relay_guard.body';

/// The [Caller] that [relayGuard] proved for [request].
Caller callerOf(Request request) => request.context[_callerKey]! as Caller;

/// The body that [relayGuard] read for [request] (at most its `maxBodyBytes`).
Uint8List bodyOf(Request request) => request.context[_bodyKey]! as Uint8List;

/// Reads the body of a request for [relayGuard], whole, or says with which status it is refused.
typedef BodyReader =
    Future<({Uint8List? bytes, int? refusal})> Function(Request request);

/// Middleware that refuses a request unless it is a `POST` of JSON of at most [maxBodyBytes], to [path] when
/// given, with the tokens [verifier] accepts, within the rate limits. See the library documentation.
///
/// With [readBody] the server reads the body, under its own limits: the guard does not touch the stream of the
/// request and has no deadline, and [bodyTimeout] is not used. Still only after the tokens and the rate limits.
///
/// Answers, with no detail for the caller (the reason goes to [log]) and `Connection: close`:
///
/// | Status | When |
/// | --- | --- |
/// | 404 | not [path] |
/// | 405 | not a `POST` |
/// | 415 | not `application/json` |
/// | 413 | the body is larger than [maxBodyBytes] |
/// | 408 | the body did not arrive within [bodyTimeout] |
/// | 400 | the body broke off |
/// | 401 | a token is missing or not valid |
/// | 429 | a rate limit was reached (with `Retry-After: 60`) |
/// | 503 | the verifier could not check a token (the keys could not be fetched; with `Retry-After: 30`) |
///
/// Rate limits, each a window of one minute, all of which must have room:
///
/// * [maxPerCallerPerMinute] per App Check token and per user (both apply when both are present), so a caller
///   cannot multiply its budget with many accounts;
/// * [maxPerAppPerMinute] per app id;
/// * [maxPerMinute] for everything this middleware sees;
/// * without an App Check token (only with `requireAppCheck: false`), [maxPerCallerPerMinute] per address.
///   Behind a proxy (Cloud Run's front end, a load balancer) the address of the connection is the proxy's: set
///   [trustedProxyHops] to the number of proxies that append to `X-Forwarded-For`, and the address is read from
///   that many entries from the right. IPv6 addresses count per /64.
///
/// The limits are per process: with several instances each counts on its own. [clock] is for tests.
Middleware relayGuard({
  required CallerVerifier verifier,
  String? path,
  bool requireAppCheck = true,
  bool requireUser = false,
  int maxBodyBytes = 64 * 1024,
  Duration bodyTimeout = const Duration(seconds: 10),
  int maxPerCallerPerMinute = 60,
  int maxPerAppPerMinute = 3000,
  int maxPerMinute = 10000,
  int trustedProxyHops = 0,
  BodyReader? readBody,
  DateTime Function()? clock,
  void Function(String message)? log,
}) {
  final GuardChecks checks = GuardChecks(
    path: path,
    requireAppCheck: requireAppCheck,
    requireUser: requireUser,
    maxBodyBytes: maxBodyBytes,
    maxPerCallerPerMinute: maxPerCallerPerMinute,
    maxPerAppPerMinute: maxPerAppPerMinute,
    maxPerMinute: maxPerMinute,
  );
  final DateTime Function() now = clock ?? DateTime.now;
  final void Function(String) note = log ?? (_) {};
  Response refuse(Refusal refusal) {
    final String? reason = refusal.reason;
    if (reason != null) {
      note(reason);
    }
    return Response(
      refusal.status,
      headers: <String, String>{
        'retry-after': ?refusal.retryAfterSeconds?.toString(),
        'allow': ?refusal.allow,
        'connection': 'close',
      },
    );
  }

  return (Handler inner) => (Request request) async {
    final (:Tokens? tokens, refusal: Refusal? ofHead) = checks.head(
      method: request.method,
      path: request.url.path,
      headers: request.headersAll,
      contentLength: request.contentLength,
    );
    if (tokens == null) {
      return refuse(ofHead!);
    }
    final Caller caller;
    try {
      caller = Caller(
        appId: tokens.appCheck == null
            ? null
            : await verifier.appIdOf(tokens.appCheck!),
        uid: tokens.idToken == null
            ? null
            : await verifier.uidOf(tokens.idToken!),
      );
    } on Object catch (e) {
      return refuse(checks.notVerified(e));
    }
    final Refusal? full = checks.admit(
      caller,
      tokens,
      now: now(),
      address: _address(request, trustedProxyHops),
    );
    if (full != null) {
      return refuse(full);
    }

    final Uint8List? body;
    try {
      if (readBody != null) {
        final (:Uint8List? bytes, :int? refusal) = await readBody(request);
        if (refusal != null) {
          note('the body was refused ($refusal)');
          return refuse(Refusal(refusal));
        }
        body = bytes;
      } else {
        body = await _read(request, maxBodyBytes).timeout(bodyTimeout);
      }
    } on TimeoutException {
      note('the body did not arrive in time');
      return refuse(const Refusal(408));
    } on Object catch (e) {
      note('the body broke off (${e.runtimeType})');
      return refuse(const Refusal(400));
    }
    final Refusal? ofBody = body == null
        ? const Refusal(413)
        : checks.body(body);
    if (ofBody != null) {
      return refuse(ofBody);
    }
    return inner(
      request.change(
        context: <String, Object>{_callerKey: caller, _bodyKey: body!},
      ),
    );
  };
}

/// The body, or null when it passes [max] bytes.
Future<Uint8List?> _read(Request request, int max) async {
  final BytesBuilder builder = BytesBuilder(copy: false);
  await for (final List<int> chunk in request.read()) {
    builder.add(chunk);
    if (builder.length > max) {
      return null;
    }
  }
  return builder.takeBytes();
}

InternetAddress? _address(Request request, int trustedProxyHops) {
  String? address;
  if (trustedProxyHops > 0) {
    final List<String> hops = (request.headers['x-forwarded-for'] ?? '')
        .split(',')
        .map((String hop) => hop.trim())
        .where((String hop) => hop.isNotEmpty)
        .toList();
    if (hops.length >= trustedProxyHops) {
      address = hops[hops.length - trustedProxyHops];
    }
  } else {
    final Object? info = request.context['shelf.io.connection_info'];
    if (info is HttpConnectionInfo) {
      address = info.remoteAddress.address;
    }
  }
  return address == null ? null : InternetAddress.tryParse(address);
}
