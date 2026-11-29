// The checks a Google ID token and Google's userinfo answer must pass before a sign-in or a
// refresh is accepted. Everything here is a pure function: nothing is read from or written to
// the store, the network or the clock, so a refusal cannot have changed anything.
//
// The order the flow keeps (a refusal at any step leaves the store and the memory as they were):
//
// 1. the claims of the ID token, from an IdTokenClaimsSource;
// 2. validateSignInIdToken or validateRefreshedIdToken;
// 3. the userinfo request with the access token, then bindUserinfo;
// 4. only then, persist.

import 'dart:async';

import 'package:secure_flow/crypto.dart';

/// The two values of `iss` in a Google ID token.
const Set<String> _googleIssuers = <String>{
  'https://accounts.google.com',
  'accounts.google.com',
};

/// The clock difference the time checks allow: a token is accepted until 60 seconds after its
/// `exp`, and its `iat` may be up to 60 seconds ahead of this machine's clock.
const Duration idTokenClockSkew = Duration(seconds: 60);

/// The largest number of seconds since the epoch a [DateTime] holds.
const double _maxEpochSeconds = 8640000000000;

/// Why a token or a userinfo answer was refused. One value for each claim, so that a test can
/// tell which check refused.
enum IdTokenFailureReason {
  /// The claims source returned no claims: the token is not a JWT, or (with a verifying source)
  /// its signature was not accepted.
  unreadable,

  /// `iss` is not one of Google's two issuer values.
  issuer,

  /// `aud` is not the client id, or is an array that does not contain it.
  audience,

  /// `azp` is present and is not the client id, or `aud` is an array and `azp` is missing.
  authorizedParty,

  /// `exp` is missing, is not a number, or has passed (see [idTokenClockSkew]).
  expiry,

  /// `iat` is missing, is not a number, is in the future (see [idTokenClockSkew]) or is later
  /// than `exp`.
  issuedAt,

  /// `nonce` is missing or is not the nonce of this sign-in.
  nonce,

  /// A hosted domain is required and `hd` is missing or is another domain.
  hostedDomain,

  /// `sub` is missing or empty.
  subject,

  /// A refreshed token is for another `sub` than the stored session.
  subjectChanged,

  /// The userinfo answer has no `sub`, or one that differs from the token's.
  userinfoSubject,
}

/// A refusal. It carries the [reason] only: no claim, no token and no text from outside, so it
/// can be logged or shown.
class IdTokenFailure {
  /// A refusal for [reason].
  const IdTokenFailure(this.reason);

  /// Which check refused.
  final IdTokenFailureReason reason;

  @override
  String toString() => 'IdTokenFailure(${reason.toString().split('.').last})';
}

/// The outcome of a check: the accepted [value], or the [failure]. Exactly one of them is set.
class Checked<T extends Object> {
  /// The check passed with [value].
  const Checked.accepted(T this.value) : failure = null;

  /// The check refused for [reason].
  Checked.refused(IdTokenFailureReason reason)
      : value = null,
        failure = IdTokenFailure(reason);

  /// What was accepted, or null after a refusal.
  final T? value;

  /// Why it was refused, or null when it was accepted.
  final IdTokenFailure? failure;

  /// Whether the check passed.
  bool get isAccepted => failure == null;
}

/// An ID token whose claims passed [validateSignInIdToken] or [validateRefreshedIdToken]. Only
/// those two create one, so holding it means the checks ran.
///
/// It is not yet an identity: the profile and the user id come from userinfo, see [bindUserinfo].
class ValidatedIdToken {
  const ValidatedIdToken._(this.subject, this.expiry, this.hostedDomain);

  /// The `sub` claim: Google's id of the account. Never empty.
  final String subject;

  /// The `exp` claim, in UTC.
  final DateTime expiry;

  /// The `hd` claim (the Google Workspace domain of the account), or null for a consumer
  /// account. Checked against the required domain only when one was passed.
  final String? hostedDomain;
}

/// The identity a sign-in or a refresh is accepted with: the output of [bindUserinfo], which is
/// the only place that creates one.
class AcceptedIdentity {
  const AcceptedIdentity._({
    required this.subject,
    required this.email,
    required this.displayName,
    required this.photoUrl,
    required this.hostedDomain,
    required this.idTokenExpiry,
  });

  /// The `sub` of the userinfo answer, equal to the ID token's.
  final String subject;

  /// `email` of the userinfo answer, or null when it has none.
  final String? email;

  /// `name` of the userinfo answer, or null when it has none.
  final String? displayName;

  /// `picture` of the userinfo answer, or null when it has none.
  final String? photoUrl;

