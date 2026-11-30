import 'dart:convert';

final RegExp _redirect = RegExp(
  r'^http://(?:127\.0\.0\.1|\[::1\]):([1-9][0-9]{0,4})((?:/[A-Za-z0-9._~-]+)*/?)$',
);
final RegExp _verifier = RegExp(r'^[A-Za-z0-9._~-]{43,128}$');
final RegExp _code = RegExp(r'^[\x21-\x7E]{1,512}$');
final RegExp _refreshToken = RegExp(r'^[\x21-\x7E]{1,2048}$');

/// Whether [value] is the address of a listener on this computer. Checked as the string that is
/// then sent: a parsed `Uri` would accept other spellings of it.
bool isRedirect(String value) {
  if (value.length > 256) {
    return false;
  }
  final RegExpMatch? match = _redirect.firstMatch(value);
  return match != null &&
      int.parse(match[1]!) <= 65535 &&
      !match[2]!.split('/').any((String s) => s == '.' || s == '..');
}

/// A request in one of the two forms of the contract.
final class TokenRequest {
  const TokenRequest._(this.clientId, this._fields);

  /// What the caller says it is.
  final String clientId;
  final Map<String, String> _fields;

  /// The request in [body], or null when it has any other form.
  static TokenRequest? parse(List<int> body) {
    if (body.isEmpty || body.first != 0x7b) {
      return null;
    }
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(body));
    } on FormatException {
      return null;
    }
    if (json is! Map<String, Object?>) {
      return null;
    }
    switch (json) {
      case {
            'code': final String code,
            'codeVerifier': final String verifier,
            'clientId': final String clientId,
            'redirectUrl': final String redirect,
          }
          when json.length == 4:
        if (!_code.hasMatch(code) ||
            !_verifier.hasMatch(verifier) ||
            !isRedirect(redirect)) {
          return null;
        }
        return TokenRequest._(clientId, <String, String>{
          'grant_type': 'authorization_code',
          'code': code,
          'code_verifier': verifier,
          'redirect_uri': redirect,
        });
      case {
            'refreshToken': final String token,
            'clientId': final String clientId,
          }
          when json.length == 2:
        if (!_refreshToken.hasMatch(token)) {
          return null;
        }
        return TokenRequest._(clientId, <String, String>{
          'grant_type': 'refresh_token',
          'refresh_token': token,
        });
      default:
        return null;
    }
  }

  /// The form for Google. Client and secret are the configured ones, never the request's.
  List<int> form({required String clientId, required String clientSecret}) =>
      ascii.encode(
        Uri(
          queryParameters: <String, String>{
            ..._fields,
            'client_id': clientId,
            'client_secret': clientSecret,
          },
        ).query,
      );
}
