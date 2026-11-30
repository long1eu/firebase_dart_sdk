/// What stands between this function and Google. The socket tests (relay_function) replace this one file.
library;

import 'package:firebase_admin_sdk/firebase_admin_sdk.dart';
import 'package:firebase_auth_providers_dart/adc.dart';
import 'package:http/http.dart' as http;
import 'package:relay_guard/relay_guard.dart';

CallerVerifier callers(FirebaseApp app, String projectNumber) =>
    AdminCallerVerifier(app, projectNumber: projectNumber);

http.Client googleClient() => http.Client();

Future<String> Function({bool forceRefresh}) accessTokens() {
  final OAuthTokenProvider credentials = applicationDefaultCredentials(
    scopes: const <String>['https://www.googleapis.com/auth/cloud-platform'],
  );
  return ({bool forceRefresh = false}) async =>
      (await credentials.getAccessToken(forceRefresh: forceRefresh)).token;
}
