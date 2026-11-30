/// The checks a Google ID token and Google's userinfo answer must pass before a sign-in or a
/// refresh is accepted. Every check is a pure function: nothing is read from or written to the
/// store, the network or the clock, so a refusal cannot have changed anything.
///
/// The order the flow keeps (a refusal at any step leaves the store and the memory as they were):
///
/// 1. the claims of the ID token, from the [IdTokenClaimsSource] of the exchange mode;
/// 2. [validateSignInIdToken] or [validateRefreshedIdToken];
/// 3. the userinfo request with the access token, then [bindUserinfo];
/// 4. only then, persist the [AcceptedIdentity]: it carries the very token that was checked.
///
/// A refresh that returns an ID token goes through the same four steps. A refresh that returns
/// **no** ID token has nothing to check: the stored identity (and its `sub`) stays as it is,
/// userinfo is not asked again, and the stored ID token is handed out only while
/// [idTokenUsableAt] says so; after that the session has no ID token until a refresh returns one.
///
/// The classes are final and their constructors private, so a [ValidatedIdToken] or an
/// [AcceptedIdentity] exists only because the checks ran.
library;

import 'package:secure_flow/crypto.dart';

/// The two values of `iss` in a Google ID token.
const Set<String> _googleIssuers = <String>{
  'https://accounts.google.com',
  'accounts.google.com',
};

/// The clock difference the check of `exp` allows when a token is **accepted**: until 60 seconds
/// after its `exp`. It points the lenient way, so it is not the rule for handing a stored token
/// out; that is [idTokenUsableAt].
const Duration idTokenClockSkew = Duration(seconds: 60);

/// The longest time ahead of the clock an `exp` may be. Google issues ID tokens for one hour; a
/// token that claims more than a day is refused, so that none lives (almost) for ever.
const Duration idTokenMaxLifetime = Duration(days: 1);

/// How long **before** its `exp` a stored ID token stops being handed out: 60 seconds, so that a
/// token is not given to a caller whose server would find it expired on arrival.
const Duration idTokenHandOutMargin = Duration(seconds: 60);

/// The largest number of seconds since the epoch a [DateTime] holds.
const double _maxEpochSeconds = 8640000000000;

/// A printable ASCII value without spaces: the shape of an OAuth client id.
final RegExp _clientIdPattern = RegExp(r'^[\x21-\x7E]+$');

/// An ASCII host name with at least two labels and no trailing dot.
final RegExp _domainPattern = RegExp(
  r'^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?'
  r'(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)+$',
);

/// How the token response reached this program, which decides what the claims must be backed by.
enum IdTokenExchangeMode {
  /// The program made the exchange itself with Google's token endpoint over TLS. The TLS server
  /// check stands in for the check of the signature (OpenID Connect Core 3.1.3.7, step 6).
  direct,

  /// The token came through the app's exchange endpoint (a relay). Only claims whose signature
  /// was verified against Google's keys are accepted.
  endpoint,
}

/// Why a token or a userinfo answer was refused. One value for each check, so that a test can
/// tell which one refused.
enum IdTokenFailureReason {
  /// The claims source returned no claims: the token is not a JWT, or (with the verifying source)
  /// its signature was not accepted.
  unreadable,

  /// The exchange mode is [IdTokenExchangeMode.endpoint] and the claims come from a source that
  /// did not verify the signature.
  unverified,

  /// `iss` is not one of Google's two issuer values.
  issuer,

  /// `aud` is not a string equal to the client id. An array is refused, whatever it contains.
  audience,

  /// `azp` is present and is not the client id.
  authorizedParty,

  /// `exp` is missing, is not a number, has passed (see [idTokenClockSkew]) or is further away
  /// than [idTokenMaxLifetime].
  expiry,

  /// `iat` is missing, is not a number or is later than `exp`.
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
final class IdTokenFailure {
  const IdTokenFailure._(this.reason);

