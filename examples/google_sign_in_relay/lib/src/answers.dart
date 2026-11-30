import 'dart:convert';

import 'package:function_server/function_server.dart';

/// `{"error":"<code>"}`; [code] is a constant of ours or of [knownErrors].
Answer failure(int status, String code) =>
    (status, utf8.encode('{"error":"$code"}'));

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
