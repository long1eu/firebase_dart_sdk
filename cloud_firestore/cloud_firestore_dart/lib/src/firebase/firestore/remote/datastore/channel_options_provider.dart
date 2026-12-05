// File created by
// Lung Razvan <long1eu>
// on 01/12/2019

import 'package:cloud_firestore_dart/src/firebase/firestore/auth/app_check_token_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/auth/credentials_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/database_info.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/version.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/database_id.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/clear_text_token_warning.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/platform_info.dart';
import 'package:grpc/service_api.dart' show CallOptions, MetadataProvider;

import '../firestore_call_credentials.dart';

/// Helper class to provide the headers that gRPC needs
class ChannelOptionsProvider {
  /// Creates a provider for [databaseId] that takes tokens from [credentialsProvider] and, when given,
  /// [appCheckProvider]. [apiKey] and [appId] identify the app in the request headers; an empty or null value omits the
  /// header. [clearTextWarning] is told when a request carries a token (see [ClearTextTokenWarning.forConnection]).
  const ChannelOptionsProvider({
    required DatabaseId databaseId,
    required CredentialsProvider credentialsProvider,
    FirebaseAppCheckTokenProvider? appCheckProvider,
    String? apiKey,
    Map<String, String> apiKeyHeaders = const <String, String>{},
    String? appId,
    ClearTextTokenWarning? clearTextWarning,
  }) : _databaseId = databaseId,
       _credentialsProvider = credentialsProvider,
       _appCheckProvider = appCheckProvider,
       _apiKey = apiKey,
       _apiKeyHeaders = apiKeyHeaders,
       _appId = appId,
       _clearTextWarning = clearTextWarning;

  /// The header of the API key of the app, see [DatabaseInfo.apiKey].
  static const String apiKeyHeader = 'x-goog-api-key';

  /// The header of the app id of the app, see [DatabaseInfo.appId].
  static const String appIdHeader = 'x-firebase-gmpid';

  final DatabaseId _databaseId;
  final CredentialsProvider _credentialsProvider;
  final FirebaseAppCheckTokenProvider? _appCheckProvider;
  final String? _apiKey;
  final Map<String, String> _apiKeyHeaders;
  final String? _appId;
  final ClearTextTokenWarning? _clearTextWarning;

  /// The API key sent with the requests, or null.
  String? get apiKey {
    final String? key = _apiKey;
    return key == null || key.isEmpty ? null : key;
  }

  /// The call options with the transport's per-call metadata: the credentials of the user, the App Check token and the
  /// Google client headers. The metadata is computed for each call.
  CallOptions get callOptions {
    return CallOptions(
      providers: <MetadataProvider>[
        _callCredentials.getRequestMetadata,
        (Map<String, String> map, String url) {
          map['x-goog-api-client'] = _xGoogApiClientValue;
          // These headers are used to improve routing and project isolation by
          // the backend. The resource prefix header is kept until emulators
          // support x-goog-request-params (see upstream firebase-android-sdk
          // #3498).
          map['google-cloud-resource-prefix'] = _resourcePrefix;
          map['x-goog-request-params'] = _resourcePrefix;
          // As the JS SDK (the Android SDK sends no API key).
          final String? key = apiKey;
          if (key != null) {
            map[apiKeyHeader] = key;
            // So that an API key limited to the app works. HTTP/2 names
            // are lower case.
            _apiKeyHeaders.forEach(
              (String name, String value) => map[name.toLowerCase()] = value,
            );
          }
          final String? appId = _appId;
          if (appId != null && appId.isNotEmpty) {
            map[appIdHeader] = appId;
          }
        },
      ],
    );
  }

  /// Invalidates the cached auth token and App Check token so that the next call fetches fresh ones. Called after the
  /// backend rejected a token.
  void invalidateToken() {
    _credentialsProvider.invalidateToken();
    _appCheckProvider?.invalidateToken();
  }

  FirestoreCallCredentials get _callCredentials => FirestoreCallCredentials(
    _credentialsProvider,
    appCheckProvider: _appCheckProvider,
    clearTextWarning: _clearTextWarning,
  );

  // This header is used to improve routing and project isolation by the backend.
  String get _resourcePrefix =>
      'projects/${_databaseId.projectId}/databases/${_databaseId.databaseId}';

  static final String _xGoogApiClientValue =
      'gl-dart/$dartRuntimeVersion fire/${Version.sdkVersion} grpc/${Version.grpcVersion}';
}
