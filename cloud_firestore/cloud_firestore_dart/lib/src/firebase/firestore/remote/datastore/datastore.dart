// File created by
// Lung Razvan <long1eu>
// on 20/09/2018

library;

import 'dart:async';
import 'dart:typed_data';

import 'package:async/async.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/aggregate_field.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/auth/app_check_token_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/auth/credentials_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/database_info.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/query.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/firestore_error.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/query_data.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document_key.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/maybe_document.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/mutation.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/mutation_result.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/snapshot_version.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/value/field_value.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/aggregation_serializer.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/clear_text_token_warning.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/call_release.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/channel_options_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/firestore_transport.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/transport_factory.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/remote_serializer.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/vector_query_serializer.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/watch_change.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/assert.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/exponential_backoff.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/grpc_status.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/on_error_resume.dart.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/timer_task.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/util.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/vector_query.dart';
import 'package:cloud_firestore_dart/src/proto/index.dart' as proto;
import 'package:firebase_app_dart/internal.dart';
import 'package:meta/meta.dart';
import 'package:protobuf/protobuf.dart';
import 'package:protobuf/well_known_types/google/protobuf/empty.pb.dart';
import 'package:rxdart/rxdart.dart' hide OnErrorResumeStreamTransformer;

export 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/firestore_transport.dart'
    show ResponseFuture, ResponseStream;

part 'aggregation_client.dart';
part 'base_stream.dart';
part 'firestore_client.dart';
part 'pipeline_client.dart';
part 'transaction_client.dart';
part 'unary_client.dart';
part 'vector_query_client.dart';
part 'watch_stream.dart';
part 'write_stream.dart';

/// Datastore represents a proxy for the remote server, hiding details of the
/// RPC layer. It:
///   * Manages connections to the server
///   * Authenticates to the server
///   * Serializes internal model objects to and from protocol buffers
///
/// The Datastore is generally not responsible for understanding the
/// higher-level protocol involved in actually making changes or reading data,
/// and is otherwise stateless.
class Datastore {
  /// Creates the datastore of the database in [databaseInfo], with its own serializer and client. The transport comes
  /// from [transportFactory] when given, then from [transportOverride], and otherwise from the platform's default.
  factory Datastore(
    TaskScheduler scheduler,
    DatabaseInfo databaseInfo,
    CredentialsProvider credentialsProvider, {
    FirebaseAppCheckTokenProvider? appCheckProvider,
    FirestoreTransport Function(ChannelOptionsProvider options)?
    transportFactory,
  }) {
    final ChannelOptionsProvider optionsProvider = ChannelOptionsProvider(
      databaseId: databaseInfo.databaseId,
      credentialsProvider: credentialsProvider,
      appCheckProvider: appCheckProvider,
      apiKey: databaseInfo.apiKey,
      apiKeyHeaders: databaseInfo.apiKeyHeaders,
      appId: databaseInfo.appId,
      clearTextWarning: ClearTextTokenWarning.forConnection(
        host: databaseInfo.host,
        sslEnabled: databaseInfo.sslEnabled,
      ),
    );
    final FirestoreTransport transport = transportFactory != null
        ? transportFactory(optionsProvider)
        : (transportOverride ?? createTransport)(databaseInfo, optionsProvider);
    final FirestoreClient client = FirestoreClient(transport, optionsProvider);
    final RemoteSerializer serializer = RemoteSerializer(
      databaseInfo.databaseId,
    );
    return Datastore.test(scheduler, databaseInfo, serializer, client);
  }

  /// Replaces the transport of the platform for every [Datastore] created
  /// afterwards, so that tests can run a whole client over another transport.
  @visibleForTesting
  static FirestoreTransport Function(
    DatabaseInfo databaseInfo,
    ChannelOptionsProvider options,
  )?
  transportOverride;

  /// Creates a datastore from ready-made parts. For tests.
  @visibleForTesting
  Datastore.test(
    this._scheduler,
    this._databaseInfo,
    this._serializer,
    this._client,
  );

