import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:secure_flow/secure_flow.dart';
import 'package:secure_flow_flutter/src/provider_app_exception.dart';

/// The method channel of one provider app (`secure_flow_flutter/<provider>`), with what every
/// presenter of this package does around it: one sign-in at a time, a generation that ties each
/// native request and its cancel to one sign-in, the cancel of an abandoned sign-in, and the
/// mapping of native errors ([providerAppFailure]).
///
/// The native side of a channel answers `signIn` (with the presenter's arguments and an integer
/// `generation`) and `cancel` (with the `generation` to cancel), and fails with the codes that
/// [providerAppFailure] reads.
final class ProviderAppChannel {
  /// A channel for the sign-ins of [providerId]. [cancelledMessage] is the message of the
  /// [SecureFlowCancelled] for a cancel by the person, [unavailableMessage] that of the
  /// [SecureFlowRefused] when the native side reports the provider as unavailable.
  ProviderAppChannel(
    this.providerId,
    this.channel, {
    required this.cancelledMessage,
    required this.unavailableMessage,
  });

  /// The Firebase provider id of the sign-ins.
  final String providerId;

  /// The method channel to the native side.
  final MethodChannel channel;

  /// The message of a cancel by the person.
  final String cancelledMessage;

  /// The message of a refusal by the native side (`unavailable`).
  final String unavailableMessage;

  int _generation = 0;

  /// The sign-in the native side is answering, or null.
  _Attempt? _pending;

  /// Whether a sign-in is waiting for the native side.
  bool get isBusy => _pending != null;

  /// Calls `signIn` with [arguments] and the generation of this sign-in, and returns the native
  /// answer. Fails with [ProviderAppFailureReason.busy] while another sign-in is pending; cancels
  /// the native sign-in when [OAuthAppRequest.abandoned] of [request] completes first.
  Future<Map<Object?, Object?>?> signIn(
    OAuthAppRequest request,
    Map<String, Object> arguments,
  ) async {
    if (_pending != null) {
      throw ProviderAppSignInException(
        providerId,
        ProviderAppFailureReason.busy,
      );
    }
    final _Attempt attempt = _Attempt(++_generation);
    _pending = attempt;
    unawaited(request.abandoned?.then((_) => _cancel(attempt)));
    try {
      return await channel.invokeMapMethod<Object?, Object?>(
        'signIn',
        <String, Object>{...arguments, 'generation': attempt.generation},
      );
    } on PlatformException catch (e) {
      throw providerAppFailure(
        providerId,
        e,
        cancelledMessage: cancelledMessage,
        unavailableMessage: unavailableMessage,
      );
    } on MissingPluginException {
      throw ProviderAppSignInException(
        providerId,
        ProviderAppFailureReason.missingPlugin,
      );
    } finally {
      if (identical(_pending, attempt)) {
        _pending = null;
      }
    }
  }

  /// Cancels the sign-in in progress, if any: its [signIn] then fails with a
  /// [SecureFlowCancelled], unless the native answer was already on its way, which is kept.
  Future<void> cancelPending() async {
    final _Attempt? attempt = _pending;
    if (attempt != null) {
      await _cancel(attempt);
    }
  }

  Future<void> _cancel(_Attempt attempt) async {
    if (!identical(_pending, attempt)) {
      return; // answered already: nothing to cancel, and the result stands
    }
    _pending = null;
    try {
      await channel.invokeMethod<void>('cancel', <String, Object>{
        'generation': attempt.generation,
      });
    } on PlatformException {
      // Nothing to do: the sign-in is no longer this presenter's.
    } on MissingPluginException {
      // Same.
    }
  }
}

/// One sign-in of a channel; its generation goes to the native side, which ties its request and a
/// cancel to it.
final class _Attempt {
  _Attempt(this.generation);

  final int generation;
}

