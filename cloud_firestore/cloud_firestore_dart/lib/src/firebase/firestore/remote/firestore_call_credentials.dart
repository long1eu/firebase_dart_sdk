// File created by
// Lung Razvan <long1eu>
// on 24/09/2018
import 'dart:async';

import 'package:cloud_firestore_dart/src/firebase/firestore/auth/app_check_token_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/auth/credentials_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/clear_text_token_warning.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/grpc_status.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/redact_tokens.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_app_dart/internal.dart';

/// Supplies the per-call gRPC metadata that authenticates a request: the `Authorization` header from the credentials
/// provider and, when App Check is configured, the `x-firebase-appcheck` header. Mirrors the Android SDK's
/// `FirestoreCallCredentials`.
class FirestoreCallCredentials {
  /// Creates credentials that read tokens from [credentialsProvider] and, when given, [appCheckProvider].
  /// [clearTextWarning], when given, is told each time a request carries a token.
  const FirestoreCallCredentials(
    this.credentialsProvider, {
    this.appCheckProvider,
    this.clearTextWarning,
  });

  /// Tag used for log lines of this class.
  static const String tag = 'FirestoreCallCredentials';

  static const String _authorizationHeader = 'Authorization';
  static const String _appCheckHeader = 'x-firebase-appcheck';

  /// Source of the user's auth token.
  final CredentialsProvider credentialsProvider;

  /// Source of the App Check token. A Firestore instance always has one (it decides at each call whether there is a
  /// token); null sends no App Check header.
  final FirebaseAppCheckTokenProvider? appCheckProvider;

  /// Warns once when tokens go in clear text to a host that is not this machine; null when the connection uses TLS or
  /// goes to this machine.
  final ClearTextTokenWarning? clearTextWarning;

  /// Adds the authentication headers to [metadata]. Both tokens are fetched concurrently. A missing App Check token is
  /// not an error (the request goes out without the header); a failure to get the auth token fails the call.
  Future<void> getRequestMetadata(
    Map<String, String> metadata,
    String uri,
  ) async {
    // Both tokens are requested at the same time, like upstream. The auth
    // error wins over the App Check error.
    AppCheckHeader? appCheck;
    await Future.wait<void>(<Future<void>>[
      _applyAuth(metadata),
      () async {
        // The wrapper never throws: every failure of the provider (a throw, no answer in time, an empty token) sends
        // the request without the header, and the backend decides, depending on whether App Check is enforced.
        // Failing the request instead would block every write and listener on a project that does not enforce App
        // Check.
        appCheck = await appCheckProvider?.fetch();
      }(),
    ]);
    // Checked again after the wait for the auth token: a provider removed or an app deleted meanwhile sends nothing.
    final AppCheckHeader? header = appCheck;
    if (header != null &&
        header.value.isNotEmpty &&
        appCheckProvider!.isCurrent(header)) {
      metadata[_appCheckHeader] = header.value;
    }
    if (metadata.containsKey(_authorizationHeader) ||
        metadata.containsKey(_appCheckHeader)) {
      clearTextWarning?.tokensSent();
    }
  }

  Future<void> _applyAuth(Map<String, String> metadata) async {
    try {
      final String? token = await credentialsProvider.token;
      if (token != null && token.isNotEmpty) {
        Log.d(tag, 'Successfully fetched token.');
        metadata[_authorizationHeader] = 'Bearer $token';
      }
    } on FirebaseApiNotAvailableException catch (_) {
      Log.d(tag, 'Firebase Auth API not available, not using authentication.');
    } on FirebaseNoSignedInUserException catch (_) {
      Log.d(tag, 'No user signed in, not using authentication.');
    } on CredentialsUserChangedException catch (_) {
      // Expected while the client switches to another user: the request fails, so no request of the earlier user
      // goes out with the new user's token. Unavailable, so it is retried as after a network error (unauthenticated
      // would force a refresh of a token that is not bad).
      Log.d(tag, 'The user changed while the request was authorized.');
      throw const GrpcError.unavailable(
        'The signed-in user changed while the request was being authorized',
      );
    } on TimeoutException catch (_) {
      // The provider did not answer in time: the token is not bad, so not unauthenticated (which would make the next
      // attempt a forced refresh against a provider that is already not answering).
      Log.w(
        tag,
        'Failed to get token: the auth provider did not answer in time',
      );
      throw const GrpcError.unavailable(
        'The auth provider did not answer in time',
      );
    } catch (e, stackTrace) {
      // The text of the provider's error is logged and passed on with anything that looks like a token removed
      // (a provider may quote the token it could not use). The stack trace only goes to the debug log.
      final String message = redactTokens('$e');
      Log.w(tag, 'Failed to get token: $message');
      Log.d(tag, 'Failed to get token: $message. $stackTrace');
      throw GrpcError.unauthenticated(message);
    }
  }
}
