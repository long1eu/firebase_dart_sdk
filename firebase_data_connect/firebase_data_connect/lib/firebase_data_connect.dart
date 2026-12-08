/// FlutterFire's `firebase_data_connect` 0.4.2 as generated Data Connect code imports it, run by
/// the pure-Dart client `firebase_data_connect_dart`.
///
/// An app takes this package in place of FlutterFire's with a `dependency_overrides` entry (see
/// the README); the generated code compiles unchanged. The names and their export list are those
/// of FlutterFire's library. `FirebaseDataConnect.instanceFor` takes the FlutterFire
/// `FirebaseApp`; everything else comes from `package:firebase_data_connect_dart/flutterfire.dart`.
///
/// The configuration of this package (the signed-in user, App Check, the `firebase_core` of
/// Linux) is in `package:firebase_data_connect/firebase_data_connect_dart_setup.dart`, so that
/// this library adds no name to generated code.
library;

export 'package:firebase_data_connect_dart/flutterfire.dart'
    show
        AnyValue,
        CacheSettings,
        CacheStorage,
        CallerSDKType,
        ConnectorConfig,
        DataConnectError,
        DataConnectErrorCode,
        DataConnectFieldPathSegment,
        DataConnectListIndexPathSegment,
        DataConnectOperationError,
        DataConnectOperationFailureResponse,
        DataConnectOperationFailureResponseErrorInfo,
        DataSource,
        Deserializer,
        MutationRef,
        OperationRef,
        OperationResult,
        Optional,
        OptionalState,
        QueryFetchPolicy,
        QueryRef,
        QueryResult,
        Serializer,
        Timestamp,
        defaultSerializer,
        emptySerializer,
        listDeserializer,
        listSerializer,
        nativeFromJson,
        nativeToJson;

export 'src/firebase_data_connect.dart' show FirebaseDataConnect;
