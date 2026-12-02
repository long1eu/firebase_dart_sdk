/// Sets up the pure-Dart Firebase clients in a Flutter app in one call.
///
/// ```dart
/// import 'package:firebase_flutter_dart/firebase_flutter_dart.dart';
/// import 'package:firebase_flutter_dart/firestore.dart';
///
/// Future<void> main() async {
///   final FirebaseFlutter firebase = await FirebaseFlutter.initialize(
///     const FirebaseOptions(apiKey: apiKey, appId: appId, projectId: projectId),
///   );
///   final FirebaseFirestore firestore = firebase.firestore();
///   runApp(MyApp(firestore: firestore, auth: firebase.auth));
/// }
/// ```
///
/// This library also exports `firebase_app_dart` (`FirebaseApp`, `FirebaseOptions`) and
/// `firebase_auth_providers_dart` (`FirebaseUserAuth` and its types). The products are in
/// their own libraries, `firestore.dart` and `database.dart`, because their names overlap
/// (`Query`, `Transaction`).
library;

export 'package:firebase_app_dart/firebase_app_dart.dart';
export 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';

export 'src/firebase_flutter.dart';
export 'src/flutter_platform_dependencies.dart';