/// The error for a native failure [e] of a sign-in with [providerId]. Only the code and an integer
/// `nativeCode` of the details are read: the native message and other details are never forwarded.
///
/// `canceled` is a [SecureFlowCancelled] with [cancelledMessage], `unavailable` a
/// [SecureFlowRefused] with [unavailableMessage]; `busy`, `noWindow`, `invalidRequest`,
/// `invalidResponse`, `notHandled`, `failed` and `notInteractive` are a
/// [ProviderAppSignInException] with that reason, and any other code one with
/// [ProviderAppFailureReason.unknown] (never a cancel).
Exception providerAppFailure(
  String providerId,
  PlatformException e, {
  required String cancelledMessage,
  required String unavailableMessage,
}) {
  final Object? details = e.details;
  final Object? native = details is Map ? details['nativeCode'] : null;
  final int? nativeCode = native is int ? native : null;
  ProviderAppSignInException failure(
    ProviderAppFailureReason reason, {
    bool withCode = true,
  }) => ProviderAppSignInException(
    providerId,
    reason,
    nativeCode: withCode ? nativeCode : null,
  );
  return switch (e.code) {
    'canceled' => SecureFlowCancelled(cancelledMessage),
    'unavailable' => SecureFlowRefused(unavailableMessage),
    'busy' => failure(ProviderAppFailureReason.busy, withCode: false),
    'noWindow' => failure(ProviderAppFailureReason.noWindow, withCode: false),
    'invalidRequest' => failure(
      ProviderAppFailureReason.invalidRequest,
      withCode: false,
    ),
    'invalidResponse' => failure(ProviderAppFailureReason.invalidResponse),
    'notHandled' => failure(ProviderAppFailureReason.notHandled),
    'failed' => failure(ProviderAppFailureReason.failed),
    'notInteractive' => failure(ProviderAppFailureReason.notInteractive),
    _ => failure(ProviderAppFailureReason.unknown),
  };
}

final RegExp _sha256Hex = RegExp(r'^[0-9a-f]{64}$');

/// The hashed nonce of [request]: 64 lowercase hex digits and, when the request has a raw nonce,
/// its SHA-256. Throws a [ProviderAppSignInException] with
/// [ProviderAppFailureReason.invalidRequest] otherwise (no hashed nonce, or a raw nonce passed in
/// its place).
String checkedHashedNonce(String providerId, OAuthAppRequest request) {
  final String? hashedNonce = request.hashedNonce;
  final String? rawNonce = request.rawNonce;
  if (hashedNonce == null ||
      !_sha256Hex.hasMatch(hashedNonce) ||
      (rawNonce != null &&
          sha256.convert(utf8.encode(rawNonce)).toString() != hashedNonce)) {
    throw ProviderAppSignInException(
      providerId,
      ProviderAppFailureReason.invalidRequest,
    );
  }
  return hashedNonce;
}

/// [idToken] once its unverified `nonce` claim was checked to be [hashedNonce]. Throws a
/// [ProviderAppSignInException] with [ProviderAppFailureReason.invalidResponse] when it is not a
/// non-empty JWT, and with [ProviderAppFailureReason.nonceMismatch] when the claim differs. The
/// signature is Firebase's to check.
String checkedIdToken(String providerId, Object? idToken, String hashedNonce) {
  if (idToken is! String || idToken.isEmpty) {
    throw ProviderAppSignInException(
      providerId,
      ProviderAppFailureReason.invalidResponse,
    );
  }
  final Map<String, Object?>? claims = _claimsOf(idToken);
  if (claims == null) {
    throw ProviderAppSignInException(
      providerId,
      ProviderAppFailureReason.invalidResponse,
    );
  }
  if (claims['nonce'] != hashedNonce) {
    throw ProviderAppSignInException(
      providerId,
      ProviderAppFailureReason.nonceMismatch,
    );
  }
  return idToken;
}

/// The claims of the JWT [token], unverified, or null when it is not a JWT.
Map<String, Object?>? _claimsOf(String token) {
  final List<String> parts = token.split('.');
  if (parts.length != 3) {
    return null;
  }
  try {
    final Object? claims = jsonDecode(
      utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
    );
    return claims is Map<String, Object?> ? claims : null;
  } on FormatException {
    return null;
  }
}
