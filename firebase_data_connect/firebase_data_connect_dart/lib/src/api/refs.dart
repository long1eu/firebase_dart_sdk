import 'package:firebase_data_connect_dart/src/api/data_connect.dart';
import 'package:firebase_data_connect_dart/src/cache/cache_store.dart';
import 'package:firebase_data_connect_dart/src/errors.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:firebase_data_connect_dart/src/value/canonical_json.dart';
import 'package:firebase_data_connect_dart/src/value/json_values.dart';
import 'package:meta/meta.dart';

/// A query or mutation of a connector, with its variables and the function that reads its data.
///
/// Created by `DataConnect.query` and `DataConnect.mutation`. It is a [QueryRef] or a
/// [MutationRef]. Adding a subtype is a breaking change and ships only in a major release.
sealed class OperationRef<Data, Variables> {
  OperationRef._(
    this.dataConnect,
    this.operationName, {
    required Data Function(Map<String, Object?> data) decode,
    this.variables,
    Map<String, Object?> Function(Variables variables)? encodeVariables,
  }) : _decode = decode,
       _encodeVariables = encodeVariables {
    if (operationName.isEmpty) {
      throw ArgumentError('must not be empty', 'operationName');
    }
    if (variables != null &&
        encodeVariables == null &&
        variables is! Map<String, Object?>) {
      throw ArgumentError(
        'needs encodeVariables when it is not a Map<String, Object?>',
        'variables',
      );
    }
  }

  /// The instance the operation runs on.
  final DataConnect dataConnect;

  /// The name of the operation in the connector.
  final String operationName;

  /// The variables; null when the operation takes none.
  final Variables? variables;

  final Data Function(Map<String, Object?> data) _decode;
  final Map<String, Object?> Function(Variables variables)? _encodeVariables;

  /// [operationName], `|`, and the JSON of the encoded variables with the keys of every map sorted
  /// (`null` when there are none). Equal ids on one instance are the same query for
  /// `QueryRef.subscribe`.
  ///
  /// Throws the [ArgumentError] of variables that break the value rules.
  String get operationId => operationIdOf(operationName, _checkedVariables());

  /// The encoded variables, checked by the value rules (a fresh map); null when there are none.
  Map<String, Object?>? _checkedVariables() {
    final Variables? value = variables;
    if (value == null) {
      return null;
    }
    final Map<String, Object?> Function(Variables variables)? encode =
        _encodeVariables;
    final Map<Object?, Object?> encoded = encode == null
        ? value as Map<String, Object?>
        : encode(value);
    return checkVariables(encoded);
  }

  /// The data of [response]. It may be shared with other callers of the same request: read it,
  /// or copy it, but do not change it.
  ///
  /// Throws a [DataConnectOperationException] when the response has GraphQL errors (with `decode`
  /// applied to its data, null when that throws), and `invalid-response` when it has neither errors
  /// nor data.
  Map<String, Object?> _dataOf(WireResponse response) {
    final Map<String, Object?>? data = response.data;
    if (response.errors.isNotEmpty) {
      // The response may be shared by several callers: each exception gets its own copies.
      throw DataConnectOperationException<Data>(
        errors: <GraphqlError>[
          for (final GraphqlError error in response.errors)
            GraphqlError(
              message: error.message,
              path: error.path,
              locations: error.locations,
              extensions: copyJsonObject(error.extensions),
            ),
        ],
        rawData: data == null ? null : copyJsonObject(data),
        data: data == null ? null : _decodeOrNull(data),
      );
    }
    if (data == null) {
      throw DataConnectException(
        DataConnectExceptionCode.invalidResponse,
        message: 'The response has neither data nor errors.',
      );
    }
    return data;
  }

  Data? _decodeOrNull(Map<String, Object?> data) {
    try {
      return _decode(copyJsonObject(data));
    } on Object {
      // The response's own errors are what the caller is told about; a decode that also fails on
      // the partial data leaves `data` null, as the exception's documentation says.
      return null;
    }
  }

  /// [data] read by `decode`, which receives its own copy. Throws `codec-failed`, with what
  /// `decode` threw as the cause, when it throws.
  Data _decodeData(Map<String, Object?> data) {
    try {
      return _decode(copyJsonObject(data));
    } on Object catch (error) {
      throw DataConnectException(
        DataConnectExceptionCode.codecFailed,
        message: 'The decode function of the reference threw.',
        cause: error,
      );
    }
  }
}

/// A query of a connector.
///
/// Made by `DataConnect.query`; it has no public constructor.
final class QueryRef<Data, Variables> extends OperationRef<Data, Variables> {
  QueryRef._(
    super.dataConnect,
    super.operationName, {
    required super.decode,
    super.variables,
    super.encodeVariables,
  }) : super._();

