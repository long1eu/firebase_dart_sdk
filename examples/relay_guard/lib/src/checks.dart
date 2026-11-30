import 'dart:convert';
import 'dart:io' show InternetAddress, InternetAddressType;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http_parser/http_parser.dart';

import 'caller.dart';

/// What a request is refused with. [reason] is for the log, never for the caller.
final class Refusal {
  /// A refusal with [status].
  const Refusal(this.status, {this.reason, this.retryAfterSeconds, this.allow});

  /// The status of the answer.
  final int status;

  /// Why. It may hold what the caller sent.
  final String? reason;

  /// `Retry-After`.
  final int? retryAfterSeconds;

  /// `Allow`, of a 405.
  final String? allow;
}

/// The tokens of a request, not checked yet. Null where none was sent.
typedef Tokens = ({String? appCheck, String? idToken});

/// The checks of `relayGuard`, as functions of the method, path, headers, caller and body alone: no stream, no
/// timer, no clock and no server. Whoever drives them asks, in this order, and stops at the first refusal:
/// [head]; the verifier, for each token there is (what it throws goes to [notVerified]); [admit]; and, once the
/// body is whole, [body].
final class GuardChecks {
  /// The checks, with limits that count in this object.
  GuardChecks({
    this.path,
    this.requireAppCheck = true,
    this.requireUser = false,
    this.maxBodyBytes = 64 * 1024,
    this.maxPerCallerPerMinute = 60,
    this.maxPerAppPerMinute = 3000,
    this.maxPerMinute = 10000,
  });

  /// The only path that is let through, or null for any.
  final String? path;

  /// Whether an App Check token must be there.
  final bool requireAppCheck;

  /// Whether an ID token must be there.
  final bool requireUser;

  /// The most bytes of a body.
  final int maxBodyBytes;

  /// Per App Check token, per user, and per address without an App Check token.
  final int maxPerCallerPerMinute;

  /// Per app id.
  final int maxPerAppPerMinute;

  /// In all.
  final int maxPerMinute;

  final _RateLimit _limit = _RateLimit();

  /// The tokens, or what the head alone is refused for. The names of [headers] are in lower case; a header that
  /// was sent more than once has all its values, so that two tokens are never taken for none.
  ({Tokens? tokens, Refusal? refusal}) head({
    required String method,
    required String path,
    required Map<String, List<String>> headers,
    int? contentLength,
  }) {
    ({Tokens? tokens, Refusal? refusal}) refuse(
      int status, {
      String? reason,
      String? allow,
    }) =>
        (tokens: null, refusal: Refusal(status, reason: reason, allow: allow));
    if (this.path != null && path != this.path) {
      return refuse(404);
    }
    if (method != 'POST') {
      return refuse(405, allow: 'POST');
    }
    if (_mimeType(headers['content-type']) != 'application/json') {
      return refuse(415);
    }
    if (contentLength != null && contentLength > maxBodyBytes) {
      return refuse(413);
    }
    String? value(String name) {
      final String? all = headers[name]?.join(', ');
      return all == null || all.isEmpty ? null : all;
    }

    final String? appCheck = value('x-firebase-appcheck');
    if (appCheck == null && requireAppCheck) {
      return refuse(401, reason: 'refused: no App Check token');
    }
    final String? authorization = value('authorization');
    if (authorization == null && requireUser) {
      return refuse(401, reason: 'refused: no ID token');
    }
    if (authorization != null && !authorization.startsWith('Bearer ')) {
      return refuse(
        401,
        reason: 'refused: the Authorization header is not a bearer token',
      );
    }
    return (
      tokens: (appCheck: appCheck, idToken: authorization?.substring(7)),
      refusal: null,
    );
  }

  /// What a request is refused with when the verifier threw [error].
  Refusal notVerified(Object error) => error is CallerRejected
      ? Refusal(401, reason: 'refused: ${error.reason}')
      : Refusal(
          503,
          reason: 'could not check the tokens (${error.runtimeType})',
          retryAfterSeconds: 30,
        );

  /// Counts a request of [caller], whose tokens were checked, or says that a limit is reached. [address] counts
  /// only where there is no App Check token.
  Refusal? admit(
    Caller caller,
    Tokens tokens, {
    required DateTime now,
    InternetAddress? address,
  }) {
    final String? appCheck = tokens.appCheck;
    final String? full = _limit.admit(<(String, int)>[
      ('all', maxPerMinute),
      if (caller.appId != null) ('app:${caller.appId}', maxPerAppPerMinute),
      if (appCheck != null) ('token:${_hash(appCheck)}', maxPerCallerPerMinute),
      if (caller.uid != null) ('user:${caller.uid}', maxPerCallerPerMinute),
      if (appCheck == null) ('addr:${_key(address)}', maxPerCallerPerMinute),
    ], now);
    return full == null
        ? null
        : Refusal(429, reason: 'rate limited: $full', retryAfterSeconds: 60);
  }

  /// What a whole body is refused for.
  Refusal? body(Uint8List bytes) =>
      bytes.length > maxBodyBytes ? const Refusal(413) : null;

  static String? _mimeType(List<String>? values) {
    if (values == null) {
      return null;
    }
    try {
      return MediaType.parse(values.join(', ')).mimeType;
    } on FormatException {
      return null;
    }
  }
}

/// A short, stable name for a token in a rate-limit key and in the log, without the token itself.
String _hash(String token) =>
    sha256.convert(utf8.encode(token)).toString().substring(0, 32);

String _key(InternetAddress? address) {
  if (address == null) {
    return 'unknown';
  }
  if (address.type == InternetAddressType.IPv6) {
    // One host usually has a whole /64.
    return address.rawAddress
        .sublist(0, 8)
        .map((int b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
  }
  return address.address;
}

/// Fixed one-minute windows per key, at most [_maxKeys] keys. When the table is full, expired windows are
/// removed (at most every ten seconds); if it is still full, requests that need a new key are refused.
final class _RateLimit {
  final Map<String, _Window> _windows = <String, _Window>{};
  DateTime? _prunedAt;
  static const int _maxKeys = 100000;
  static const Duration _window = Duration(minutes: 1);

  /// Admits a request that counts against every bucket, or returns the key of a full one (nothing is counted
  /// then).
  String? admit(List<(String, int)> buckets, DateTime now) {
    final List<_Window> windows = <_Window>[];
    for (final (String key, int max) in buckets) {
      _Window? window = _windows[key];
      if (window != null && !now.isBefore(window.start.add(_window))) {
        window
          ..start = now
          ..count = 0;
      }
      if (window == null) {
        if (_windows.length >= _maxKeys) {
          _prune(now);
          if (_windows.length >= _maxKeys) {
            return key;
          }
        }
        window = _windows[key] = _Window(now);
      }
      if (window.count >= max) {
        return key;
      }
      windows.add(window);
    }
    for (final _Window window in windows) {
      window.count++;
    }
    return null;
  }

  void _prune(DateTime now) {
    final DateTime? last = _prunedAt;
    if (last != null && now.isBefore(last.add(const Duration(seconds: 10)))) {
      return;
    }
    _prunedAt = now;
    _windows.removeWhere(
      (String _, _Window w) => !now.isBefore(w.start.add(_window)),
    );
  }
}

final class _Window {
  _Window(this.start);

  DateTime start;
  int count = 0;
}
