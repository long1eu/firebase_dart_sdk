# Basic Usage

```dart
ProbeConnectorConnector.instance.CreateOwner(createOwnerVariables).execute();
ProbeConnectorConnector.instance.CreateEverything(createEverythingVariables).execute();
ProbeConnectorConnector.instance.ListEverything(listEverythingVariables).execute();
ProbeConnectorConnector.instance.ListOwners().execute();
ProbeConnectorConnector.instance.ListOwnersLive().execute();

```

## Optional Fields

Some operations may have optional fields. In these cases, the Flutter SDK exposes a builder method, and will have to be set separately.

Optional fields can be discovered based on classes that have `Optional` object types.

This is an example of a mutation with an optional field:

```dart
await ProbeConnectorConnector.instance.ListEverything({ ... })
.color(...)
.execute();
```

Note: the above example is a mutation, but the same logic applies to query operations as well. Additionally, `createMovie` is an example, and may not be available to the user.

