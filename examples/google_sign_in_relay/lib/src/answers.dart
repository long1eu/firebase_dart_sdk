import 'package:function_server/function_server.dart';

/// `{"error":"<code>"}`; [code] is a constant of ours or of [knownErrors].
Answer failure(int status, String code) =>
    Answer.json(status, <String, String>{'error': code});

/// [status] with the body `{}`.
Answer plain(int status) => Answer.json(status, const <String, Object>{});

/// 504.
Answer get unavailable => plain(504);

/// The OAuth error codes that are passed on: those google_sign_in knows.
const Set<String> knownErrors = <String>{
  'invalid_grant',
  'invalid_client',
  'invalid_request',
  'invalid_scope',
  'unauthorized_client',
  'access_denied',
  'invalid_token',
  'redirect_uri_mismatch',
  'unsupported_grant_type',
  'deleted_client',
  'disabled_client',
};
