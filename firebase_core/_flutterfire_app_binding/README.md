# _flutterfire_app_binding

Internal to the FlutterFire packages of this repository: it tells the FlutterFire app an object was made for from the
next app of the same name. This package is shared by `firebase_auth_dart_platform` and
`cloud_firestore_dart_flutterfire`, not for application code: it can change between versions, and the packages that use
it do not expose its types in their own API. It follows pub's version rules: a change that can break a dependent's
compile or behaviour bumps the second number (0.1.x to 0.2.0); an addition bumps the third.

The name is a working name until the first publish.

## What it holds

`AppIdentity`, the platform app of a name at the time an object was made for it:

- **Where it comes from.** `FirebasePlatform.instance.app(name)` when two lookups return the same object (the method
  channel core, the Dart cores of this repository). Otherwise, on the web, the JavaScript app of `firebase_core_web`
  (`getApp(name)`, compared with `===`). An app that is deleted and created again under its name is another object in
  each of them.
- **`AppIdentity.of(name, options, ...)`** returns the identity of the app `Firebase.app(name)` just returned with
  `options`, or throws:
  - a `FirebaseException` with the code `no-app` when `FirebasePlatform.instance.app(name)` throws;
  - a `FirebaseException` with the code `unsupported-core` when neither source gives a stable object, or when the app
    that identifies the name is not that app (Dart: name and options; JavaScript: name, `apiKey` and `appId`, a value
    the JavaScript options do not have counting as the empty string).

  The caller passes the plugin of the exception and the words of its text.
- **`isCurrent`** is false, for good, once a lookup throws or returns another object; **`end()`** ends an identity by
  hand.

There is no identity that is always current: the caller makes nothing where `of` throws.

## Limits

Two apps of one name with equal options in two cores cannot be told apart. A core that keeps one object per name for
good, also across a delete, has an identity that stays current for the next app of the name; a caller that must notice
compares the options of the app as well.

## Tests

```sh
flutter test
flutter test --platform chrome test/web
```

The Chrome tests load the JavaScript SDK of `firebase_core_web` from www.gstatic.com, as an app does.