  /// The `hd` claim of the ID token, or null. See [ValidatedIdToken.hostedDomain].
  final String? hostedDomain;

  /// When the ID token expires, in UTC.
  final DateTime idTokenExpiry;
}

/// Where the claims of an ID token come from. This is the seam between the two exchange modes:
///
/// * **Direct mode** ([DirectIdTokenClaims]): the token came straight from Google's token
///   endpoint over TLS, so its claims are read without checking the signature.
/// * **Endpoint mode**: the token came through the app's relay, so the source must verify the
///   signature against Google's keys (RS256, the key chosen by `kid`) and return the claims only
///   of a token that verifies. Not implemented in this file.
///
/// The checks of this file run on whatever the source returns, in both modes.
abstract class IdTokenClaimsSource {
  /// The claims of [idToken], or null when it is not a JWT or (for a verifying source) when its
  /// signature is not accepted. The validators refuse null with
  /// [IdTokenFailureReason.unreadable].
  ///
  /// A source that needs the network (to fetch keys) throws when it cannot reach it: that is an
  /// error of the run, not a verdict on the token.
  FutureOr<Map<String, Object?>?> claimsOf(String idToken);
}

/// The claims source of direct mode: reads the claims **without verifying the signature**.
///
/// Use it only for a token this program received itself, directly from Google's token endpoint
/// over TLS (OpenID Connect Core 3.1.3.7, step 6: the TLS server check stands in for the check
/// of the signature). Never for a token that came through a relay, a file or another program.
class DirectIdTokenClaims implements IdTokenClaimsSource {
  /// The claims source of direct mode.
  const DirectIdTokenClaims();

  @override
  Map<String, Object?>? claimsOf(String idToken) =>
      unverifiedJwtClaims(idToken);
}

/// Checks the [claims] of the ID token of a sign-in (the answer to a code exchange).
///
/// * `iss` is `https://accounts.google.com` or `accounts.google.com`.
/// * `aud` is [clientId]; or an array that contains it, and then `azp` must be [clientId].
/// * `azp`, when present, is [clientId].
/// * `exp` is a number and [now] is before it plus [idTokenClockSkew].
/// * `iat` is a number, not negative, not after [now] plus [idTokenClockSkew], not after `exp`.
/// * `nonce` equals [nonce], the raw nonce sent with the authorization request (compared in
///   constant time).
/// * With a [hostedDomain]: `hd` equals it (the configured value is lower-cased, the claim is
///   compared as it is); for `*`, `hd` is any non-empty string. Without one, `hd` is not checked.
/// * `sub` is a non-empty string.
///
/// [claims] is what an [IdTokenClaimsSource] returned; null is refused. Throws an
/// [ArgumentError] when [clientId], [nonce] or [hostedDomain] is empty: an empty expectation
/// would match an empty claim.
Checked<ValidatedIdToken> validateSignInIdToken(
  Map<String, Object?>? claims, {
  required String clientId,
  required String nonce,
  required DateTime now,
  String? hostedDomain,
}) {
  _checkNotEmpty(nonce, 'nonce');
  return _validate(
    claims,
    clientId: clientId,
    nonce: nonce,
    storedSubject: null,
    hostedDomain: hostedDomain,
    now: now,
  );
}

/// Checks the [claims] of the ID token a refresh returned: the checks of
/// [validateSignInIdToken] without the nonce (a refresh has none), and `sub` must equal
/// [storedSubject], the user id of the session being refreshed.
///
/// Throws an [ArgumentError] when [clientId], [storedSubject] or [hostedDomain] is empty.
Checked<ValidatedIdToken> validateRefreshedIdToken(
  Map<String, Object?>? claims, {
  required String clientId,
  required String storedSubject,
  required DateTime now,
  String? hostedDomain,
}) {
  _checkNotEmpty(storedSubject, 'storedSubject');
  return _validate(
    claims,
    clientId: clientId,
    nonce: null,
    storedSubject: storedSubject,
    hostedDomain: hostedDomain,
    now: now,
  );
}

/// Binds the answer of Google's userinfo endpoint (fetched with the access token of the same
/// token response, directly over TLS) to the validated [token]: [userinfo]'s `sub` must equal
/// the token's. The profile and the user id of the result come from [userinfo] only; no profile
/// claim of the ID token is used.
///
/// A null [userinfo] (the answer was not a JSON object) is refused.
Checked<AcceptedIdentity> bindUserinfo(
  ValidatedIdToken token,
  Map<String, Object?>? userinfo,
) {
  final Object? subject = userinfo == null ? null : userinfo['sub'];
  if (userinfo == null || subject is! String || subject != token.subject) {
    return Checked<AcceptedIdentity>.refused(
        IdTokenFailureReason.userinfoSubject);
  }
  return Checked<AcceptedIdentity>.accepted(AcceptedIdentity._(
    subject: subject,
    email: _stringOrNull(userinfo['email']),
    displayName: _stringOrNull(userinfo['name']),
    photoUrl: _stringOrNull(userinfo['picture']),
    hostedDomain: token.hostedDomain,
    idTokenExpiry: token.expiry,
  ));
}