  /// Which check refused.
  final IdTokenFailureReason reason;

  @override
  String toString() => 'IdTokenFailure(${reason.name})';
}

/// The outcome of a check: the accepted [value], or the [failure]. Exactly one of them is set.
/// Only the checks of this library create one.
final class Checked<T extends Object> {
  const Checked._accepted(T this.value) : failure = null;

  Checked._refused(IdTokenFailureReason reason)
    : value = null,
      failure = IdTokenFailure._(reason);

  /// What was accepted, or null after a refusal.
  final T? value;

  /// Why it was refused, or null when it was accepted.
  final IdTokenFailure? failure;

  /// Whether the check passed.
  bool get isAccepted => failure == null;
}

/// The claims of one ID token, together with the token they were read from and whether its
/// signature was verified. Only the two [IdTokenClaimsSource]s create one, so the claims cannot
/// be separated from their token or relabelled as verified.
///
/// Nothing in it has been checked yet; it is the input of the validators.
final class IdTokenClaims {
  const IdTokenClaims._(
    this.idToken,
    this._claims, {
    required this.signatureVerified,
  });

  /// The token, exactly as the token response carried it.
  final String idToken;

  /// Whether the source verified the signature of [idToken] against Google's keys. False for
  /// [DirectIdTokenClaims].
  final bool signatureVerified;

  final Map<String, Object?> _claims;
}

/// Verifies the signature of [idToken] against Google's keys (`alg` RS256, the key chosen by
/// `kid`) and returns its claims, or null when the token is not a JWT or does not verify.
///
/// It throws when the keys cannot be fetched: that is an error of the run, not a verdict on the
/// token. Private use only: [VerifiedIdTokenClaims.google] binds it to `verifyRs256Jwt`.
typedef IdTokenSignatureVerifier =
    Future<Map<String, Object?>?> Function(String idToken);

/// Where the claims of an ID token come from: the seam between the two exchange modes. The flow
/// picks the source from the mode in one place; the validators then refuse claims that are not
/// signature-verified in [IdTokenExchangeMode.endpoint].
sealed class IdTokenClaimsSource {
  /// The claims of [idToken], or null when it is not a JWT or (for [VerifiedIdTokenClaims]) when
  /// its signature is not accepted. The validators refuse null with
  /// [IdTokenFailureReason.unreadable].
  Future<IdTokenClaims?> claimsOf(String idToken);
}

/// The claims source of [IdTokenExchangeMode.direct]: reads the claims **without verifying the
/// signature**.
///
/// Use it only for a token this program received itself, directly from Google's token endpoint
/// over TLS. Never for a token that came through a relay, a file or another program: its claims
/// are refused in [IdTokenExchangeMode.endpoint].
final class DirectIdTokenClaims implements IdTokenClaimsSource {
  /// The claims source of direct mode.
  const DirectIdTokenClaims();

  @override
  Future<IdTokenClaims?> claimsOf(String idToken) async {
    final Map<String, Object?>? claims = unverifiedJwtClaims(idToken);
    return claims == null
        ? null
        : IdTokenClaims._(idToken, claims, signatureVerified: false);
  }
}

/// Google's signing keys (the `keys` of its JWK Set), for [VerifiedIdTokenClaims.google].
///
/// With [refetch] false the source may answer from its cache; with [refetch] true it must fetch
/// the keys again (the token names a key the cached set lacks). It throws when the keys cannot be
/// fetched: that is an error of the run, not a verdict on the token.
typedef GoogleSigningKeysSource =
    Future<Iterable<Map<String, Object?>>> Function({required bool refetch});

/// The claims source of [IdTokenExchangeMode.endpoint]: the claims of a token whose RS256
/// signature `verifyRs256Jwt` accepted against Google's keys.
///
/// The verification is bound here, in this library: [VerifiedIdTokenClaims.google] is the only
/// public way to make one, so no other function can label claims as verified.
final class VerifiedIdTokenClaims implements IdTokenClaimsSource {
  /// A source that verifies each token with `verifyRs256Jwt` against [keys].
  ///
  /// A token that names a key the set lacks ([Rs256JwtFailure.unknownKey]) is verified once more
  /// against keys fetched again (`refetch: true`), never more than once. Any other refusal, and a
  /// refusal of the second try, is null: [IdTokenFailureReason.unreadable]. An error of [keys]
  /// (the keys cannot be fetched) is thrown through.
  VerifiedIdTokenClaims.google(GoogleSigningKeysSource keys)
    : _verify = _googleVerifier(keys);

