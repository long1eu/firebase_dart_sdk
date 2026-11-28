// The symbol inventory of generated Data Connect code (spec 3.8) with the signatures of
// FlutterFire firebase_data_connect 0.4.2 (lib/firebase_data_connect.dart and what it exports).
// Every body throws; this package exists to be analyzed against, never to run.
//
// Differences from FlutterFire, all forced by this package depending on `meta` only:
// - `FirebaseDataConnect.instanceFor` has no `app` parameter (it would need `FirebaseApp`).
// - `QueryRef` and `MutationRef` have no public constructor arguments (FlutterFire's take its
//   transport and query manager, which generated code never touches).
// - Nothing derives from `FirebasePlugin` or `FirebaseException`.
// The types `DataSource`, `OperationRef`, `DynamicSerializer` and `DynamicDeserializer` are here
// because signatures of the inventory name them.
library;

import 'package:meta/meta.dart';

enum CallerSDKType { core, generated }

class ConnectorConfig {
  ConnectorConfig(this.location, this.connector, this.serviceId);

  String location;
  String connector;
  String serviceId;

  String toJson() => throw UnimplementedError();
}

typedef Serializer<Variables> = String Function(Variables vars);
typedef DynamicSerializer<Variables> = dynamic Function(Variables vars);
typedef Deserializer<Data> = Data Function(String data);
typedef DynamicDeserializer<Data> = Data Function(dynamic data);

String emptySerializer(Object? _) => throw UnimplementedError();

enum DataSource { cache, server }

class OperationResult<Data, Variables> {
  OperationResult(this.dataConnect, this.data, this.source, this.ref);

  Data data;
  DataSource source;
  OperationRef<Data, Variables> ref;
  FirebaseDataConnect dataConnect;
}

class QueryResult<Data, Variables> extends OperationResult<Data, Variables> {
  QueryResult(super.dataConnect, super.data, super.source, super.ref);
}

abstract class OperationRef<Data, Variables> {
  OperationRef(
    this.dataConnect,
    this.operationName,
    this.deserializer,
    this.serializer,
    this.variables,
  );

  final Variables? variables;
  final String operationName;
  final Deserializer<Data> deserializer;
  final Serializer<Variables> serializer;
  final FirebaseDataConnect dataConnect;

  Future<OperationResult<Data, Variables>> execute();
}

class QueryRef<Data, Variables> extends OperationRef<Data, Variables> {
  QueryRef(
    super.dataConnect,
    super.operationName,
    super.deserializer,
    super.serializer,
    super.variables,
  );

  @override
  Future<QueryResult<Data, Variables>> execute({
    QueryFetchPolicy fetchPolicy = QueryFetchPolicy.preferCache,
  }) => throw UnimplementedError();

  Stream<QueryResult<Data, Variables>> subscribe() => throw UnimplementedError();
}

class MutationRef<Data, Variables> extends OperationRef<Data, Variables> {
  MutationRef(
    super.dataConnect,
    super.operationName,
    super.deserializer,
    super.serializer,
    super.variables,
  );

  @override
  Future<OperationResult<Data, Variables>> execute() =>
      throw UnimplementedError();
}

class FirebaseDataConnect {
  FirebaseDataConnect._();

  ConnectorConfig connectorConfig = ConnectorConfig('', '', '');

  QueryRef<Data, Variables> query<Data, Variables>(
    String operationName,
    Deserializer<Data> dataDeserializer,
    Serializer<Variables> varsSerializer,
    Variables? vars,
  ) => throw UnimplementedError();

  MutationRef<Data, Variables> mutation<Data, Variables>(
    String operationName,
    Deserializer<Data> dataDeserializer,
    Serializer<Variables> varsSerializer,
    Variables? vars,
  ) => throw UnimplementedError();

  void useDataConnectEmulator(
    String host,
    int port, {
    bool automaticHostMapping = true,
    bool isSecure = false,
  }) => throw UnimplementedError();

  static FirebaseDataConnect instanceFor({
    CallerSDKType? sdkType,
    required ConnectorConfig connectorConfig,
    CacheSettings? cacheSettings,
  }) => throw UnimplementedError();
}

enum OptionalState { unset, set }

class Optional<T> {
  Optional(this.deserializer, this.serializer);

  Optional.optional(this.deserializer, this.serializer);

  OptionalState state = OptionalState.unset;
  DynamicSerializer<T> serializer;
  DynamicDeserializer<T> deserializer;

  set value(T? val) => throw UnimplementedError();
  T? get value => throw UnimplementedError();

  void fromJson(dynamic json) => throw UnimplementedError();

  dynamic toJson() => throw UnimplementedError();
}

dynamic nativeToJson<T>(T type) => throw UnimplementedError();

T nativeFromJson<T>(dynamic input) => throw UnimplementedError();

DynamicDeserializer<List<T>> listDeserializer<T>(
  DynamicDeserializer<T> deserializer,
) => throw UnimplementedError();

DynamicSerializer<List<T>> listSerializer<T>(DynamicSerializer<T> serializer) =>
    throw UnimplementedError();

class Timestamp {
  Timestamp(this.nanoseconds, this.seconds);

  Timestamp.fromJson(String date) {
    throw UnimplementedError();
  }

  String toJson() => throw UnimplementedError();

  DateTime toDateTime() => throw UnimplementedError();

  int nanoseconds = 0;
  int seconds = 0;
}

class AnyValue {
  AnyValue(this.value);

  AnyValue.fromJson(dynamic json) {
    throw UnimplementedError();
  }

  dynamic value;

  dynamic toJson() => throw UnimplementedError();
}

dynamic defaultSerializer(dynamic v) => throw UnimplementedError();

enum CacheStorage { persistent, memory }

enum QueryFetchPolicy { preferCache, cacheOnly, serverOnly }

@immutable
class CacheSettings {
  factory CacheSettings({CacheStorage? storage, Duration maxAge = Duration.zero}) =>
      throw UnimplementedError();

  CacheStorage get storage => throw UnimplementedError();
  Duration get maxAge => throw UnimplementedError();
}
