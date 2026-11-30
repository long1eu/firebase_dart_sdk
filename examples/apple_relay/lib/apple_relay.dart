/// The reference relay of Sign in with Apple for `AppleWebFlow` of `package:secure_flow`.
///
/// Apple posts its answer (`form_post`) only to an `https` URL on a registered domain. This relay
/// receives it there and answers with a page whose form, submitted at once by a script (or by a
/// button), posts the same fields to the app's one-shot listener at `http://127.0.0.1:<port>/<path>`.
/// The port and the path come from the `state`, which `AppleWebFlow` makes as
/// `<port>.<path>.<secret>`.
///
/// Its rules (the README of `secure_flow` lists them for anyone who writes their own relay):
///
/// 1. Only `POST <path>` (`response_mode=form_post`, which `AppleWebFlow` always asks for) with
///    `application/x-www-form-urlencoded` and at most 64 KiB of body. Any other method gets a 405,
///    another path a 404, with the same headers and no echo of the request. The body has 30 seconds
///    to arrive (408), and a refusal does not wait for it longer than 2.
/// 2. `state` must match `^(\d{4,5})\.([A-Za-z0-9_-]{43})\.([A-Za-z0-9_-]{43})$`, the port from
///    1024 to 65535.
/// 3. The target is always `http://127.0.0.1:<port>/<path>`: nothing of the request but the checked
///    state chooses it, so there is no open redirect.
/// 4. The page forwards exactly `state` (the secret only), `id_token`, `code`, `user` and `error`,
///    each escaped for an HTML attribute. CSP with hashes, `no-store`, no framing. The page with
///    the form sends `Referrer-Policy: origin`, so that the browser puts the relay's origin in the
///    `Origin` header of the form (under `no-referrer` it would send `null`, which the app
///    refuses); every other page sends `no-referrer`.
/// 5. Nothing is stored and nothing is logged: no body, no field, no token.
/// 6. An `id_token` is checked before anything is forwarded (on by default): its RS256 signature
///    against Apple's keys (`verifyRs256Jwt` of `package:secure_flow/crypto.dart`), `iss`, `aud`
///    (the Services ID) and `exp` (60 seconds of skew). An answer with only `error` is forwarded
///    without a token.
///
/// Host it on an origin of its own: the app's listener takes forms from this origin.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:shelf/shelf.dart';

import 'src/relay.dart';

export 'src/relay.dart';

/// How long the body may take to arrive, however steadily it does: 30 seconds, as the app's listener gives it. A
/// form of 4 KiB (Apple's is smaller) then needs 140 bytes a second.
const Duration defaultBodyTimeout = Duration(seconds: 30);

/// How long the body of a request that is refused anyway is still read (and dropped) before the refusal: 2
/// seconds. A client that sends all of it in that time always gets the refusal.
const Duration defaultRefusalGrace = Duration(seconds: 2);

/// The relay as a handler: [answerApple], and how long a body is waited for, accepted ([bodyTimeout]) or refused
/// ([refusalGrace]). [keys] are Apple's keys (made with [client], or a new `http.Client`, when null); [now] is the clock
/// of the `exp` check.
Handler relayHandler(
  RelayConfig config, {
  AppleKeys? keys,
  http.Client? client,
  DateTime Function()? now,
  Duration bodyTimeout = defaultBodyTimeout,
  Duration refusalGrace = defaultRefusalGrace,
}) {
  final AppleKeys appleKeys = keys ?? AppleKeys(client ?? http.Client());
  return (Request request) async {
    final String path = '/${request.url.path}';
    final RelayPage? refusal = refuseHead(
      config,
      method: request.method,
      path: path,
      headers: request.headersAll,
    );
    final Completer<void> ended = Completer<void>();
    final Uint8List body;
    try {
      body = await _receive(
        request,
        refusal == null ? bodyTimeout : refusalGrace,
        ended,
      );
    } on _BodyFailure catch (failure) {
      return _linger(
        refusal ??
            relayProblem(switch (failure) {
              _BodyFailure.tooLarge => 413,
              _BodyFailure.late => 408,
              _BodyFailure.broken => 400,
            }),
        ended.future,
        refusalGrace,
      );
    }
    return _response(
      refusal ??
          await answerApple(
            config,
            keys: appleKeys,
            now: now ?? DateTime.now,
            method: request.method,
            path: path,
            headers: request.headersAll,
            query: request.url.query,
            body: body,
          ),
    );
  };
}

Response _response(RelayPage page) => Response(
  page.status,
  body: page.html,
  headers: <String, String>{
    ...RelayPage.constantHeaders,
    'content-security-policy': page.contentSecurityPolicy,
    'referrer-policy': page.referrerPolicy,
  },
);

/// Why a body was not received.
enum _BodyFailure implements Exception { tooLarge, late, broken }

/// The body of [request], or a [_BodyFailure] when it does not end within [limit], breaks off, or passes
/// [maxBodyBytes].
///
/// The body is listened to and never cancelled, whatever becomes of the request, and that is what lets an answer
/// reach a client that withholds it: `dart:io` first drains a body nobody listens to, with no time limit, and
/// destroys the connection, unanswered, of one whose subscription is cancelled. Having answered, it closes a
/// connection whose body did not end.
/// [ended] completes when the body ended or broke off, however late.
Future<Uint8List> _receive(
  Request request,
  Duration limit,
  Completer<void> ended,
) {
  final Completer<Uint8List> result = Completer<Uint8List>();
  // Copied: dart:io emits a body in views that keep the whole socket read alive, and a read can be nearly all chunk
  // extensions, which no limit counts. Null once the body failed: nothing more of it is read or kept.
  BytesBuilder? bytes = BytesBuilder();
  late final Timer timer;
  void fail(_BodyFailure reason) {
    timer.cancel();
    bytes = null;
    if (!result.isCompleted) {
      result.completeError(reason);
    }
  }

  void end() {
    if (!ended.isCompleted) {
      ended.complete();
    }
  }

  timer = Timer(limit, () => fail(_BodyFailure.late));
  request.read().listen(
    (List<int> chunk) {
      final BytesBuilder? kept = bytes;
      if (kept == null) {
        return;
      }
      kept.add(chunk);
      if (kept.length > maxBodyBytes) {
        fail(_BodyFailure.tooLarge);
      }
    },
    onError: (_) {
      end();
      fail(_BodyFailure.broken);
    },
    onDone: () {
      end();
      final BytesBuilder? kept = bytes;
      timer.cancel();
      if (kept != null) {
        result.complete(kept.takeBytes());
      }
    },
  );
  return result.future;
}

/// [page], written at once and whole, with the connection open for up to [grace] after it while the client still
/// sends: to close a socket with unread bytes resets it, and the reset can overtake the answer.
Response _linger(RelayPage page, Future<void> ended, Duration grace) {
  final Uint8List html = utf8.encode(page.html);
  Stream<List<int>> body() async* {
    yield html;
    await ended.timeout(grace, onTimeout: () {});
  }

  // It keeps the content-length of the answer.
  return _response(page).change(
    body: body(),
    // Written when it is yielded, not when the stream ends.
    context: const <String, Object>{'shelf.io.buffer_output': false},
  );
}