  final IdTokenSignatureVerifier _verify;

  @override
  Future<IdTokenClaims?> claimsOf(String idToken) async {
    final Map<String, Object?>? claims = await _verify(idToken);
    return claims == null
        ? null
        : IdTokenClaims._(idToken, claims, signatureVerified: true);
  }
}

IdTokenSignatureVerifier _googleVerifier(GoogleSigningKeysSource keys) =>
    (String idToken) async {
      try {
        return verifyRs256Jwt(idToken, await keys(refetch: false));
      } on Rs256JwtException catch (e) {
        if (e.failure != Rs256JwtFailure.unknownKey) {
          return null;
        }
      }
      try {
        return verifyRs256Jwt(idToken, await keys(refetch: true));
      } on Rs256JwtException {
        return null;
      }
    };

/// An ID token whose claims passed [validateSignInIdToken] or [validateRefreshedIdToken]. Only
/// those two create one, so holding it means the checks ran.
///
/// It is not yet an identity: the profile and the user id come from userinfo, see [bindUserinfo].
final class ValidatedIdToken {
  const ValidatedIdToken._({
    required this.idToken,
    required this.subject,
    required this.expiry,
    required this.hostedDomain,
    required this.signatureVerified,
  });

  /// The token whose claims were checked.
  final String idToken;

  /// The `sub` claim: Google's id of the account. Never empty.
  final String subject;

  /// The `exp` claim, in UTC.
  final DateTime expiry;

  /// The `hd` claim as Google wrote it (the Google Workspace domain of the account), or null for
  /// a consumer account. Checked against the required domain only when one was passed.
  final String? hostedDomain;

  /// Whether the signature of [idToken] was verified. See [IdTokenClaims.signatureVerified].
  final bool signatureVerified;
}

/// The identity a sign-in or a refresh is accepted with, and the only thing the flow persists.
/// [bindUserinfo] is the only place that creates one.
final class AcceptedIdentity {
  const AcceptedIdentity._({
    required this.idToken,
    required this.subject,
    required this.email,
    required this.emailVerified,
    required this.displayName,
    required this.photoUrl,
    required this.hostedDomain,
    required this.idTokenExpiry,
    required this.signatureVerified,
  });

  /// The ID token that was validated: the one to store and to hand out.
  final String idToken;

  /// The `sub` of the userinfo answer, equal to the ID token's.
  final String subject;

  /// `email` of the userinfo answer, or null when it has none or an empty one.
  final String? email;

  /// Whether `email_verified` of the userinfo answer is exactly `true` (the JSON boolean). The
  /// flow refuses a sign-in without it: apps use the email as an identity.
  final bool emailVerified;

  /// `name` of the userinfo answer, or null when it has none.
  final String? displayName;

  /// `picture` of the userinfo answer, or null when it has none.
  final String? photoUrl;

  /// The `hd` claim of the ID token, or null; never the `hd` of the userinfo answer. See
  /// [ValidatedIdToken.hostedDomain].
  final String? hostedDomain;

  /// When [idToken] expires, in UTC. See [idTokenUsableAt].
  final DateTime idTokenExpiry;