  /// Runs the query and returns its result, from the cache or from the server as [fetchPolicy]
  /// says; [QueryResult.source] tells which.
  ///
  /// - [FetchPolicy.preferCache] (the default) returns the cached result while it is fresh
  ///   (`CacheSettings.maxAge`) and else asks the server. When the server fails the call fails:
  ///   a result that is no longer fresh is not returned.
  /// - [FetchPolicy.cacheOnly] returns the cached result, however old, and never sends a
  ///   request; without one it throws `cache-miss`.
  /// - [FetchPolicy.serverOnly] asks the server.
  ///
  /// An instance without a cache (`DataConnect(cache: null)`, the default) asks the server for
  /// the first and the last, and throws `cache-miss` for `cacheOnly`. The cache answers only
  /// with results that were fetched for the caller of now: the same signed-in user, or nobody.
  ///
  /// A successful result from the server is written to the cache and also reaches the streams
  /// of [subscribe] for this [operationId]. A result from the cache reaches no stream.
  ///
  /// While an identical query of this instance is in flight (same [operationId] and signed-in
  /// user) this call joins its request instead of sending one: every caller gets the same
  /// response, with the same [QueryResult.fetchTime], or the same error. A call may so get a
  /// response to a request sent before it was called. No call joins a request started before the
  /// last Auth token change or before a mutation of this instance was sent.
  ///
  /// Throws a `DataConnectException` with `cache-miss` for [FetchPolicy.cacheOnly] without a
  /// cached result, and `codec-failed` when `decode` throws, on cached data too (the entry
  /// stays).
  Future<QueryResult<Data, Variables>> execute({
    FetchPolicy fetchPolicy = FetchPolicy.preferCache,
  }) async {
    final FetchedQuery fetched = await dataConnect.fetchQuery(
      operationName,
      _checkedVariables(),
      fetchPolicy,
    );
    return _resultOf(
      _dataOf(fetched.response),
      fetched.fetchTime,
      fetched.source,
    );
  }

  /// The results of this query that this instance fetches, as a broadcast stream.
  ///
  /// This is not a server-side subscription: this version has no server push, so the stream shows
  /// only what this instance fetches itself.
  ///
  /// - The stream is a broadcast stream: any number of listeners, and a listener that cancels does
  ///   not end the others. Listen to the stream a call returns; each call makes a new stream.
  /// - The first listener of an [operationId] on the instance runs the query once, on the
  ///   server. With a cache it first gets the cached result of the caller, however old, as an
  ///   event with [DataSource.cache], unless the server answered before. After that,
  ///   every successful [execute] (or `DataConnect.executeQuery`) of a reference with the same id
  ///   emits on every listener's stream, read by that stream's reference's `decode`, each with its
  ///   own copy of the data.
  /// - A listener that joins while others listen first gets the last data, with its
  ///   [QueryResult.fetchTime], unless the signed-in user changed since, the Auth provider
  ///   announced a new token, or the app's Auth provider was replaced. When the last listener of
  ///   an id cancels, nothing is kept.
  /// - A failure of the first fetch is emitted as an error event to that first listener only, and
  ///   the stream stays open (a later [execute] can still emit on it). A `decode` that throws is
  ///   an error event of its own stream (`codec-failed`). Variables that break the value rules
  ///   end the stream with their [ArgumentError].
  /// - After `DataConnect.close()` (or when the app is deleted) the stream emits `client-closed`
  ///   as an error and closes; a stream obtained before and listened to later ends the same way.
  /// - Cancel with `StreamSubscription.cancel`.
  ///
  /// Throws a [StateError] at once when called after `DataConnect.close()` or once the app is
  /// deleted.
  Stream<QueryResult<Data, Variables>> subscribe() {
    if (dataConnect.isClosed) {
      throw StateError('This DataConnect instance was closed.');
    }
    return dataConnect.subscriptions.subscribe(this);
  }

  /// Runs the query on the server, or joins an identical request in flight, and returns its data
  /// without decoding it, with the time it arrived. The subscription streams of its id get the
  /// data once per request (each its own copy). The returned map may be shared with the other
  /// callers of the request: it must not be changed.
  Future<FetchedData> _fetch() async {
    final FetchedResponse fetched = await dataConnect.sendQuery(
      operationName,
      _checkedVariables(),
    );
    return (data: _dataOf(fetched.response), fetchTime: fetched.fetchTime);
  }

