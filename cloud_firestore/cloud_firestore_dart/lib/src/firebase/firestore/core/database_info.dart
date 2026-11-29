// File created by
// Lung Razvan <long1eu>
// on 17/09/2018

import 'package:cloud_firestore_dart/src/firebase/firestore/firestore_settings.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/long_polling_options.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/database_id.dart';
import 'package:firebase_app_dart/internal.dart';

/// Contains info about host, project id and database
class DatabaseInfo {
  /// Describes the backend to connect to; [port] defaults to 443, and the
  /// transport options default to the SDK's own defaults.
  const DatabaseInfo(
    this.databaseId,
    this.persistenceKey,
    this.host, {
    required this.sslEnabled,
    this.port = 443,
    this.forceLongPolling = false,
    this.autoDetectLongPolling = true,
    this.longPollingOptions = const WebExperimentalLongPollingOptions(),
    this.grpcFlowControlWindow = Settings.defaultGrpcFlowControlWindow,
    this.apiKey,
    this.appId,
  });

  /// The project and database this client talks to.
  final DatabaseId databaseId;

  /// Key that identifies this client's on-disk cache among the caches of other
  /// apps and databases.
  final String persistenceKey;

  /// Host name of the backend, without scheme or port.
  final String host;

  /// Port of the backend; 443 unless overridden.
  final int port;

  /// Whether the connection to [host] uses TLS. False is meant for emulators.
  final bool sslEnabled;

  /// Web transport only: always request the streams in long polling mode.
  final bool forceLongPolling;

  /// Web transport only: switch a stream to long polling when its responses
  /// seem to be held back by a buffering proxy.
  final bool autoDetectLongPolling;

  /// Web transport only: the options of long polling.
  final WebExperimentalLongPollingOptions longPollingOptions;

  /// gRPC transport only: the HTTP/2 flow-control window, in bytes.
  final int grpcFlowControlWindow;

  /// The API key of the app (`FirebaseOptions.apiKey`), sent with every
  /// request as the JS SDK does: in the `x-goog-api-key` header, and as the
  /// `key` query parameter of a REST call. Null (or empty) sends none.
  final String? apiKey;

  /// The app id of the app (`FirebaseOptions.applicationId`), sent with every
  /// request in the `x-firebase-gmpid` header, as the Android SDK
  /// (FirebaseClientGrpcMetadataProvider) and the JS SDK (`X-Firebase-GMPID`)
  /// do. Null (or empty) sends none.
  final String? appId;

  @override
  String toString() {
    return (ToStringHelper(runtimeType)
          ..add('databaseId', databaseId)
          ..add('persistenceKey', persistenceKey)
          ..add('host', host)
          ..add('port', port)
          ..add('sslEnabled', sslEnabled)
          ..add('grpcFlowControlWindow', grpcFlowControlWindow))
        .toString();
  }
}