  /// Whether the signature of [idToken] was verified. See [IdTokenClaims.signatureVerified].
  final bool signatureVerified;
}

/// Refuses a configuration the checks could never pass, or could pass wrongly. The plugin calls
/// it when it is registered, so that a bad value fails before the browser opens; the validators
/// call it again.
///
/// * [clientId]: not empty, printable ASCII without spaces.
/// * [hostedDomain], when given: `*` (any Google Workspace domain) or an ASCII domain name with
///   at least two labels, without spaces or a trailing dot. An internationalised domain is
///   written in its `xn--` form, as the `hd` claim has it.
///
/// Throws an [ArgumentError] otherwise.
void validateRegisterConfig({required String clientId, String? hostedDomain}) {
  if (!_clientIdPattern.hasMatch(clientId)) {
    throw ArgumentError.value(clientId, 'clientId', 'is not a client id');
  }
  if (hostedDomain != null &&
      hostedDomain != '*' &&
      !_domainPattern.hasMatch(hostedDomain)) {
    throw ArgumentError.value(
      hostedDomain,
      'hostedDomain',
      'must be "*" or an ASCII domain name',
    );
  }
}

/// Checks the [claims] of the ID token of a sign-in (the answer to a code exchange).
///
/// * In [IdTokenExchangeMode.endpoint], [claims] must be signature-verified.
/// * `iss` is `https://accounts.google.com` or `accounts.google.com`.
/// * `aud` is a string equal to [clientId]. An array is refused.
/// * `azp`, when present, is [clientId].
/// * `exp` is a number, [now] is before it plus [idTokenClockSkew], and it is at most
///   [idTokenMaxLifetime] after [now].
/// * `iat` is a number, not negative and not after `exp`. It is not compared with [now]: a slow
///   clock on this machine must not refuse a sign-in, and the nonce already ties the token to it.
/// * `nonce` equals [nonce], the raw nonce sent with the authorization request (compared in
///   constant time).
/// * With a [hostedDomain]: `hd` equals it, ASCII letters compared without case; for `*`, `hd` is
///   any non-empty string. Without one, `hd` is not checked.
/// * `sub` is a non-empty string.
///
/// [claims] is what the [IdTokenClaimsSource] returned; null is refused. [now] must be read from
/// the clock **after** the token response arrived, not before the browser was opened.
///
/// Throws an [ArgumentError] when [nonce] is empty or [validateRegisterConfig] refuses [clientId]
/// or [hostedDomain].
Checked<ValidatedIdToken> validateSignInIdToken(
  IdTokenClaims? claims, {
  required IdTokenExchangeMode mode,
  required String clientId,
  required String nonce,
  required DateTime now,
  String? hostedDomain,
}) {
  _checkNotEmpty(nonce, 'nonce');
  return _validate(
    claims,
    mode: mode,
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
/// For a refresh that returned no ID token, see the library documentation and [idTokenUsableAt].
///
/// Throws an [ArgumentError] when [storedSubject] is empty or [validateRegisterConfig] refuses
/// [clientId] or [hostedDomain].
Checked<ValidatedIdToken> validateRefreshedIdToken(
  IdTokenClaims? claims, {
  required IdTokenExchangeMode mode,
  required String clientId,
  required String storedSubject,
  required DateTime now,
  String? hostedDomain,
}) {
  _checkNotEmpty(storedSubject, 'storedSubject');
  return _validate(
    claims,
    mode: mode,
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
/// claim of the ID token is used. The hosted domain stays the token's.
///
/// A null [userinfo] (the answer was not a JSON object) is refused.
Checked<AcceptedIdentity> bindUserinfo(
  ValidatedIdToken token,
  Map<String, Object?>? userinfo,
) {
  final Object? subject = userinfo?['sub'];
  if (userinfo == null || subject is! String || subject != token.subject) {
    return Checked<AcceptedIdentity>._refused(
      IdTokenFailureReason.userinfoSubject,
    );
  }
  final String? email = _stringOrNull(userinfo['email']);
  return Checked<AcceptedIdentity>._accepted(
    AcceptedIdentity._(
      idToken: token.idToken,
      subject: subject,
      email: email == null || email.isEmpty ? null : email,
      emailVerified: userinfo['email_verified'] == true,
      displayName: _stringOrNull(userinfo['name']),
      photoUrl: _stringOrNull(userinfo['picture']),
      hostedDomain: token.hostedDomain,
      idTokenExpiry: token.expiry,
      signatureVerified: token.signatureVerified,
    ),
  );
}

/// Whether a stored ID token that expires at [expiry] may still be handed out at [now]: only
/// while [now] is more than [idTokenHandOutMargin] (60 seconds) **before** [expiry].
///
/// This is the rule for a session whose refresh returned no new ID token: once it is false, the
/// old token is not given to anyone.
bool idTokenUsableAt(DateTime expiry, DateTime now) =>
    now.isBefore(expiry.subtract(idTokenHandOutMargin));

Checked<ValidatedIdToken> _validate(
  IdTokenClaims? token, {
  required IdTokenExchangeMode mode,
  required String clientId,
  required String? nonce,
  required String? storedSubject,
  required String? hostedDomain,
  required DateTime now,
}) {
  validateRegisterConfig(clientId: clientId, hostedDomain: hostedDomain);
  if (token == null) {
    return _refused(IdTokenFailureReason.unreadable);
  }
  final bool mustBeVerified = switch (mode) {
    IdTokenExchangeMode.direct => false,
    IdTokenExchangeMode.endpoint => true,
  };
  if (mustBeVerified && !token.signatureVerified) {
    return _refused(IdTokenFailureReason.unverified);
  }
  final Map<String, Object?> claims = token._claims;

  if (!_googleIssuers.contains(claims['iss'])) {
    return _refused(IdTokenFailureReason.issuer);
  }

  // A string only. An array, even one that holds the client id, is refused: Google issues a
  // single audience, and nothing here could say which other audiences to trust.
  final Object? aud = claims['aud'];
  if (aud is! String || aud != clientId) {
    return _refused(IdTokenFailureReason.audience);
  }

  // A JSON null is a present claim.
  if (claims.containsKey('azp') && claims['azp'] != clientId) {
    return _refused(IdTokenFailureReason.authorizedParty);
  }

  final double nowSeconds = now.millisecondsSinceEpoch / 1000;
  final double? exp = _epochSeconds(claims['exp']);
  if (exp == null ||
      !(nowSeconds - idTokenClockSkew.inSeconds < exp) ||
      exp > nowSeconds + idTokenMaxLifetime.inSeconds) {
    return _refused(IdTokenFailureReason.expiry);
  }

  final double? iat = _epochSeconds(claims['iat']);
  if (iat == null || iat > exp) {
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
    if (hostedDomain != '*' &&
        _asciiLowerCase(hd) != _asciiLowerCase(hostedDomain)) {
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

  return Checked<ValidatedIdToken>._accepted(
    ValidatedIdToken._(
      idToken: token.idToken,
      subject: sub,
      expiry: DateTime.fromMillisecondsSinceEpoch(
        (exp * 1000).floor(),
        isUtc: true,
      ),
      hostedDomain: hd is String && hd.isNotEmpty ? hd : null,
      signatureVerified: token.signatureVerified,
    ),
  );
}

Checked<ValidatedIdToken> _refused(IdTokenFailureReason reason) =>
    Checked<ValidatedIdToken>._refused(reason);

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
/// outside ASCII becomes an ASCII one (as U+212A KELVIN SIGN does with [String.toLowerCase]).
String _asciiLowerCase(String value) => String.fromCharCodes(
  value.codeUnits.map(
    (int unit) => unit >= 0x41 && unit <= 0x5A ? unit + 0x20 : unit,
  ),
);

void _checkNotEmpty(String value, String name) {
  if (value.isEmpty) {
    throw ArgumentError.value(value, name, 'must not be empty');
  }
}