  /// Set of lowercase, white-listed headers for logging purposes.
  static final Set<String> whiteListedHeaders = <String>{
    'date',
    'x-google-backends',
    'x-google-netmon-label',
    'x-google-service',
    'x-google-gfe-request-trace',
  };

  final TaskScheduler _scheduler;
  final DatabaseInfo _databaseInfo;

  /// The database this datastore talks to.
  DatabaseInfo get databaseInfo => _databaseInfo;
  final RemoteSerializer _serializer;
  final FirestoreClient _client;

  /// Creates a new [WatchStream] that is still unstarted but uses a common
  /// shared channel
  WatchStream get watchStream {
    return WatchStream(
      client: _client,
      scheduler: _scheduler,
      serializer: _serializer,
    );
  }

  /// Creates a new [WriteStream] that is still unstarted but uses a common
  /// shared channel
  WriteStream get writeStream {
    return WriteStream(
      client: _client,
      scheduler: _scheduler,
      serializer: _serializer,
    );
  }

  /// Creates a new [TransactionClient] that uses a common shared channel
  TransactionClient get transactionClient =>
      TransactionClient(_client, _serializer);

  /// Shuts the client down; open calls are terminated and no further request can be made.
  Future<void> shutdown() {
    return _client.shutdown();
  }

  /// Determines whether the given status has an error code that represents a
  /// permanent error when received in response to a non-write operation.
  ///
  /// See [isPermanentWriteError] for classifying write errors.
  static bool isPermanentGrpcError(GrpcError status) {
    return isPermanentError(FirestoreErrorCodeInternal.fromValue(status));
  }

  /// Determines whether the given error code represents a permanent error when
  /// received in response to a non-write operation.
  ///
  /// See [isPermanentWriteError] for classifying write errors.
  static bool isPermanentError(FirestoreErrorCode code) {
    // See go/firestore-client-errors
    switch (code) {
      case FirestoreErrorCode.ok:
        throw ArgumentError('Treated status OK as error');
      case FirestoreErrorCode.cancelled:
      case FirestoreErrorCode.unknown:
      case FirestoreErrorCode.deadlineExceeded:
      case FirestoreErrorCode.resourceExhausted:
      case FirestoreErrorCode.internal:
      case FirestoreErrorCode.unavailable:
      case FirestoreErrorCode.unauthenticated:
        // Unauthenticated means something went wrong with our token and we need
        // to retry with new credentials which will happen automatically.
        return false;
      case FirestoreErrorCode.invalidArgument:
      case FirestoreErrorCode.notFound:
      case FirestoreErrorCode.alreadyExists:
      case FirestoreErrorCode.permissionDenied:
      case FirestoreErrorCode.failedPrecondition:
      case FirestoreErrorCode.aborted:
      // Aborted might be retried in some scenarios, but that is dependant on
      // the context and should handled individually by the calling code.
      // See https://cloud.google.com/apis/design/errors.
      case FirestoreErrorCode.outOfRange:
      case FirestoreErrorCode.unimplemented:
      case FirestoreErrorCode.dataLoss:
        return true;
    }
  }

  /// Determines whether the given status has an error code that represents a
  /// permanent error when received in response to a write operation.
  ///
  /// Write operations must be handled specially because as of b/119437764,
  /// ABORTED errors on the write stream should be retried too (even though
  /// ABORTED errors are not generally retryable).
  ///
  /// Note that during the initial handshake on the write stream an ABORTED
  /// error signals that we should discard our stream token (i.e. it is
  /// permanent). This means a handshake error should be classified with
  /// [isPermanentError], above.
  static bool isPermanentWriteError(GrpcError status) {
    return isPermanentGrpcError(status) && status.code != StatusCode.aborted;
  }

  @override
  String toString() {
    return (ToStringHelper(Datastore)
          ..add('databaseInfo', _databaseInfo)
          ..add('serializer', _serializer)
          ..add('client', _client))
        .toString();
  }
}
