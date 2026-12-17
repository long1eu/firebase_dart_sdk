/// Internal to the FlutterFire packages of the Firebase Dart SDK: the
/// identity of the platform app of a name, so that an object made for an app
/// never serves the next app of the same name. Not for application code; it
/// can change between versions.
library;

export 'src/app_identity.dart' show AppIdentity, AppSource;