  /// The result of [data] fetched at [fetchTime] from [source], read by `decode` from its own
  /// copy; throws `codec-failed` when it throws.
  QueryResult<Data, Variables> _resultOf(
    Map<String, Object?> data,
    DateTime fetchTime,
    DataSource source,
  ) => QueryResult<Data, Variables>(
    data: _decodeData(data),
    fetchTime: fetchTime,
    source: source,
    ref: this,
  );
}

/// A reference to the query [operationName] on [dataConnect]; the code behind `DataConnect.query`.
///
/// The references have no public constructor: this function is not exported.
@internal
QueryRef<Data, Variables> newQueryRef<Data, Variables>(
  DataConnect dataConnect,
  String operationName, {
  required Data Function(Map<String, Object?> data) decode,
  Variables? variables,
  Map<String, Object?> Function(Variables variables)? encodeVariables,
}) => QueryRef<Data, Variables>._(
  dataConnect,
  operationName,
  decode: decode,
  variables: variables,
  encodeVariables: encodeVariables,
);

/// A reference to the mutation [operationName] on [dataConnect]; the code behind
/// `DataConnect.mutation`.
@internal
MutationRef<Data, Variables> newMutationRef<Data, Variables>(
  DataConnect dataConnect,
  String operationName, {
  required Data Function(Map<String, Object?> data) decode,
  Variables? variables,
  Map<String, Object?> Function(Variables variables)? encodeVariables,
}) => MutationRef<Data, Variables>._(
  dataConnect,
  operationName,
  decode: decode,
  variables: variables,
  encodeVariables: encodeVariables,
);

/// The data of the query [ref], fetched or joined, undecoded, for the subscription hub. See
/// `QueryRef.subscribe`.
@internal
Future<FetchedData> fetchQueryData(QueryRef<Object?, Object?> ref) =>
    ref._fetch();

/// The result of [data] of the query [ref], fetched at [fetchTime] from [source], read by
/// `decode`; throws `codec-failed` when it throws.
@internal
QueryResult<Data, Variables> queryResultOf<Data, Variables>(
  QueryRef<Data, Variables> ref,
  Map<String, Object?> data,
  DateTime fetchTime,
  DataSource source,
) => ref._resultOf(data, fetchTime, source);

/// A mutation of a connector.
///
/// Made by `DataConnect.mutation`; it has no public constructor.
final class MutationRef<Data, Variables> extends OperationRef<Data, Variables> {
  MutationRef._(
    super.dataConnect,
    super.operationName, {
    required super.decode,
    super.variables,
    super.encodeVariables,
  }) : super._();

  /// Runs the mutation and returns its result.
  ///
  /// A mutation that ends with GraphQL errors may still have written: the
  /// [DataConnectOperationException] carries what the server returned. A mutation is never shared
  /// with another call: each call sends its own request.
  Future<MutationResult<Data, Variables>> execute() async {
    final WireResponse response = await dataConnect.send(
      OperationKind.mutation,
      operationName,
      _checkedVariables(),
    );
    final DateTime fetchTime = dataConnect.now();
    return MutationResult<Data, Variables>(
      data: _decodeData(_dataOf(response)),
      fetchTime: fetchTime,
      ref: this,
    );
  }
}

/// Data from the server and the time it arrived.
typedef FetchedData = ({Map<String, Object?> data, DateTime fetchTime});

/// The result of a query.
@immutable
final class QueryResult<Data, Variables> {
  /// A result with [data], fetched at [fetchTime] from [source], for [ref].
  const QueryResult({
    required this.data,
    required this.fetchTime,
    required this.source,
    required this.ref,
  });

  /// The data, as the reference's `decode` read it.
  final Data data;

  /// When the response arrived from the server, by this device's clock, in UTC. Callers that
  /// shared one request, and the `subscribe()` streams it reached, get the same time; a stream
  /// that joins later gets the time of the data it is given, and a result from the cache has
  /// the time its data arrived, which may be in an earlier run of the program.
  final DateTime fetchTime;

  /// Whether the data came from the cache of the instance or from the server.
  final DataSource source;

  /// The query that produced it.
  final QueryRef<Data, Variables> ref;
}

/// The result of a mutation.
@immutable
final class MutationResult<Data, Variables> {
  /// A result with [data], fetched at [fetchTime], for [ref].
  const MutationResult({
    required this.data,
    required this.fetchTime,
    required this.ref,
  });

  /// The data, as the reference's `decode` read it.
  final Data data;

  /// When the response arrived, by this device's clock, in UTC.
  final DateTime fetchTime;

  /// The mutation that produced it.
  final MutationRef<Data, Variables> ref;
}
