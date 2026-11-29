import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:secure_flow/secure_flow.dart';
import 'package:secure_flow_flutter/src/provider_app_exception.dart';
import 'package:secure_flow_flutter/src/provider_app_messages.dart';

/// The method channel of one provider app (`secure_flow_flutter/<provider>`), with what every
/// presenter of this package does around it: one sign-in at a time, a generation that ties each
/// native request and its cancel to one sign-in, the cancel of an abandoned sign-in, the mapping
/// of native errors ([failureOf]) and the nonce checks before and after the native call
/// ([checkedHashedNonce], [checkedIdToken]).
///
/// The native side of a channel answers `signIn` (with the presenter's arguments and an integer
/// `generation`) and `cancel` (with the `generation` to cancel), and fails with the codes that
/// [failureOf] reads. Its answer to `cancel` should come once the native request is done
/// (its sheet closed), or at once when it cannot close it: a new sign-in waits for it (up to
/// [cancelWait]) instead of meeting a native `busy`. See the generation contract in
/// `package:secure_flow_flutter/provider_app.dart`.
final class ProviderAppChannel {
  /// A channel for the sign-ins of [providerId] over [channel], with the user-facing [messages] of
  /// the errors it makes. Each presenter makes its own: the generations are per object.
  ProviderAppChannel(this.providerId, this.channel, {required this.messages});

  /// How long a cancel waits for the native answer, and so how long a new sign-in of the same
  /// presenter waits for the cancel of its previous one. The wait is per presenter (each has its
  /// own channel object). When it runs out (the native side never reported the sheet gone),
  /// [cancelPending] completes all the same and the sign-in counts as released here; the native
  /// side may still answer `busy` until its sheet is gone, as on iOS 15.
  static const Duration cancelWait = Duration(seconds: 2);

  /// The last generation given out by this channel. It starts at a random value from a secure
  /// source, in a range of 2^30, so that a hot restart, which makes a new channel while the native
  /// side keeps its request, is unlikely to reuse the number of a native request that is still
  /// alive. The range leaves 2^30 sign-ins of room below 2^31: the standard codec sends a larger
  /// number as a 64-bit Long, which the native side (`as? Int` on Android) would not read.
  int _generation = Random.secure().nextInt(1 << 30);

  /// The Firebase provider id of the sign-ins.
  final String providerId;

  /// The method channel to the native side.
  final MethodChannel channel;

  /// The messages of the errors this channel makes.
  final ProviderAppMessages messages;

  /// The cancels whose native answer has not come yet: every one of them, not only the last. A
  /// cancel of a sign-in that never reached the native side is answered at once, and must not hide
  /// an earlier cancel whose sheet is still closing.
  final Set<Future<void>> _cancelling = <Future<void>>{};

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
      if (_cancelling.isNotEmpty) {
        // Earlier sign-ins are being cancelled: wait until their sheets are gone (iOS 16+), so
        // that the native side does not answer busy. Each cancel is bounded by cancelWait.
        await Future.wait<void>(
          _cancelling.toList(),
        ).timeout(cancelWait, onTimeout: () => const <void>[]);
        if (!identical(_pending, attempt)) {
          throw SecureFlowCancelled(messages.appCancelled);
        }
      }
      return await channel.invokeMapMethod<Object?, Object?>(
        'signIn',
        <String, Object>{...arguments, 'generation': attempt.generation},
      );
    } on PlatformException catch (e) {
      throw failureOf(e);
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
    final Future<void> cancelling = _cancelNative(attempt.generation);
    _cancelling.add(cancelling);
    try {
      await cancelling;
    } finally {
      _cancelling.remove(cancelling);
    }
  }

  Future<void> _cancelNative(int generation) async {
    try {
      await channel
          .invokeMethod<void>('cancel', <String, Object>{
            'generation': generation,
          })
          .timeout(cancelWait);
    } on TimeoutException {
      // The native side did not report the sheet gone in time: released here all the same.
    } on PlatformException {
      // Nothing to do: the sign-in is no longer this presenter's.
    } on MissingPluginException {
      // Same.
    }
  }

  /// The error for a native failure [e] of a sign-in with [providerId]. Only the code and an integer
  /// `nativeCode` of the details are read: the native message and other details are never forwarded.
  ///
  /// `canceled` (the person) is a [SecureFlowCancelled] with [ProviderAppMessages.cancelled], `appCanceled` (the
  /// app, through a `cancel`) one with [ProviderAppMessages.appCancelled], `unavailable` a [SecureFlowRefused]
  /// with [ProviderAppMessages.unavailable]; `busy`, `noWindow`, `invalidRequest`,
  /// `invalidResponse`, `notHandled`, `failed` and `notInteractive` are a
  /// [ProviderAppSignInException] with that reason, and any other code one with
  /// [ProviderAppFailureReason.unknown] (never a cancel).
  Exception failureOf(PlatformException e) {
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
      'canceled' => SecureFlowCancelled(messages.cancelled),
      'appCanceled' => SecureFlowCancelled(messages.appCancelled),
      'unavailable' => SecureFlowRefused(messages.unavailable),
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

  /// The hashed nonce of [request]: 64 lowercase hex digits and, when the request has a raw nonce,
  /// its SHA-256. Throws a [ProviderAppSignInException] with
  /// [ProviderAppFailureReason.invalidRequest] otherwise (no hashed nonce, or a raw nonce passed in
  /// its place).
  String checkedHashedNonce(OAuthAppRequest request) {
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
  String checkedIdToken(Object? idToken, String hashedNonce) {
    if (idToken is! String || idToken.isEmpty) {
      throw ProviderAppSignInException(
        providerId,
        ProviderAppFailureReason.invalidResponse,
      );
    }
    final Map<String, Object?>? claims = unverifiedClaimsOf(idToken);
    if (claims == null) {
      throw ProviderAppSignInException(
        providerId,
        ProviderAppFailureReason.invalidResponse,
      );
    }
    final Object? nonce = claims['nonce'];
    if (nonce is! String || !_constantTimeEquals(nonce, hashedNonce)) {
      throw ProviderAppSignInException(
        providerId,
        ProviderAppFailureReason.nonceMismatch,
      );
    }
    return idToken;
  }
}

/// One sign-in of a channel; its generation goes to the native side, which ties its request and a
/// cancel to it.
final class _Attempt {
  _Attempt(this.generation);

  final int generation;
}

final RegExp _sha256Hex = RegExp(r'^[0-9a-f]{64}$');

/// The claims of the JWT [token], unverified (the signature is not checked), or null when it is
/// not a JWT. Not exported.
Map<String, Object?>? unverifiedClaimsOf(String token) {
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

/// Compares without an early exit, so that the time taken does not tell how much of [a] matched.
/// The length is not secret (a hashed nonce has a fixed length). The same function as
/// `constantTimeEquals` of `secure_flow` and of `firebase_auth_providers_dart`, which neither
/// package exports.
bool _constantTimeEquals(String a, String b) {
  if (a.length != b.length) {
    return false;
  }
  int difference = 0;
  for (int i = 0; i < a.length; i++) {
    difference |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return difference == 0;
}
