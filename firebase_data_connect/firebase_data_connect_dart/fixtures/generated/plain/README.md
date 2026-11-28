# probe_generated SDK

## Installation
```sh
flutter pub get firebase_data_connect
flutterfire configure
```
For more information, see [Flutter for Firebase installation documentation](https://firebase.google.com/docs/data-connect/flutter-sdk#use-core).

## Data Connect instance
Each connector creates a static class, with an instance of the `DataConnect` class that can be used to connect to your Data Connect backend and call operations.

### Connecting to the emulator

```dart
String host = 'localhost'; // or your host name
int port = 9399; // or your port number
ProbeConnectorConnector.instance.dataConnect.useDataConnectEmulator(host, port);
```

You can also call queries and mutations by using the connector class.
## Queries

### ListEverything
#### Required Arguments
```dart
// No required arguments
ProbeConnectorConnector.instance.listEverything().execute();
```

#### Optional Arguments
We return a builder for each query. For ListEverything, we created `ListEverythingBuilder`. For queries and mutations with optional parameters, we return a builder class.
The builder pattern allows Data Connect to distinguish between fields that haven't been set and fields that have been set to null. A field can be set by calling its respective setter method like below:
```dart
class ListEverythingVariablesBuilder {
  ...
 
  ListEverythingVariablesBuilder color(Color? t) {
   _color.value = t;
   return this;
  }
  ListEverythingVariablesBuilder opt(String? t) {
   _opt.value = t;
   return this;
  }

  ...
}
ProbeConnectorConnector.instance.listEverything()
.color(color)
.opt(opt)
.execute();
```

#### Return Type
`execute()` returns a `QueryResult<ListEverythingData, ListEverythingVariables>`
```dart
/// Result of an Operation Request (query/mutation).
class OperationResult<Data, Variables> {
  OperationResult(this.dataConnect, this.data, this.ref);
  Data data;
  OperationRef<Data, Variables> ref;
  FirebaseDataConnect dataConnect;
}

/// Result of a query request. Created to hold extra variables in the future.
class QueryResult<Data, Variables> extends OperationResult<Data, Variables> {
  QueryResult(super.dataConnect, super.data, super.ref);
}

final result = await ProbeConnectorConnector.instance.listEverything();
ListEverythingData data = result.data;
final ref = result.ref;
```

#### Getting the Ref
Each builder returns an `execute` function, which is a helper function that creates a `Ref` object, and executes the underlying operation.
An example of how to use the `Ref` object is shown below:
```dart
final ref = ProbeConnectorConnector.instance.listEverything().ref();
ref.execute();

ref.subscribe(...);
```


### ListOwners
#### Required Arguments
```dart
// No required arguments
ProbeConnectorConnector.instance.listOwners().execute();
```



#### Return Type
`execute()` returns a `QueryResult<ListOwnersData, void>`
```dart
/// Result of an Operation Request (query/mutation).
class OperationResult<Data, Variables> {
  OperationResult(this.dataConnect, this.data, this.ref);
  Data data;
  OperationRef<Data, Variables> ref;
  FirebaseDataConnect dataConnect;
}

/// Result of a query request. Created to hold extra variables in the future.
class QueryResult<Data, Variables> extends OperationResult<Data, Variables> {
  QueryResult(super.dataConnect, super.data, super.ref);
}

final result = await ProbeConnectorConnector.instance.listOwners();
ListOwnersData data = result.data;
final ref = result.ref;
```

#### Getting the Ref
Each builder returns an `execute` function, which is a helper function that creates a `Ref` object, and executes the underlying operation.
An example of how to use the `Ref` object is shown below:
```dart
final ref = ProbeConnectorConnector.instance.listOwners().ref();
ref.execute();

ref.subscribe(...);
```


### ListOwnersLive
#### Required Arguments
```dart
// No required arguments
ProbeConnectorConnector.instance.listOwnersLive().execute();
```



#### Return Type
`execute()` returns a `QueryResult<ListOwnersLiveData, void>`
```dart
/// Result of an Operation Request (query/mutation).
class OperationResult<Data, Variables> {
  OperationResult(this.dataConnect, this.data, this.ref);
  Data data;
  OperationRef<Data, Variables> ref;
  FirebaseDataConnect dataConnect;
}

/// Result of a query request. Created to hold extra variables in the future.
class QueryResult<Data, Variables> extends OperationResult<Data, Variables> {
  QueryResult(super.dataConnect, super.data, super.ref);
}

final result = await ProbeConnectorConnector.instance.listOwnersLive();
ListOwnersLiveData data = result.data;
final ref = result.ref;
```

#### Getting the Ref
Each builder returns an `execute` function, which is a helper function that creates a `Ref` object, and executes the underlying operation.
An example of how to use the `Ref` object is shown below:
```dart
final ref = ProbeConnectorConnector.instance.listOwnersLive().ref();
ref.execute();

ref.subscribe(...);
```

## Mutations

### CreateOwner
#### Required Arguments
```dart
String name = ...;
ProbeConnectorConnector.instance.createOwner(
  name: name,
).execute();
```



#### Return Type
`execute()` returns a `OperationResult<CreateOwnerData, CreateOwnerVariables>`
```dart
/// Result of an Operation Request (query/mutation).
class OperationResult<Data, Variables> {
  OperationResult(this.dataConnect, this.data, this.ref);
  Data data;
  OperationRef<Data, Variables> ref;
  FirebaseDataConnect dataConnect;
}

final result = await ProbeConnectorConnector.instance.createOwner(
  name: name,
);
CreateOwnerData data = result.data;
final ref = result.ref;
```

#### Getting the Ref
Each builder returns an `execute` function, which is a helper function that creates a `Ref` object, and executes the underlying operation.
An example of how to use the `Ref` object is shown below:
```dart
String name = ...;

final ref = ProbeConnectorConnector.instance.createOwner(
  name: name,
).ref();
ref.execute();
```


### CreateEverything
#### Required Arguments
```dart
String s = ...;
int i = ...;
double f = ...;
bool b = ...;
BigInt i64 = ...;
DateTime d = ...;
Timestamp ts = ...;
String u = ...;
Color color = ...;
String ownerId = ...;
ProbeConnectorConnector.instance.createEverything(
  s: s,
  i: i,
  f: f,
  b: b,
  i64: i64,
  d: d,
  ts: ts,
  u: u,
  color: color,
  ownerId: ownerId,
).execute();
```

#### Optional Arguments
We return a builder for each query. For CreateEverything, we created `CreateEverythingBuilder`. For queries and mutations with optional parameters, we return a builder class.
The builder pattern allows Data Connect to distinguish between fields that haven't been set and fields that have been set to null. A field can be set by calling its respective setter method like below:
```dart
class CreateEverythingVariablesBuilder {
  ...
   CreateEverythingVariablesBuilder a(AnyValue? t) {
   _a.value = t;
   return this;
  }
  CreateEverythingVariablesBuilder colors(List<Color>? t) {
   _colors.value = t;
   return this;
  }
  CreateEverythingVariablesBuilder tags(List<String>? t) {
   _tags.value = t;
   return this;
  }
  CreateEverythingVariablesBuilder opt(String? t) {
   _opt.value = t;
   return this;
  }

  ...
}
ProbeConnectorConnector.instance.createEverything(
  s: s,
  i: i,
  f: f,
  b: b,
  i64: i64,
  d: d,
  ts: ts,
  u: u,
  color: color,
  ownerId: ownerId,
)
.a(a)
.colors(colors)
.tags(tags)
.opt(opt)
.execute();
```

#### Return Type
`execute()` returns a `OperationResult<CreateEverythingData, CreateEverythingVariables>`
```dart
/// Result of an Operation Request (query/mutation).
class OperationResult<Data, Variables> {
  OperationResult(this.dataConnect, this.data, this.ref);
  Data data;
  OperationRef<Data, Variables> ref;
  FirebaseDataConnect dataConnect;
}

final result = await ProbeConnectorConnector.instance.createEverything(
  s: s,
  i: i,
  f: f,
  b: b,
  i64: i64,
  d: d,
  ts: ts,
  u: u,
  color: color,
  ownerId: ownerId,
);
CreateEverythingData data = result.data;
final ref = result.ref;
```

#### Getting the Ref
Each builder returns an `execute` function, which is a helper function that creates a `Ref` object, and executes the underlying operation.
An example of how to use the `Ref` object is shown below:
```dart
String s = ...;
int i = ...;
double f = ...;
bool b = ...;
BigInt i64 = ...;
DateTime d = ...;
Timestamp ts = ...;
String u = ...;
Color color = ...;
String ownerId = ...;

final ref = ProbeConnectorConnector.instance.createEverything(
  s: s,
  i: i,
  f: f,
  b: b,
  i64: i64,
  d: d,
  ts: ts,
  u: u,
  color: color,
  ownerId: ownerId,
).ref();
ref.execute();
```