Checked<ValidatedIdToken> _validate(
  Map<String, Object?>? claims, {
  required String clientId,
  required String? nonce,
  required String? storedSubject,
  required String? hostedDomain,
  required DateTime now,
}) {
  _checkNotEmpty(clientId, 'clientId');
  if (hostedDomain != null) {
    _checkNotEmpty(hostedDomain, 'hostedDomain');
  }
  if (claims == null) {
    return _refused(IdTokenFailureReason.unreadable);
  }

  if (!_googleIssuers.contains(claims['iss'])) {
    return _refused(IdTokenFailureReason.issuer);
  }

  final Object? aud = claims['aud'];
  final bool audIsArray = aud is List;
  if (aud is List) {
    // Every entry must be a string: an array with anything else in it is not an audience list.
    if (aud.any((Object? entry) => entry is! String) ||
        !aud.contains(clientId)) {
      return _refused(IdTokenFailureReason.audience);
    }
  } else if (aud != clientId) {
    return _refused(IdTokenFailureReason.audience);
  }

  // With several audiences the token must say which party it was issued to (OpenID Connect Core
  // 3.1.3.7, steps 4 and 5). A present azp must be this client in every case; a JSON null is a
  // present claim.
  if (audIsArray || claims.containsKey('azp')) {
    if (claims['azp'] != clientId) {
      return _refused(IdTokenFailureReason.authorizedParty);
    }
  }

  final double nowSeconds = now.millisecondsSinceEpoch / 1000;
  final int skewSeconds = idTokenClockSkew.inSeconds;

  final double? exp = _epochSeconds(claims['exp']);
  if (exp == null || !(nowSeconds - skewSeconds < exp)) {
    return _refused(IdTokenFailureReason.expiry);
  }

  final double? iat = _epochSeconds(claims['iat']);
  if (iat == null || iat > nowSeconds + skewSeconds || iat > exp) {
    return _refused(IdTokenFailureReason.issuedAt);
  }

  if (nonce != null) {
    final Object? claimed = claims['nonce'];
    if (claimed is! String || !constantTimeEquals(claimed, nonce)) {
      return _refused(IdTokenFailureReason.nonce);
    }
  }

  final Object? hd = claims['hd'];
  if (hostedDomain != null) {
    if (hd is! String || hd.isEmpty) {
      return _refused(IdTokenFailureReason.hostedDomain);
    }
    if (hostedDomain != '*' && hd != _asciiLowerCase(hostedDomain)) {
      return _refused(IdTokenFailureReason.hostedDomain);
    }
  }

  final Object? sub = claims['sub'];
  if (sub is! String || sub.isEmpty) {
    return _refused(IdTokenFailureReason.subject);
  }
  if (storedSubject != null && sub != storedSubject) {
    return _refused(IdTokenFailureReason.subjectChanged);
  }

  return Checked<ValidatedIdToken>.accepted(ValidatedIdToken._(
    sub,
    DateTime.fromMillisecondsSinceEpoch((exp * 1000).floor(), isUtc: true),
    hd is String && hd.isNotEmpty ? hd : null,
  ));
}

Checked<ValidatedIdToken> _refused(IdTokenFailureReason reason) =>
    Checked<ValidatedIdToken>.refused(reason);

/// [value] as seconds since the epoch, or null when it is not a number a [DateTime] can hold
/// (not a JSON number, NaN, infinite, negative, or out of range).
double? _epochSeconds(Object? value) {
  if (value is! num) {
    return null;
  }
  final double seconds = value.toDouble();
  // NaN fails both comparisons.
  if (!(seconds >= 0 && seconds <= _maxEpochSeconds)) {
    return null;
  }
  return seconds;
}

String? _stringOrNull(Object? value) => value is String ? value : null;

/// [value] with `A-Z` lower-cased and every other character unchanged, so that no character
/// outside ASCII becomes an ASCII one.
String _asciiLowerCase(String value) => String.fromCharCodes(
      value.codeUnits
          .map((int unit) => unit >= 0x41 && unit <= 0x5A ? unit + 0x20 : unit),
    );

void _checkNotEmpty(String value, String name) {
  if (value.isEmpty) {
    throw ArgumentError.value(value, name, 'must not be empty');
  }
}
