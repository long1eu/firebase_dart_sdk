// GENERATED from the README files by
// test/unit/api/readme_snippets_test.dart. Do not edit: change the README
// and regenerate (see that file).
//
// This file is only analyzed, never run.

// ignore_for_file: type=lint, unused_local_variable, unused_import
// ignore_for_file: unused_element

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:cloud_firestore_dart/cache_store.dart';
import 'package:cloud_firestore_dart/cache_store_testing.dart';
import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
import 'package:cloud_firestore_dart/indexeddb_cache.dart';
import 'package:cloud_firestore_dart/pipelines.dart';
import 'package:cloud_firestore_dart_sqlite/cloud_firestore_dart_sqlite.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_app_dart/platform_dependencies.dart';
import 'package:firebase_auth_providers_dart/adc.dart'; // needs dart:io
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:firebase_storage_dart/firebase_storage_dart.dart';
import 'package:firebase_storage_dart/io.dart';
import 'package:http/http.dart' as http;
import 'package:rxdart/rxdart.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

late FirebaseApp app;
late Firestore firestore;
late CollectionReference<Map<String, Object?>> users;
late Query<Map<String, Object?>> query;
late List<int> bundleBytes;
late String password;
late String keyFilePath;

class MyDatabase implements Database {
  MyDatabase(this.path);

  @override
  final String path; // the file Firestore.clearPersistence() deletes

  @override
  Future<void> execute(String statement, [List<Object?>? arguments]) async {}

  @override
  Future<List<Map<String, dynamic>>> query(String statement,
          [List<Object?>? arguments]) async =>
      <Map<String, dynamic>>[];

  @override
  Future<int> delete(String statement, [List<Object?>? arguments]) async => 0;

  @override
  void close() {}
}

class KeychainAuthStorage implements AuthStorage {
  @override
  Future<String?> read(String key) async { /* ... */ return null; } // null: no value

  @override
  Future<void> write(String key, String? value) async { /* null removes the key */ }
}

class Product {
  const Product({required this.name, required this.price});
  factory Product.fromMap(Map<String, Object?> data) =>
      Product(name: data['name']! as String, price: (data['price']! as num).toDouble());
  final String name;
  final double price;
  Map<String, Object?> toMap() => {'name': name, 'price': price};
}

class SortedMapStore implements CacheStore {
  final SplayTreeMap<Uint8List, Uint8List> _data =
      SplayTreeMap<Uint8List, Uint8List>(compareCacheStoreKeys);

  @override
  Future<void> open() async {}

  @override
  Future<void> close() async {}

  @override
  Future<Uint8List?> get(Uint8List key) async => _data[key];

  @override
  Future<List<CacheStoreEntry>> scan(Uint8List start, Uint8List end,
      {bool reverse = false, int? limit}) async {
    final Iterable<MapEntry<Uint8List, Uint8List>> range = _data.entries.where(
        (MapEntry<Uint8List, Uint8List> e) =>
            compareCacheStoreKeys(e.key, start) >= 0 &&
            compareCacheStoreKeys(e.key, end) < 0);
    final Iterable<MapEntry<Uint8List, Uint8List>> ordered =
        reverse ? range.toList().reversed : range;
    return <CacheStoreEntry>[
      for (final MapEntry<Uint8List, Uint8List> e
          in limit == null ? ordered : ordered.take(limit))
        CacheStoreEntry(e.key, e.value),
    ];
  }

  @override
  Future<void> write(List<CacheStoreEntry> puts, List<Uint8List> deletes) async {
    for (final CacheStoreEntry entry in puts) {
      _data[entry.key] = entry.value;
    }
    deletes.forEach(_data.remove);
  }
}

class AppDependencies extends PlatformDependencies {
  final BehaviorSubject<bool> connectivity = BehaviorSubject<bool>.seeded(true);

  @override
  BehaviorSubject<bool> get onNetworkConnected => connectivity;
}

class City {
  const City(this.name, this.population);
  factory City.fromMap(Map<String, Object?> m) =>
      City(m['name']! as String, m['population']! as int);
  final String name;
  final int population;
  Map<String, Object?> toMap() => {'name': name, 'population': population};
}

// ../../README.md#start-with-firestore-on-the-dart-vm/1
Future<void> rootReadme_start_with_firestore_on_the_dart_vm_1() async {
  final FirebaseApp app = FirebaseApp.withOptions(
    const FirebaseOptions(apiKey: 'demo-key', appId: '1:1234567890:dart:demo', projectId: 'demo-my-app'),
  );
  final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
    app: app,
    settings: Settings().withEmulator('127.0.0.1', 8080), // drop this line for a real project
  );

  await firestore.collection('users').doc('ada').set({'name': 'Ada', 'age': 36});
  firestore
      .collection('users')
      .where('age', isGreaterThan: 30)
      .snapshots()
      .listen((snapshot) => print(snapshot.docs.length));
}

// README.md#quickstart/1
Future<void> firestoreReadme_quickstart_1() async {
  Future<void> main() async {
    final app = FirebaseApp.withOptions(const FirebaseOptions(
        apiKey: '<API key>', appId: '1:1234567890:web:abc', projectId: 'my-project'));
    final firestore = FirebaseFirestore.instanceFor(app: app);
    await firestore.doc('cities/SF').set({'name': 'San Francisco', 'state': 'CA'});
    final cities = await firestore.collection('cities').where('state', isEqualTo: 'CA').get();
    print(cities.docs.map((city) => city.data()));
    await firestore.terminate(); // a VM program exits once its instances are terminated
  }
}

// ../../firebase_core/firebase_app_dart/README.md#quick-start/1
Future<void> appReadme_quick_start_1() async {
  // The default app. The values are in the Firebase console, Project settings, Your apps.
  final FirebaseApp app = FirebaseApp.withOptions(
    const FirebaseOptions(
      apiKey: '<YOUR_API_KEY>',
      appId: '1:1234567890:web:0123456789abcdef',
      projectId: 'my-project',
    ),
  );
  print(identical(FirebaseApp.instance, app)); // true

  // Set token providers on the app (app.authProvider = ...) here, before the service reads them.

  // Hand the app to a service.
  final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(app: app);
  await firestore.doc('greetings/first').set(<String, Object?>{'text': 'hello'});
  await firestore.terminate();
}

// ../../firebase_auth/firebase_auth_providers_dart/README.md#quick-start/1
Future<void> authProvidersReadme_quick_start_1() async {
  final FirebaseApp app = FirebaseApp.withOptions(
    const FirebaseOptions(
      apiKey: '<the Web API key of the project>',
      appId: '1:1234567890:dart:example',
      projectId: 'my-project',
    ),
  );
  // Before the Firestore instance is created: it becomes the token provider of the app.
  final FirebaseUserAuth auth = await FirebaseUserAuth.forApp(app);
  final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(app: app);

  await auth.signInWithEmailAndPassword(email: 'ada@example.com', password: password);
  await firestore.doc('users/${auth.uid}/notes/first').set({'text': 'hello'});
  await auth.signOut();
}

// ../../firebase_auth/firebase_auth_providers_dart/README.md#what-it-offers/1
Future<void> authProvidersReadme_what_it_offers_1() async {
  final FirebaseUserAuth auth = await FirebaseUserAuth.forApp(app);
  auth.authStateChanges().listen((AuthUser? user) => print(user?.uid ?? 'signed out'));

  // From Google Sign-In, or any other way your app signs the user in with Google.
  const String googleIdToken = '<a Google ID token>';
  final UserCredential result = await auth.signInWithCredential(
    GoogleAuthProvider.credential(idToken: googleIdToken),
  );
  print(result.additionalUserInfo?.isNewUser);
}

// ../../firebase_auth/firebase_auth_providers_dart/README.md#authenticator-app-second-factors-totp/1
Future<void> authProvidersReadme_authenticator_app_second_factors_totp_1() async {
  final FirebaseUserAuth auth = await FirebaseUserAuth.forApp(app);

  // Enrol: show the URI as a QR code (or the secret for typing in), then ask for a code of the app.
  final TotpSecret secret = await auth.startTotpEnrollment();
  print(secret.otpauthUri(issuer: 'My App')); // otpauth://totp/My%20App:ada@example.com?secret=...
  await auth.finalizeTotpEnrollment(secret, code: '123456', displayName: 'Phone');
  print(auth.currentUser!.enrolledFactors); // [MultiFactorInfo(totp, ...)]

  // Sign in: the first factor throws, the resolver finishes with a code.
  try {
    await auth.signInWithEmailAndPassword(email: 'ada@example.com', password: '<the password>');
  } on FirebaseAuthMultiFactorException catch (e) {
    // The code the user reads from the authenticator app.
    final UserCredential result = await e.resolver!.resolveSignInWithTotp('654321');
    print(result.user?.uid);
  }

  // Remove a factor (TOTP or SMS).
  await auth.unenrollMultiFactor(auth.currentUser!.enrolledFactors.first.uid);
}

// ../../firebase_auth/firebase_auth_providers_dart/README.md#phone-sign-in-and-sms-second-factors/1
Future<void> authProvidersReadme_phone_sign_in_and_sms_second_factors_1() async {
  final FirebaseUserAuth auth = await FirebaseUserAuth.forApp(app);
  const String codeFromYourTextField = '123456';

  // Sign in (or linkWithCredential, reauthenticateWithCredential, updatePhoneNumber with the same credential).
  final String verificationId = await auth.verifyPhoneNumber(
    '+15555550100',
    appVerification: AppVerification.recaptchaV2Loopback(),
  );
  await auth.signInWithCredential(
    PhoneAuthProvider.credential(
      verificationId: verificationId,
      verificationCode: codeFromYourTextField,
    ),
  );

  // A program without a code field: the reCAPTCHA page, then the code on the terminal or a small page.
  final PhoneAuthCredential credential = await auth.verifyPhoneNumberInteractively('+15555550100');

  // Enrol an SMS second factor (Identity Platform with SMS multi-factor enabled, a verified email address).
  final String enrolmentId = await auth.startPhoneEnrollment(
    '+15555550100',
    appVerification: AppVerification.recaptchaV2Loopback(),
  );
  await auth.finalizePhoneEnrollment(
    PhoneAuthProvider.credential(verificationId: enrolmentId, verificationCode: codeFromYourTextField),
    displayName: 'Work phone',
  );

  // Sign in with it.
  try {
    await auth.signInWithEmailAndPassword(email: 'ada@example.com', password: '<the password>');
  } on FirebaseAuthMultiFactorException catch (e) {
    final String signInId = await e.resolver!.startPhoneSignIn(
      appVerification: AppVerification.recaptchaV2Loopback(),
    );
    await e.resolver!.resolveSignInWithPhone(
      PhoneAuthProvider.credential(verificationId: signInId, verificationCode: codeFromYourTextField),
    );
  }
}

// ../../firebase_auth/firebase_auth_providers_dart/README.md#browser-sign-in-on-desktop-and-command-line/1
Future<void> authProvidersReadme_browser_sign_in_on_desktop_and_command_line_1() async {
  final FirebaseUserAuth auth = await FirebaseUserAuth.forApp(app);
  final UserCredential result = await auth.signInWithOAuthLoopback(
    OAuthLoopbackProvider.google(
      clientId: '<the client id of a "Desktop app" OAuth client>',
      clientSecret: '<its client secret>', // not confidential for a desktop client, says Google
    ),
  );
  print(result.user?.email);
}

// ../../firebase_auth/firebase_auth_providers_dart/README.md#browser-sign-in-on-desktop-and-command-line/2
Future<void> authProvidersReadme_browser_sign_in_on_desktop_and_command_line_2() async {
  final OAuthLoopbackProvider provider = OAuthLoopbackProvider.oidc(
    providerId: 'oidc.example',
    authorizationEndpoint: Uri.parse('https://idp.example.com/authorize'),
    tokenEndpoint: Uri.parse('https://idp.example.com/token'),
    clientId: '<the client id>',
    exchangeCode: (OAuthAuthorizationCode code) async {
      final http.Response response = await http.post(
        Uri.parse('https://api.example.com/oauth/exchange'),
        headers: <String, String>{'content-type': 'application/json'},
        body: jsonEncode(<String, String>{
          'code': code.code,
          'codeVerifier': code.codeVerifier,
          'redirectUri': code.redirectUri,
          'clientId': code.clientId,
        }),
      );
      if (response.statusCode != 200) {
        throw StateError('The exchange failed: ${response.statusCode}');
      }
      return jsonDecode(response.body) as Map<String, Object?>;
    },
  );
}

// ../../firebase_auth/firebase_auth_providers_dart/README.md#facebook-on-desktop-and-command-line-login-for-devices/1
Future<void> authProvidersReadme_facebook_on_desktop_and_command_line_login_for_devices_1() async {
  final FirebaseUserAuth auth = await FirebaseUserAuth.forApp(app);
  final UserCredential result = await auth.signInWithFacebookDevice(
    FacebookDeviceFlow(clientAccessToken: '<app id>|<client token>', scopes: <String>['public_profile']),
    // Without a presenter the code goes to the terminal; a desktop app shows it itself:
    presenter: DeviceCodeCallbackPresenter((DeviceCode code) => print(code)),
  );
  print(result.user?.uid);
}

// ../../firebase_auth/firebase_auth_providers_dart/README.md#sign-in-with-apple-on-every-platform/1
Future<void> authProvidersReadme_sign_in_with_apple_on_every_platform_1() async {
  final FirebaseUserAuth auth = await FirebaseUserAuth.forApp(app);
  final AppleRelay relay = AppleRelay(
    servicesId: 'com.example.app.web',
    returnUrl: Uri.parse('https://apple-relay.example.com/apple'),
  );
  if (canSignInWithApple(relay: relay)) {
    final UserCredential result = await auth.signInWithApple(relay: relay);
    print(result.user?.uid);
  }
}

// ../../firebase_auth/firebase_auth_providers_dart/README.md#sign-in-with-apple-on-every-platform/2
Future<void> authProvidersReadme_sign_in_with_apple_on_every_platform_2() async {
    final FirebaseUserAuth auth = await FirebaseUserAuth.forApp(app);
    final AppleRelay relay = AppleRelay(
      servicesId: 'com.example.app.web',
      returnUrl: Uri.parse('https://apple-relay.example.com/apple'),
    );
    final AppleSignInResult apple = await authorizeWithApple(relay: relay);
    await auth.reauthenticateWithCredential(apple.credential);
    final String? code = apple.authorizationCode;
    if (code != null) {
      await auth.revokeToken(code, redirectUri: apple.redirectUri);
    }
    await auth.deleteCurrentUser();
}

// ../../firebase_auth/firebase_auth_providers_dart/README.md#app-verification-and-the-loopback-recaptcha-page/1
Future<void> authProvidersReadme_app_verification_and_the_loopback_recaptcha_page_1() async {
  final AppVerification verification = AppVerification.recaptchaV2Loopback();
}

// ../../firebase_auth/firebase_auth_providers_dart/README.md#recaptcha-enterprise/1
Future<void> authProvidersReadme_recaptcha_enterprise_1() async {
  final FirebaseUserAuth auth = FirebaseUserAuth(
    apiKey: '<the Web API key of the project>',
    recaptchaEnterprise: RecaptchaEnterpriseVerification(
      (RecaptchaEnterpriseRequest request) => RecaptchaFlow.enterprise(
        siteKey: request.siteKey!,
        action: request.action.value,
      ).run(), // package:secure_flow: in the app's page on the web, a page on localhost elsewhere
    ),
  );
  final RecaptchaConfig config = await auth.initializeRecaptchaConfig();
  print(config.isAnyProviderEnabled);
}

// ../../docs/migrating_from_vm_packages.md#1-packages-and-imports/1
Future<void> migrationGuide_1_packages_and_imports_1() async {
}

// ../../docs/migrating_from_vm_packages.md#2-dart-3-and-null-safety/1
Future<void> migrationGuide_2_dart_3_and_null_safety_1() async {
  final DocumentSnapshot<Map<String, Object?>> snapshot =
      await users.doc('ada').get();
  final Map<String, Object?>? data = snapshot.data(); // null if it does not exist
  final int? age = data?['age'] as int?;
}

// ../../docs/migrating_from_vm_packages.md#3-creating-the-app/1
Future<void> migrationGuide_3_creating_the_app_1() async {
  app.setAutomaticDataCollectionEnabled(false);
}

// ../../docs/migrating_from_vm_packages.md#4-creating-the-firestore-instance/1
Future<void> migrationGuide_4_creating_the_firestore_instance_1() async {
  final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
    app: app,
    settings: Settings(cacheSettings: PersistentCacheSettings()),
    // openDatabase: yourOpener, see section 5
  );
}

// ../../docs/migrating_from_vm_packages.md#4-creating-the-firestore-instance/2
Future<void> migrationGuide_4_creating_the_firestore_instance_2() async {
  final FirebaseFirestore emulated = FirebaseFirestore.instanceFor(
    app: app,
    settings: Settings().withEmulator('127.0.0.1', 8080),
  );
}

// ../../docs/migrating_from_vm_packages.md#5-the-sqlite-opener-opendatabase--database/1
Future<void> migrationGuide_5_the_sqlite_opener_opendatabase__database_1() async {
}

// ../../docs/migrating_from_vm_packages.md#6-renamed-members-old-names-deprecated-still-working/1
Future<void> migrationGuide_6_renamed_members_old_names_deprecated_still_working_1() async {
  final QuerySnapshot<Map<String, Object?>> result = await firestore
      .collection('users')
      .where(FieldPath.documentId, isEqualTo: 'ada')
      .get(const GetOptions(source: Source.serverAndCache));
  for (final QueryDocumentSnapshot<Map<String, Object?>> doc in result.docs) {
    print(doc.reference.path);
  }
  await firestore.terminate();
}

// ../../docs/migrating_from_vm_packages.md#7-generic-references-and-snapshots/1
Future<void> migrationGuide_7_generic_references_and_snapshots_1() async {
  final DocumentReference<Map<String, Object?>> ref =
      firestore.collection('users').doc('ada');
  final DocumentSnapshot<Map<String, Object?>> snapshot = await ref.get();
}

// ../../docs/migrating_from_vm_packages.md#8-members-that-are-no-longer-public/1
Future<void> migrationGuide_8_members_that_are_no_longer_public_1() async {
  print('${firestore.projectId} / ${firestore.databaseId}');
}

// ../../docs/migrating_from_vm_packages.md#9-behaviour-changes-without-a-compile-error/1
Future<void> migrationGuide_9_behaviour_changes_without_a_compile_error_1() async {
    final configRef = firestore.doc('config/plans');
    final userRef = users.doc('ada');
    await firestore.runTransaction<void>((Transaction tx) async {
      final config = await tx.get(configRef);
      tx.update(userRef, <String, Object?>{'plan': config.data()!['plan']});
    });
}

// ../../docs/migrating_from_vm_packages.md#9-behaviour-changes-without-a-compile-error/2
Future<void> migrationGuide_9_behaviour_changes_without_a_compile_error_2() async {
    await firestore.runTransaction<void>(
      (Transaction tx) async {},
      maxAttempts: 6,
    );
}

// ../../docs/migrating_from_vm_packages.md#9-behaviour-changes-without-a-compile-error/3
Future<void> migrationGuide_9_behaviour_changes_without_a_compile_error_3() async {
    await firestore.terminate();
    try {
      await users.doc('ada').get();
    } on FirestoreException catch (e) {
      print(e.errorCode == FirestoreErrorCode.failedPrecondition); // true
    }
}

// ../../docs/guides/api_keys.md#dart/1
Future<void> apiKeysGuide_dart_1() async {
  final FirebaseApp limited = FirebaseApp.withOptions(
    const FirebaseOptions(
      apiKey: '<the API key of the app>',
      appId: '1:1234567890:android:abc',
      projectId: 'my-project',
      androidPackageName: 'com.example.app',
      androidCertSha1: '0123456789abcdef0123456789abcdef01234567',
    ),
  );
  print(limited.options.apiKeyHeaders.keys); // (X-Android-Package, X-Android-Cert)
}

// ../../docs/guides/api_keys.md#flutter/1
Future<void> apiKeysGuide_flutter_1() async {
  if (Platform.isAndroid) {
    FirebaseOptions.setAndroidApp(
      packageName: 'com.example.app',
      certSha1: '0123456789abcdef0123456789abcdef01234567',
    );
  }
  // then Firebase.initializeApp(...) and runApp(...)
}

// ../../docs/guides/authentication.md#with-firestore/1
Future<void> authenticationGuide_with_firestore_1() async {
  // A signed-in Firebase Auth user: the security rules see request.auth.
  final auth = await FirebaseUserAuth.forApp(app);
  final firestore = FirebaseFirestore.instanceFor(app: app);
  await auth.signInWithEmailAndPassword(email: 'ada@example.com', password: 'the password'); // or signInAnonymously(), ...

  // A server (bypasses security rules; access is decided by IAM):
  //   app.authProvider = OAuthTokenProvider.serviceAccount(serviceAccountJson);
  //   app.authProvider = applicationDefaultCredentials();   // package:.../adc.dart
}

// ../../docs/guides/authentication.md#a-signed-in-user/1
Future<void> authenticationGuide_a_signed_in_user_1() async {
  final app = FirebaseApp.withOptions(const FirebaseOptions(
    apiKey: '<the Web API key of the project>',
    appId: '1:1234567890:dart:example',
    projectId: 'my-project',
  ));

  // Before the Firestore instance is created: it becomes the token provider of the app.
  final auth = await FirebaseUserAuth.forApp(app);
  final firestore = FirebaseFirestore.instanceFor(app: app);

  await auth.signInWithEmailAndPassword(email: 'ada@example.com', password: password);
  // or: auth.signInAnonymously(), auth.createUserWithEmailAndPassword(...),
  //     auth.signInWithCustomToken(tokenFromYourServer)

  await firestore.doc('users/${auth.uid}/notes/first').set({'text': 'hello'});

  await auth.signOut();
}

// ../../docs/guides/authentication.md#email-link-passwordless/1
Future<void> authenticationGuide_email_link_passwordless_1() async {
  final auth = await FirebaseUserAuth.forApp(app);
  const settings = ActionCodeSettings(
    url: 'https://my-project.web.app/finish-sign-in', // must be an authorized domain
    handleCodeInApp: true, // required for a sign-in link
  );
  await auth.sendSignInLinkToEmail(email: 'ada@example.com', actionCodeSettings: settings);
  // Keep the address until the link comes back (the backend wants it again).

  // Later, with the link the app received:
  const link = '<the link of the email>';
  if (auth.isSignInWithEmailLink(link)) {
    await auth.signInWithEmailLink(email: 'ada@example.com', emailLink: link);
  }
}

// ../../docs/guides/authentication.md#federated-providers-bring-your-own-token/1
Future<void> authenticationGuide_federated_providers_bring_your_own_token_1() async {
  final auth = await FirebaseUserAuth.forApp(app);
  const googleIdToken = '<an ID token from Google Sign-In>';
  const appleIdToken = '<an ID token from Sign in with Apple>';
  const rawNonce = '<the nonce whose SHA-256 the app sent to Apple>';
  const oidcIdToken = '<an ID token of your OpenID Connect provider>';

  await auth.signInWithCredential(GoogleAuthProvider.credential(idToken: googleIdToken));
  await auth.signInWithCredential(AppleAuthProvider.credentialWithIdToken(appleIdToken, rawNonce));
  await auth.signInWithCredential(OAuthProvider('oidc.my-provider').credential(idToken: oidcIdToken));
  // Access tokens: FacebookAuthProvider.credential(token), GithubAuthProvider.credential(token),
  // TwitterAuthProvider.credential(accessToken: ..., secret: ...), YahooAuthProvider.credential(token).
}

// ../../docs/guides/authentication.md#federated-providers-bring-your-own-token/2
Future<void> authenticationGuide_federated_providers_bring_your_own_token_2() async {
  final auth = await FirebaseUserAuth.forApp(app);
  const googleIdToken = '<an ID token from Google Sign-In>';
  try {
    await auth.signInWithCredential(GoogleAuthProvider.credential(idToken: googleIdToken));
  } on FirebaseAuthException catch (e) {
    if (e.code == 'account-exists-with-different-credential' && e.credential != null) {
      await auth.signInWithEmailAndPassword(email: e.email!, password: password);
      await auth.linkWithCredential(e.credential!);
    }
  }
}

// ../../docs/guides/authentication.md#facebook-on-desktop-and-command-line/1
Future<void> authenticationGuide_facebook_on_desktop_and_command_line_1() async {
  final auth = await FirebaseUserAuth.forApp(app);
  final result = await auth.signInWithFacebookDevice(
    FacebookDeviceFlow(clientAccessToken: '<app id>|<client token>'),
  );
  print(result.user?.uid);
}

// ../../docs/guides/authentication.md#sign-in-with-apple-on-desktops/1
Future<void> authenticationGuide_sign_in_with_apple_on_desktops_1() async {
  final auth = await FirebaseUserAuth.forApp(app);
  final relay = AppleRelay(
    servicesId: 'com.example.app.web',
    returnUrl: Uri.parse('https://apple-relay.example.com/apple'),
  );
  final result = await auth.signInWithApple(relay: relay);
  print(result.user?.uid);
}

// ../../docs/guides/authentication.md#keeping-the-user-signed-in/1
Future<void> authenticationGuide_keeping_the_user_signed_in_1() async {
  final auth = await FirebaseUserAuth.forApp(app,
      storage: FileAuthStorage('${Platform.environment['HOME']}/.config/my_tool/session.json'));
  // auth.currentUser is the user of the last run, if there was one.
}

// ../../docs/guides/authentication.md#keeping-the-user-signed-in/2
Future<void> authenticationGuide_keeping_the_user_signed_in_2() async {
}

// ../../docs/guides/authentication.md#the-auth-emulator/1
Future<void> authenticationGuide_the_auth_emulator_1() async {
  final auth = await FirebaseUserAuth.forApp(app,
      emulatorHost: FirebaseUserAuth.emulatorHostFromEnvironment); // FIREBASE_AUTH_EMULATOR_HOST
  // or emulatorHost: '127.0.0.1:9099'
}

// ../../docs/guides/authentication.md#a-server-service-account-or-application-default-credentials/1
Future<void> authenticationGuide_a_server_service_account_or_application_default_credentials_1() async {
  final app = FirebaseApp.withOptions(const FirebaseOptions(
    apiKey: '',                  // an empty key is not sent; any other key is, with each request
    appId: '1:1234567890:dart:server',
    projectId: 'my-project',
  ));

  // Application Default Credentials: GOOGLE_APPLICATION_CREDENTIALS, gcloud, or the metadata server.
  app.authProvider = applicationDefaultCredentials();

  // Or a service account key (the decoded JSON of the key file, or its content as a string):
  app.authProvider = OAuthTokenProvider.serviceAccount(
      jsonDecode(File(keyFilePath).readAsStringSync()));

  final firestore = FirebaseFirestore.instanceFor(app: app);
}

// ../../docs/guides/cookbook.md#page-through-a-large-result/1
Future<void> cookbookGuide_page_through_a_large_result_1() async {
  final ordered = firestore.collection('posts').orderBy('day');
  DocumentSnapshot<Map<String, Object?>>? last;
  while (true) {
    var page = ordered.limit(20);
    if (last != null) page = page.startAfterDocument(last);
    final snapshot = await page.get();
    if (snapshot.isEmpty) break;
    // ... show snapshot.docs ...
    if (snapshot.length < 20) break; // a short page is the last one
    last = snapshot.docs.last;
  }
}

// ../../docs/guides/cookbook.md#an-infinite-list-that-stays-live/1
Future<void> cookbookGuide_an_infinite_list_that_stays_live_1() async {
  final ordered = firestore.collection('messages').orderBy('rank');
  final pages = <StreamSubscription<QuerySnapshot<Map<String, Object?>>>>[];
  DocumentSnapshot<Map<String, Object?>>? end;

  // Called when the user reaches the bottom of the list.
  Future<void> loadNextPage() async {
    var next = ordered.limit(20);
    if (end != null) next = next.startAfterDocument(end!);
    final first = await next.get();
    if (first.isEmpty) return;
    end = first.docs.last;
    pages.add(ordered
        .startAtDocument(first.docs.first)
        .endAtDocument(first.docs.last)
        .snapshots()
        .listen((snapshot) {
      // ... replace the rows of this page with snapshot.docs ...
    }));
  }
}

// ../../docs/guides/cookbook.md#count-and-add-up-without-downloading/1
Future<void> cookbookGuide_count_and_add_up_without_downloading_1() async {
  final orders = firestore.collection('orders');
  final count = (await orders.count().get()).count;

  final revenue = AggregateField.sum('total');
  final average = AggregateField.average('total');
  final paid = await orders
      .where('status', isEqualTo: 'paid')
      .aggregate([AggregateField.count(), revenue, average])
      .get();
  print('${paid.count} paid, ${paid.get(revenue)} in total, ${paid.get(average)} each');
}

// ../../docs/guides/cookbook.md#a-counter/1
Future<void> cookbookGuide_a_counter_1() async {
  final page = firestore.collection('pages').doc('home');
  await page.update({'views': FieldValue.increment(1)});

  // Distributed: one of several shard documents per write, the total from a sum.
  final shards = page.collection('shards'); // shards '0' to '3' created with {'count': 0}
  await shards
      .doc('${Random().nextInt(4)}')
      .update({'count': FieldValue.increment(1)});
  final total = AggregateField.sum('count');
  final views = (await shards.aggregate([total]).get()).get(total);
}

// ../../docs/guides/cookbook.md#add-to-and-remove-from-an-array/1
Future<void> cookbookGuide_add_to_and_remove_from_an_array_1() async {
  final post = firestore.collection('posts').doc('hello');
  await post.update({'tags': FieldValue.arrayUnion(['news', 'firestore'])});
  await post.update({'tags': FieldValue.arrayRemove(['news'])});
}

// ../../docs/guides/cookbook.md#server-timestamps-before-the-server-answers/1
Future<void> cookbookGuide_server_timestamps_before_the_server_answers_1() async {
  final note = firestore.collection('notes').doc('n1');
  note.snapshots(includeMetadataChanges: true).listen((snapshot) {
    final Object? exact = snapshot['updatedAt']; // null while the write is pending
    final Object? estimate =
        snapshot.get('updatedAt', serverTimestamps: ServerTimestampBehavior.estimate); // the local clock
    final Object? previous =
        snapshot.get('updatedAt', serverTimestamps: ServerTimestampBehavior.previous); // the value before
    final bool pending = snapshot.metadata.hasPendingWrites;
  });
  await note.update({'text': 'second', 'updatedAt': FieldValue.serverTimestamp()});
}

// ../../docs/guides/cookbook.md#a-typed-model/1
Future<void> cookbookGuide_a_typed_model_1() async {
}

// ../../docs/guides/cookbook.md#a-typed-model/2
Future<void> cookbookGuide_a_typed_model_2() async {
  final products = firestore.collection('products').withConverter<Product>(
        fromFirestore: (snapshot, options) => Product.fromMap(snapshot.data()!),
        toFirestore: (product, options) => product.toMap(),
      );
  await products.doc('pen').set(const Product(name: 'Pen', price: 1.5));
  final Product pen = (await products.doc('pen').get()).data()!;
  final expensive = await products.where('price', isGreaterThan: 10).get();
  await products.doc('pen').update({'price': 2}); // update still takes a map
}

// ../../docs/guides/cookbook.md#query-every-subcollection-with-one-name/1
Future<void> cookbookGuide_query_every_subcollection_with_one_name_1() async {
  final byAda = await firestore
      .collectionGroup('reviews')
      .where('author', isEqualTo: 'ada')
      .get();
  for (final review in byAda) {
    print('${review.reference.parent.parent!.id}: ${review['stars']}'); // the product's id
  }
}

// ../../docs/guides/cookbook.md#match-one-of-several-values/1
Future<void> cookbookGuide_match_one_of_several_values_1() async {
  final users = firestore.collection('users');
  final ids = <String>[/* the document ids you want */];
  final teams = await users.where('team', whereIn: ['team1', 'team2']).get();
  final coders = await users.where('skills', arrayContainsAny: ['dart', 'go']).get();

  // More than 30 values: one query per chunk of 30, merged by document id.
  final found = <String, QueryDocumentSnapshot<Map<String, Object?>>>{};
  for (var i = 0; i < ids.length; i += 30) {
    final chunk = ids.sublist(i, i + 30 > ids.length ? ids.length : i + 30);
    for (final doc in await users.where(FieldPath.documentId, whereIn: chunk).get()) {
      found[doc.id] = doc;
    }
  }
}

// ../../docs/guides/cookbook.md#or-across-different-fields/1
Future<void> cookbookGuide_or_across_different_fields_1() async {
  final tasks = firestore.collection('tasks');
  final mineOrUrgent = await tasks
      .where(Filter.or([
        Filter('owner', isEqualTo: 'ada'),
        Filter('priority', isGreaterThanOrEqualTo: 3),
      ]))
      .get();
  final openOnes = await tasks
      .where(Filter.and([
        Filter.or([
          Filter('owner', isEqualTo: 'ada'),
          Filter('priority', isGreaterThanOrEqualTo: 3),
        ]),
        Filter('done', isEqualTo: false),
      ]))
      .get();
}

// ../../docs/guides/cookbook.md#import-many-documents/1
Future<void> cookbookGuide_import_many_documents_1() async {
  final rows = <Map<String, Object?>>[/* from a file, an API, another database */];
  final cities = firestore.collection('cities');
  for (var start = 0; start < rows.length; start += 400) {
    final end = start + 400 > rows.length ? rows.length : start + 400;
    final batch = firestore.batch();
    for (final row in rows.sublist(start, end)) {
      batch.set(cities.doc(row['id']! as String), {'name': row['name'], 'population': row['pop']});
    }
    await batch.commit();
    print('written $end of ${rows.length}');
  }
}

// ../../docs/guides/cookbook.md#move-a-value-between-two-documents/1
Future<void> cookbookGuide_move_a_value_between_two_documents_1() async {
  Future<int> moveStock(DocumentReference<Map<String, Object?>> from,
      DocumentReference<Map<String, Object?>> to, int amount) {
    return firestore.runTransaction<int>((transaction) async {
      final source = await transaction.get(from); // all reads first
      final target = await transaction.get(to);
      final available = source.get('stock') as int? ?? 0;
      if (available < amount) throw StateError('only $available left');
      transaction
        ..update(from, {'stock': available - amount})
        ..set(to, {'stock': ((target.get('stock') as int?) ?? 0) + amount}, const SetOptions(merge: true));
      return available - amount;
    });
  }
}

// ../../docs/guides/cookbook.md#a-consistent-report/1
Future<void> cookbookGuide_a_consistent_report_1() async {
  final accounts = firestore.collection('accounts');
  final orders = firestore.collection('orders');
  final report = await firestore.runTransaction((transaction) async {
    final account = await transaction.get(accounts.doc('ada'));
    final list = await transaction.getQuery(orders.where('account', isEqualTo: 'ada'));
    final spent = AggregateField.sum('total');
    final sum = await transaction.getAggregate(
        orders.where('account', isEqualTo: 'ada').aggregate([spent]));
    return '${account.get('credit')} credit, ${list.length} orders, ${sum.get(spent)} spent';
  }, readOnly: true);
}

// ../../docs/guides/cookbook.md#delete-a-collection/1
Future<void> cookbookGuide_delete_a_collection_1() async {
  Future<int> deleteCollection(CollectionReference<Map<String, Object?>> collection) async {
    var deleted = 0;
    while (true) {
      final page = await collection.limit(200).get(const GetOptions(source: Source.server));
      if (page.isEmpty) return deleted;
      final batch = collection.firestore.batch();
      for (final doc in page) {
        batch.delete(doc.reference);
      }
      await batch.commit();
      deleted += page.length;
    }
  }
}

// ../../docs/guides/cookbook.md#listen-to-the-cache-only/1
Future<void> cookbookGuide_listen_to_the_cache_only_1() async {
  final theme = firestore.collection('settings').doc('theme');
  theme
      .snapshots(source: ListenSource.cache)
      .listen((snapshot) => print(snapshot['mode']));

  // A one-time read that only asks the server (and fills the cache):
  final fresh = await theme.get(const GetOptions(source: Source.server));
}

// ../../docs/guides/cookbook.md#offline-state-pending-writes-and-a-clean-exit/1
Future<void> cookbookGuide_offline_state_pending_writes_and_a_clean_exit_1() async {
  final todos = firestore.collection('todos');
  todos.snapshots(includeMetadataChanges: true).listen((snapshot) {
    final offline = snapshot.metadata.isFromCache; // offline, or not synced yet
    for (final doc in snapshot) {
      final saving = doc.metadata.hasPendingWrites; // a local change the server has not confirmed
      // ... draw doc with a "saving" mark when `saving` ...
    }
  });

  // Optimistic UI: do not await the write; the listener shows it at once.
  unawaited(todos.doc('eggs').set({'title': 'Buy eggs'}));

  // Before exiting: wait until the server has every write made so far.
  await firestore.waitForPendingWrites();
  await firestore.terminate();
}

// ../../docs/guides/cookbook.md#nearest-neighbours/1
Future<void> cookbookGuide_nearest_neighbours_1() async {
  final recipes = firestore.collection('recipes');
  await recipes.doc('pancakes').set({
    'meal': 'breakfast',
    'embedding': VectorValue([0.9, 0.1, 0.0]), // a vector, not a plain array
  });
  final nearest = await recipes
      .where('meal', isEqualTo: 'breakfast') // filters apply before the search
      .findNearest(vectorField: 'embedding', queryVector: [1.0, 0.2, 0.0], limit: 5, distanceMeasure: DistanceMeasure.cosine,
          distanceResultField: 'distance')
      .get();
  for (final doc in nearest) {
    print('${doc.id}: ${doc.get('distance')}');
  }
}

// ../../docs/guides/cookbook.md#export-a-query-result-to-json/1
Future<void> cookbookGuide_export_a_query_result_to_json_1() async {
  final snapshot = await firestore.collection('events').orderBy('at').get();
  await File('events.json').writeAsString(jsonEncode(snapshot.toJson()));

  // Later, or in another process:
  final json = jsonDecode(await File('events.json').readAsString()) as Map<String, Object?>;
  final restored = QuerySnapshot<Map<String, Object?>>.fromJson(firestore, json);
}

// ../../docs/guides/custom_cache_store.md#a-cache-in-your-own-storage/1
Future<void> customCacheStoreGuide_a_cache_in_your_own_storage_1() async {
  Future<void> withMyStore(CacheStore store) async {
    final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
      app: app,
      settings: Settings(cacheSettings: keyValueCacheSettings(store: store)),
    );
    await firestore.collection('notes').add(<String, Object?>{'text': 'kept in my store'});
  }
}

// ../../docs/guides/custom_cache_store.md#the-contract/1
Future<void> customCacheStoreGuide_the_contract_1() async {
}

// ../../docs/guides/custom_cache_store.md#checking-a-store/1
Future<void> customCacheStoreGuide_checking_a_store_1() async {
  void checkMyStore(CacheStore Function() newEmptyStore) {
    for (final CacheStoreCheck check in cacheStoreConformanceChecks) {
      test(check.name, () => check.run(newEmptyStore));
    }
  }
}

// ../../docs/guides/emulator_and_testing.md#connect-to-it/1
Future<void> emulatorAndTestingGuide_connect_to_it_1() async {
  final FirebaseApp app = FirebaseApp.withOptions(
    const FirebaseOptions(
      apiKey: 'demo-key', // the emulator accepts any key and application id
      appId: '1:1234567890:dart:demo',
      projectId: 'demo-my-app',
    ),
  );
  final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
    app: app,
    settings: Settings().withEmulator('127.0.0.1', 8080),
  );
}

// ../../docs/guides/emulator_and_testing.md#connect-to-it/2
Future<void> emulatorAndTestingGuide_connect_to_it_2() async {
  final String? emulator = Platform.environment['FIRESTORE_EMULATOR_HOST']; // host:port
  final Settings settings = emulator == null
      ? Settings()
      : Settings().withEmulator(
          emulator.substring(0, emulator.lastIndexOf(':')),
          int.parse(emulator.substring(emulator.lastIndexOf(':') + 1)),
        );
}

// ../../docs/guides/emulator_and_testing.md#security-rules-as-a-user/1
Future<void> emulatorAndTestingGuide_security_rules_as_a_user_1() async {
  final FirebaseFirestore asAlice = FirebaseFirestore.instanceFor(
    app: FirebaseApp.withOptions(app.options, name: 'alice'),
    settings: Settings().withEmulator('127.0.0.1', 8080, mockUserToken: {'sub': 'alice'}),
  );
}

// ../../docs/guides/emulator_and_testing.md#tests-with-packagetest/1
Future<void> emulatorAndTestingGuide_tests_with_packagetest_1() async {
  late FirebaseFirestore db;
  int instances = 0;

  setUp(() {
    // A new app name gives each test its own instance (and its own cache).
    final FirebaseApp testApp = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: 'demo-key',
        appId: '1:1234567890:dart:test',
        projectId: 'demo-my-app',
      ),
      name: 'test-${instances++}',
    );
    db = FirebaseFirestore.instanceFor(
      app: testApp,
      settings: Settings().withEmulator('127.0.0.1', 8080),
    );
  });

  tearDown(() async {
    await db.terminate();
    await db.clearPersistence();
  });

  test('writes and reads a document', () async {
    // A collection name of its own keeps tests independent on a shared emulator.
    final DocumentReference<Map<String, Object?>> doc =
        db.collection('test-${DateTime.now().microsecondsSinceEpoch}').doc('a');
    await doc.set({'n': 1});
    expect((await doc.get()).data(), {'n': 1});
  });
}

// ../../docs/guides/error_handling.md#the-error-types/1
Future<void> errorHandlingGuide_the_error_types_1() async {
  try {
    await firestore.doc('cities/LA').update({'visited': true});
  } on FirestoreException catch (e) {
    if (e.errorCode == FirestoreErrorCode.notFound) {
      await firestore.doc('cities/LA').set({'visited': true});
    } else {
      rethrow;
    }
  }
}

// ../../docs/guides/error_handling.md#writes-while-offline/1
Future<void> errorHandlingGuide_writes_while_offline_1() async {
  // The change is in the cache now; the future completes when the backend has it.
  unawaited(
    firestore.doc('cities/SF').set({'name': 'San Francisco'}).catchError(
      (Object e) => print('the backend rejected the write: $e'),
    ),
  );

  // Listeners say which snapshots hold writes that the backend has not seen yet.
  firestore.doc('cities/SF').snapshots(includeMetadataChanges: true).listen(
    (DocumentSnapshot<Map<String, Object?>> snapshot) {
      print('pending: ${snapshot.metadata.hasPendingWrites}');
    },
    onError: (Object e) => print('listener failed: $e'),
  );
}

// ../../docs/guides/error_handling.md#permission-denied-on-a-listener/1
Future<void> errorHandlingGuide_permission_denied_on_a_listener_1() async {
  StreamSubscription<QuerySnapshot<Map<String, Object?>>> listen() {
    return users.snapshots().listen(
      (QuerySnapshot<Map<String, Object?>> snapshot) {
        print('${snapshot.docs.length} users');
      },
      onError: (Object error) {
        if (error is FirestoreException &&
            error.errorCode == FirestoreErrorCode.permissionDenied) {
          // The stream is closed. Listen again once the user may read the data,
          // for example after a sign-in.
          print('not allowed to read users');
        } else {
          print('listener failed: $error');
        }
      },
    );
  }

  final StreamSubscription<QuerySnapshot<Map<String, Object?>>> subscription = listen();
}

// ../../docs/guides/error_handling.md#transactions-retries-and-the-attempt-limit/1
Future<void> errorHandlingGuide_transactions_retries_and_the_attempt_limit_1() async {
  final int total = await firestore.runTransaction(
    (Transaction transaction) async {
      final DocumentSnapshot<Map<String, Object?>> counter =
          await transaction.get(firestore.doc('counters/visits'));
      final int value = ((counter.data()?['value'] as int?) ?? 0) + 1;
      transaction.set(firestore.doc('counters/visits'), {'value': value});
      return value;
    },
    maxAttempts: 10,
  );
}

// ../../docs/guides/error_handling.md#retrying-calls-yourself/1
Future<void> errorHandlingGuide_retrying_calls_yourself_1() async {
  bool isRetryable(FirestoreException error) {
    switch (error.errorCode) {
      case FirestoreErrorCode.unavailable:
      case FirestoreErrorCode.deadlineExceeded:
      case FirestoreErrorCode.resourceExhausted:
      case FirestoreErrorCode.internal:
      case FirestoreErrorCode.aborted:
        return true;
      default:
        return false;
    }
  }

  Future<T> withRetry<T>(
    Future<T> Function() operation, {
    int maxAttempts = 5,
    Duration initialDelay = const Duration(seconds: 1),
  }) async {
    final Random random = Random();
    Duration delay = initialDelay;
    for (int attempt = 1; ; attempt++) {
      try {
        return await operation();
      } on FirestoreException catch (error) {
        if (attempt >= maxAttempts || !isRetryable(error)) {
          rethrow;
        }
        await Future<void>.delayed(delay * (0.5 + random.nextDouble()));
        delay *= 1.5;
      }
    }
  }

  final AggregateQuerySnapshot count = await withRetry(() => users.count().get());
  print(count.count);
}

// ../../docs/guides/firebase_app.md#the-options/1
Future<void> firebaseAppGuide_the_options_1() async {
  final FirebaseApp defaultApp = FirebaseApp.withOptions(
    const FirebaseOptions(
      apiKey: '<YOUR_API_KEY>',
      appId: '1:1234567890:web:0123456789abcdef',
      projectId: 'my-project',
    ),
  );

  // More apps, for other projects or other users, have names of their own.
  final FirebaseApp secondary = FirebaseApp.withOptions(
    const FirebaseOptions(
      apiKey: '<YOUR_API_KEY>',
      appId: '1:1234567890:dart:secondary',
      projectId: 'other-project',
    ),
    name: 'secondary',
  );
  print(identical(FirebaseApp.instance, defaultApp)); // true
  print(identical(Firebase.app('secondary'), secondary)); // true
}

// ../../docs/guides/firebase_app.md#platform-dependencies/1
Future<void> firebaseAppGuide_platform_dependencies_1() async {
  final AppDependencies dependencies = AppDependencies();
  final FirebaseApp connectedApp = FirebaseApp.withOptions(
    const FirebaseOptions(
      apiKey: '<YOUR_API_KEY>',
      appId: '1:1234567890:dart:example',
      projectId: 'my-project',
    ),
    name: 'connected',
    dependencies: dependencies,
  );

  // From the plugin's callback:
  dependencies.connectivity.add(true);
}

// ../../docs/guides/for_ai_agents.md#a-dart-cli-or-server-against-the-emulator/1
Future<void> forAiAgentsGuide_a_dart_cli_or_server_against_the_emulator_1() async {
  Future<void> main() async {
    // Synchronous. A `demo-` project id keeps the emulator away from real projects; the emulator
    // accepts any API key and application id.
    final FirebaseApp app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: 'demo-key',
        appId: '1:1234567890:dart:demo',
        projectId: 'demo-my-app',
      ),
    );

    // The package does not read FIRESTORE_EMULATOR_HOST itself.
    final String emulator = Platform.environment['FIRESTORE_EMULATOR_HOST'] ?? '127.0.0.1:8080';
    final int colon = emulator.lastIndexOf(':');
    final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
      app: app,
      settings: Settings().withEmulator(
        emulator.substring(0, colon),
        int.parse(emulator.substring(colon + 1)),
      ),
    );

    try {
      final CollectionReference<Map<String, Object?>> users = firestore.collection('users');
      await users.doc('ada').set(<String, Object?>{'name': 'Ada', 'age': 36});
      await users.doc('ada').update(<String, Object?>{'age': FieldValue.increment(1)});

      final DocumentSnapshot<Map<String, Object?>> ada = await users.doc('ada').get();
      print('${ada.id}: ${ada.data()}');

      final QuerySnapshot<Map<String, Object?>> adults = await users
          .where('age', isGreaterThanOrEqualTo: 18)
          .orderBy('age', descending: true)
          .limit(10)
          .get();
      for (final QueryDocumentSnapshot<Map<String, Object?>> doc in adults.docs) {
        print('${doc.id} ${doc.data()['name']}');
      }
    } on FirestoreException catch (e) {
      stderr.writeln('Firestore failed: ${e.code} ${e.message}');
      exitCode = 1;
    } finally {
      // Without this the open gRPC channel keeps the process alive.
      await firestore.terminate();
    }
  }
}

// ../../docs/guides/for_ai_agents.md#a-server-with-application-default-credentials/1
Future<void> forAiAgentsGuide_a_server_with_application_default_credentials_1() async {
  Future<void> main() async {
    final FirebaseApp app = FirebaseApp.withOptions(
      FirebaseOptions(
        apiKey: '', // an empty key is not sent
        appId: '1:1234567890:dart:server', // any unique id works on a server
        projectId: Platform.environment['FIREBASE_PROJECT_ID'] ?? 'my-project',
      ),
    );

    // Before FirebaseFirestore.instanceFor. GOOGLE_APPLICATION_CREDENTIALS, then gcloud's application
    // default login, then the metadata server (Cloud Run, Compute Engine, GKE).
    // These credentials bypass security rules; IAM decides (role Cloud Datastore User).
    app.authProvider = applicationDefaultCredentials();

    // One instance for the whole process, shared by every request. No openDatabase: nothing is
    // written to disk, and eager garbage collection drops documents no listener needs.
    final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
      app: app,
      settings: Settings(
        cacheSettings: const MemoryCacheSettings(gcSettings: MemoryEagerGcSettings()),
      ),
    );

    // Source.server: never answer a request from a stale cache.
    final DocumentSnapshot<Map<String, Object?>> config = await firestore
        .doc('config/app')
        .get(const GetOptions(source: Source.server));
    print(config.exists ? config.data() : 'no config');

    await firestore.terminate();
  }
}

// ../../docs/guides/for_ai_agents.md#run-and-test-against-the-emulator/1
Future<void> forAiAgentsGuide_run_and_test_against_the_emulator_1() async {
  void main() {
    late FirebaseFirestore db;
    int instances = 0;

    setUp(() {
      // A new app name per test gives each test its own instance and cache.
      final FirebaseApp app = FirebaseApp.withOptions(
        const FirebaseOptions(
          apiKey: 'demo-key',
          appId: '1:1234567890:dart:test',
          projectId: 'demo-my-app',
        ),
        name: 'test-${instances++}',
      );
      db = FirebaseFirestore.instanceFor(
        app: app,
        settings: Settings().withEmulator('127.0.0.1', 8080),
      );
    });

    tearDown(() async {
      await db.terminate();
      await db.clearPersistence();
    });

    test('writes and reads a document', () async {
      final DocumentReference<Map<String, Object?>> doc = db
          .collection('test-${DateTime.now().microsecondsSinceEpoch}')
          .doc('a');
      await doc.set(<String, Object?>{'n': 1});
      expect((await doc.get()).data(), <String, Object?>{'n': 1});
    });
  }
}

// ../../docs/guides/getting_started.md#create-the-app-and-the-firestore-instance/1
Future<void> gettingStartedGuide_create_the_app_and_the_firestore_instance_1() async {
  final FirebaseApp app = FirebaseApp.withOptions(
    const FirebaseOptions(
      apiKey: '<the Web API key of the project>',
      appId: '1:1234567890:web:0123456789abcdef',
      projectId: 'my-project',
    ),
  );

  // Returns at once: the client opens its cache and connects in the background,
  // and every operation waits for that.
  final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(app: app);
}

// ../../docs/guides/getting_started.md#read-and-write/1
Future<void> gettingStartedGuide_read_and_write_1() async {
  final CollectionReference<Map<String, Object?>> cities = firestore.collection('cities');

  // Writes complete when the backend has acknowledged them.
  await cities.doc('SF').set({'name': 'San Francisco', 'state': 'CA', 'population': 870000});
  await cities.doc('SF').update({'population': FieldValue.increment(1)});
  final DocumentReference<Map<String, Object?>> added = await cities.add({'name': 'Tokyo'});

  // One read.
  final DocumentSnapshot<Map<String, Object?>> sf = await cities.doc('SF').get();
  print(sf.data());

  // A query.
  final QuerySnapshot<Map<String, Object?>> californian = await cities
      .where('state', isEqualTo: 'CA')
      .orderBy('population', descending: true)
      .limit(10)
      .get();
  for (final QueryDocumentSnapshot<Map<String, Object?>> city in californian.docs) {
    print('${city.id}: ${city.data()}');
  }

  // Changes in real time, until the subscription is cancelled.
  final subscription = cities.where('state', isEqualTo: 'CA').snapshots().listen(
    (QuerySnapshot<Map<String, Object?>> snapshot) {
      for (final DocumentChange<Map<String, Object?>> change in snapshot.docChanges) {
        print('${change.type}: ${change.doc.id}');
      }
    },
  );
  await subscription.cancel();
  await added.delete();
}

// ../../docs/guides/getting_started.md#end-the-program/1
Future<void> gettingStartedGuide_end_the_program_1() async {
  // Writes that the backend has not acknowledged yet are kept in a persistent
  // cache and sent by the next instance; with a memory cache they are lost.
  await firestore.waitForPendingWrites();
  await firestore.terminate();
}

// ../../docs/guides/getting_started.md#the-web/1
Future<void> gettingStartedGuide_the_web_1() async {
  final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
    app: app,
    settings: Settings(webExperimentalForceLongPolling: true),
  );
}

// ../../docs/guides/long_offline.md#which-settings-to-turn-on/1
Future<void> longOfflineGuide_which_settings_to_turn_on_1() async {
  final Settings settings = Settings(
    cacheSettings: PersistentCacheSettings(
      // One pending write per document, instead of one per edit.
      mergeUnsentWrites: true,
      // Cache indexes for queries that scanned many backend documents.
      indexAutoCreation: true,
      // Fill them faster than 50 documents a minute.
      indexBackfill: IndexBackfillSettings(
        documentsPerRun: 200,
        interval: const Duration(seconds: 10),
      ),
    ),
  );
}

// ../../docs/guides/long_offline.md#progress/1
Future<void> longOfflineGuide_progress_1() async {
  final int total = await firestore.getPendingWriteCount();
  final StreamSubscription<int> progress = firestore.pendingWriteCounts().listen(
    (int pending) => print('sent ${total - pending} of $total'),
  );
  await firestore.waitForPendingWrites();
  await progress.cancel();
}

// ../../docs/guides/migrating_from_flutterfire.md#the-app-options-instead-of-native-configuration/1
Future<void> migratingFromFlutterfireGuide_the_app_options_instead_of_native_configuration_1() async {
  // The values of a web app of the project (Firebase console, Project settings,
  // Your apps) work on every platform. From a generated firebase_options.dart:
  // the same names: apiKey, appId, projectId.
  final FirebaseApp firebaseApp = FirebaseApp.withOptions(
    const FirebaseOptions(
      apiKey: '<the apiKey of DefaultFirebaseOptions.web>',
      appId: '<the appId of DefaultFirebaseOptions.web>',
      projectId: '<the projectId>',
    ),
  );
}

// ../../docs/guides/migrating_from_flutterfire.md#persistence/1
Future<void> migratingFromFlutterfireGuide_persistence_1() async {
  final String cacheDirectory = '<the application support directory>';
  final FirebaseFirestore persistent = FirebaseFirestore.instanceFor(
    app: app,
    openDatabase: sqliteOpener(directory: cacheDirectory),
    settings: Settings(cacheSettings: PersistentCacheSettings()),
  );
}

// ../../docs/guides/migrating_from_flutterfire.md#authentication/1
Future<void> migratingFromFlutterfireGuide_authentication_1() async {
  final FirebaseUserAuth auth = await FirebaseUserAuth.forApp(app);
  final FirebaseFirestore signedIn = FirebaseFirestore.instanceFor(app: app);
  await auth.signInWithEmailAndPassword(email: 'ada@example.com', password: password);
}

// ../../docs/guides/migrating_from_flutterfire.md#a-query-translated/1
Future<void> migratingFromFlutterfireGuide_a_query_translated_1() async {
  final QuerySnapshot<Map<String, Object?>> page = await firestore
      .collection('users')
      .where('age', isGreaterThanOrEqualTo: 18)
      .orderBy('age', descending: true)
      .limit(20)
      .get(const GetOptions(source: Source.cache));
  print(page.length);
  for (final DocumentChange<Map<String, Object?>> change in page.docChanges) {
    print(change.doc.id);
  }

  final AggregateQuerySnapshot totals = await users.aggregate(<AggregateField>[
    AggregateField.count(),
    AggregateField.sum('age'),
  ]).get();
  print('${totals.count} users, ${totals.get(AggregateField.sum('age'))} years');
}

// ../../docs/guides/multiple_clients.md#in-practice/1
Future<void> multipleClientsGuide_in_practice_1() async {
  // In the background isolate: the same project, another app name, another cache file.
  final FirebaseApp worker = FirebaseApp.withOptions(app.options, name: 'background-sync');
  final FirebaseFirestore workerFirestore = FirebaseFirestore.instanceFor(
    app: worker,
    openDatabase: sqliteOpener(directory: '/home/ada/.local/share/my_app'),
  );
}

// ../../docs/guides/multiple_clients.md#clearpersistence/1
Future<void> multipleClientsGuide_clearpersistence_1() async {
  await firestore.terminate();
  await firestore.clearPersistence();
}

// ../../docs/guides/offline_persistence.md#cache-settings/1
Future<void> offlinePersistenceGuide_cache_settings_1() async {
  // Persistent (needs an openDatabase): unused documents are removed once the
  // cache grows beyond about 100 MB, the default.
  final Settings persistent = Settings(
    cacheSettings: PersistentCacheSettings(sizeBytes: 100 * 1024 * 1024),
  );

  // Never removes anything.
  final Settings unlimited = Settings(
    cacheSettings: PersistentCacheSettings(sizeBytes: Settings.cacheSizeUnlimited),
  );

  // In memory, dropping documents as soon as no listener needs them (the default
  // for a memory cache)...
  final Settings eager = Settings(cacheSettings: const MemoryCacheSettings());

  // ...or keeping them up to a size, so that a query that was listened to before
  // can be answered offline.
  final Settings lru = Settings(
    cacheSettings: MemoryCacheSettings(gcSettings: MemoryLruGcSettings(sizeBytes: 40 * 1024 * 1024)),
  );
}

// ../../docs/guides/offline_persistence.md#sqlite-on-the-dart-vm/1
Future<void> offlinePersistenceGuide_sqlite_on_the_dart_vm_1() async {
  final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
    app: app,
    openDatabase: sqliteOpener(directory: '/home/ada/.local/share/my_app'),
    settings: Settings(cacheSettings: PersistentCacheSettings()),
  );
}

// ../../docs/guides/offline_persistence.md#sqlite-page-cache/1
Future<void> offlinePersistenceGuide_sqlite_page_cache_1() async {
  final OpenDatabase opener = sqliteOpener(
    directory: '/home/ada/.local/share/my_app',
    pageCacheMb: 32,
  );
}

// ../../docs/guides/offline_persistence.md#reading-and-writing-offline/1
Future<void> offlinePersistenceGuide_reading_and_writing_offline_1() async {
  // Only the cache, never the network.
  final DocumentSnapshot<Map<String, Object?>> cached =
      await firestore.doc('cities/SF').get(const GetOptions(source: Source.cache));
  print(cached.metadata.isFromCache); // true

  // A write made offline is in the cache at once; its future completes when the
  // backend has accepted it, so do not wait for it before showing the change.
  final Future<void> write = firestore.doc('cities/SF').update({'visited': true});

  // Listeners say whether a snapshot holds writes the backend has not seen.
  firestore.doc('cities/SF').snapshots(includeMetadataChanges: true).listen(
    (DocumentSnapshot<Map<String, Object?>> snapshot) {
      print('pending: ${snapshot.metadata.hasPendingWrites}');
    },
  );

  // To take the client offline (or online) on purpose:
  await firestore.disableNetwork();
  await firestore.enableNetwork();
}

// ../../docs/guides/offline_persistence.md#writes-waiting-for-the-backend/1
Future<void> offlinePersistenceGuide_writes_waiting_for_the_backend_1() async {
  final int total = await firestore.getPendingWriteCount();
  final StreamSubscription<int> progress = firestore.pendingWriteCounts().listen(
    (int pending) => print('syncing ${total - pending} of $total'),
  );
  // ...
  await progress.cancel();
}

// ../../docs/guides/offline_persistence.md#merging-repeated-offline-writes-opt-in-extension/1
Future<void> offlinePersistenceGuide_merging_repeated_offline_writes_opt_in_extension_1() async {
  final Settings settings = Settings(
    cacheSettings: PersistentCacheSettings(mergeUnsentWrites: true),
  );
}

// ../../docs/guides/offline_persistence.md#protect-the-cache-files/1
Future<void> offlinePersistenceGuide_protect_the_cache_files_1() async {
  final Directory directory = Directory('/home/ada/.local/share/my_app')
    ..createSync(recursive: true);
  if (!Platform.isWindows) {
    Process.runSync('chmod', <String>['700', directory.path]);
  }
}

// ../../docs/guides/offline_persistence.md#on-the-web/1
Future<void> offlinePersistenceGuide_on_the_web_1() async {
  // IndexedDB: SQLite runs in the page on a copy of the whole database in memory.
  final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
    app: app,
    openDatabase: sqliteOpener(), // loads sqlite3.wasm next to the page
  );
}

// ../../docs/guides/offline_persistence.md#on-the-web/2
Future<void> offlinePersistenceGuide_on_the_web_2() async {
  final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
    app: app,
    openDatabase: sqliteOpener(opfsWorker: Uri.parse('sqlite_opfs_worker.js')),
  );
}

// ../../docs/guides/offline_persistence.md#deleting-the-cache/1
Future<void> offlinePersistenceGuide_deleting_the_cache_1() async {
  await firestore.terminate();        // the cache must not be in use by this instance
  await firestore.clearPersistence(); // deletes the files (or the browser storage)
  final FirebaseFirestore fresh = FirebaseFirestore.instanceFor(app: app);
}

// ../../docs/guides/offline_persistence.md#persistent-cache-indexes/1
Future<void> offlinePersistenceGuide_persistent_cache_indexes_1() async {
  final indexes = firestore.persistentCacheIndexManager; // null with a memory cache
  await indexes?.enableIndexAutoCreation();
}

// ../../docs/guides/performance.md#persistent-cache-indexes/1
Future<void> performanceGuide_persistent_cache_indexes_1() async {
  await firestore.persistentCacheIndexManager?.enableIndexAutoCreation();

  // Or, for an app that lives offline: settings for FirebaseFirestore.instanceFor
  // that turn automatic creation on from every start and fill faster,
  final Settings settings = Settings(
    cacheSettings: PersistentCacheSettings(
      indexAutoCreation: true,
      indexBackfill: IndexBackfillSettings(
        documentsPerRun: 200,
        interval: const Duration(seconds: 10),
      ),
    ),
  );
  // and a fill now, during a loading screen (at most 20,000 documents).
  await firestore.persistentCacheIndexManager?.fillIndexes(maxDocuments: 20000);

  // An index for a query that automatic creation skips (deprecated API).
  // ignore: deprecated_member_use
  await firestore.setIndexConfigurationFromJSON('''
  {
    "indexes": [
      {
        "collectionGroup": "orders",
        "queryScope": "COLLECTION",
        "fields": [{"fieldPath": "total", "order": "DESCENDING"}]
      }
    ],
    "fieldOverrides": []
  }''');
}

// ../../docs/guides/performance.md#cache-size-and-garbage-collection/1
Future<void> performanceGuide_cache_size_and_garbage_collection_1() async {
  final Settings settings = Settings(
    cacheSettings: PersistentCacheSettings(sizeBytes: 200 * 1024 * 1024),
  );
}

// ../../docs/guides/performance.md#listeners/1
Future<void> performanceGuide_listeners_1() async {
  final Stream<QuerySnapshot<Map<String, Object?>>> local = users
      .where('online', isEqualTo: true)
      .snapshots(source: ListenSource.cache);
}

// ../../docs/guides/performance.md#limits-and-pagination/1
Future<void> performanceGuide_limits_and_pagination_1() async {
  final QuerySnapshot<Map<String, Object?>> page1 =
      await users.orderBy('name').limit(25).get();
  final QuerySnapshot<Map<String, Object?>> page2 = await users
      .orderBy('name')
      .startAfterDocument(page1.docs.last)
      .limit(25)
      .get();
}

// ../../docs/guides/performance.md#counts-and-aggregations/1
Future<void> performanceGuide_counts_and_aggregations_1() async {
  final AggregateQuerySnapshot snapshot = await users.where('active', isEqualTo: true).count().get();
  print(snapshot.count);
}

// ../../docs/guides/performance.md#bundles-for-the-first-screen/1
Future<void> performanceGuide_bundles_for_the_first_screen_1() async {
  final LoadBundleTaskSnapshot progress = await firestore.loadBundle(bundleBytes).future;
  final Query<Map<String, Object?>>? latest = await firestore.namedQuery('latest-stories');
  final QuerySnapshot<Map<String, Object?>> firstScreen = await latest!.get(const GetOptions(source: Source.cache));
}

// ../../docs/guides/performance.md#reading-from-the-cache-only/1
Future<void> performanceGuide_reading_from_the_cache_only_1() async {
  final DocumentSnapshot<Map<String, Object?>> cached = await users.doc('ada').get(const GetOptions(source: Source.cache));
}

// ../../docs/guides/pipelines.md#a-first-pipeline/1
Future<void> pipelinesGuide_a_first_pipeline_1() async {
  final PipelineSnapshot snapshot = await firestore
      .pipeline()
      .collection('books')
      .where(field('rating').greaterThan(4))
      .sort([field('rating').descending()])
      .limit(10)
      .execute();

  for (final PipelineResult result in snapshot.results) {
    print('${result.id}: ${result.data()}');
  }
}

// ../../docs/guides/pipelines.md#building-blocks/1
Future<void> pipelinesGuide_building_blocks_1() async {
  // Computed fields and grouped aggregations.
  await firestore
      .pipeline()
      .collection('books')
      .addFields([field('title').toUpper().as('upperTitle')])
      .aggregate(
        [countAll().as('count'), field('rating').average().as('averageRating')],
        groups: ['genre'],
      )
      .execute();

  // Boolean expressions combine with and / or / not.
  await firestore
      .pipeline()
      .collectionGroup('reviews')
      .where(or(field('stars').equal(5), field('featured').equal(true)))
      .select(['title', 'stars'])
      .execute();

  // An existing query as a pipeline: the same documents in the same order.
  final PipelineSnapshot same = await firestore
      .pipeline()
      .createFrom(users.where('age', isGreaterThanOrEqualTo: 18).orderBy('age'))
      .execute();
}

// ../../docs/guides/pipelines.md#variables-subqueries-and-lambdas/1
Future<void> pipelinesGuide_variables_subqueries_and_lambdas_1() async {
  // A subquery: every author with the number of their books.
  await firestore
      .pipeline()
      .collection('authors')
      .define([field('name').as('author')])
      .select([
        'name',
        firestore
            .pipeline()
            .collection('books')
            .where(field('author').equal(variable('author')))
            .aggregate([countAll().as('count')])
            .toScalarExpression()
            .as('books'),
      ])
      .execute();

  // A lambda over an array.
  await firestore
      .pipeline()
      .collection('books')
      .select([field('tags').arrayFilter((tag) => tag.startsWith('sci')).as('tags')])
      .execute();
}

// ../../docs/guides/pipelines.md#write-stages/1
Future<void> pipelinesGuide_write_stages_1() async {
  final PipelineSnapshot written = await firestore
      .pipeline()
      .collection('books')
      .where(field('published').lessThan(1900))
      .update(transformedFields: [constant(true).as('classic')])
      .execute(atomic: true); // in one transaction, committed at the end
  print(written.results.single.get('documents_modified'));
}

// ../../docs/guides/pipelines.md#in-a-transaction/1
Future<void> pipelinesGuide_in_a_transaction_1() async {
  final PipelineSnapshot inSnapshot = await firestore.runTransaction(
    (Transaction transaction) => transaction.execute(
      firestore.pipeline().collection('books').where(field('genre').equal('Fantasy')),
    ),
    readOnly: true,
  );
}

// ../../docs/guides/pipelines.md#explain/1
Future<void> pipelinesGuide_explain_1() async {
  final PipelineSnapshot explained = await firestore
      .pipeline()
      .collection('books')
      .where(field('rating').greaterThan(4))
      .execute(explainOptions: PipelineExplainOptions(mode: PipelineExplainMode.analyze));
  print(explained.explainStats);
}

// ../../docs/guides/queries_and_data.md#basics/1
Future<void> queriesAndDataGuide_basics_1() async {
  // `app` is a FirebaseApp created with firebase_app_dart.
  final firestore = FirebaseFirestore.instanceFor(app: app);
  final users = firestore.collection('users');
  await users.doc('ada').set({'name': 'Ada', 'age': 36});
  final adults = await users.where('age', isGreaterThanOrEqualTo: 18).get();
}

// ../../docs/guides/queries_and_data.md#aggregations-or-queries-and-vector-search/1
Future<void> queriesAndDataGuide_aggregations_or_queries_and_vector_search_1() async {
  final count = await users.count().get();                 // AggregateQuerySnapshot
  final agg = await users.aggregate([
    AggregateField.sum('age'),
    AggregateField.average('age'),
  ]).get();
  final either = await users
      .where(Filter.or([
        Filter('city', isEqualTo: 'Paris'),
        Filter('city', isEqualTo: 'Rome'),
      ]))
      .get();
  final last3 = await users.orderBy('age').limitToLast(3).get();
  final near = await users
      .findNearest(vectorField: 'embedding', queryVector: VectorValue([0.1, 0.2, 0.3]), limit: 5,
          distanceMeasure: DistanceMeasure.cosine)
      .get();
}

// ../../docs/guides/queries_and_data.md#typed-data-converters/1
Future<void> queriesAndDataGuide_typed_data_converters_1() async {
  final converter = FirestoreDataConverter<City>.from(
    fromFirestore: (snapshot, options) => City.fromMap(snapshot.data()!),
    toFirestore: (city, options) => city.toMap(),
  );

  final cities = firestore.collection('cities').withConverter<City>(fromFirestore: converter.fromFirestore, toFirestore: converter.toFirestore);
  await cities.doc('sf').set(const City('San Francisco', 870000));   // CollectionReference<City>
  final City sf = (await cities.doc('sf').get()).data()!;               // DocumentSnapshot<City>
  final big = await cities.where('population', isGreaterThan: 500000).get();
  final names = [for (final c in big.docs) c.data().name];              // QueryDocumentSnapshot<City>
  final raw = cities.withoutConverter();                              // back to Map<String, Object?>
}

// ../../docs/guides/queries_and_data.md#bundles-snapshot-json-and-synchronisation/1
Future<void> queriesAndDataGuide_bundles_snapshot_json_and_synchronisation_1() async {
  final settings = Settings(
      cacheSettings: PersistentCacheSettings(sizeBytes: 100 * 1024 * 1024));
  final task = firestore.loadBundle(bundleBytes);          // LoadBundleTask
  final json = (await query.get()).toJson();               // e.g. sent from a server to a client
  final snapshot = QuerySnapshot.fromJson(firestore, json);
  firestore.querySnapshotsFromJson(json).listen((_) {});   // resumes listening from that snapshot
  await firestore.waitForPendingWrites();
  firestore.snapshotsInSync().listen((_) {});
  await firestore.terminate();
}

// ../../docs/guides/server.md#the-common-case/1
Future<void> serverGuide_the_common_case_1() async {
  Future<void> main() async {
    final FirebaseApp app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: '', // an empty key is not sent
        appId: '1:1234567890:dart:server',
        projectId: 'my-project',
      ),
    );
    // Before the instance is created: the instance reads the provider of the app once.
    app.authProvider = applicationDefaultCredentials();
    // No openDatabase: the cache is in memory.
    final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(app: app);

    final StreamSubscription<QuerySnapshot<Map<String, Object?>>> listener = firestore
        .collection('jobs')
        .where('status', isEqualTo: 'pending')
        .snapshots()
        .listen((QuerySnapshot<Map<String, Object?>> snapshot) {
          print('${snapshot.length} pending jobs');
        });

    // Wait for Ctrl-C or SIGTERM (SIGTERM cannot be watched on Windows).
    final Completer<void> stop = Completer<void>();
    final List<StreamSubscription<ProcessSignal>> signals = <StreamSubscription<ProcessSignal>>[
      ProcessSignal.sigint.watch().listen((_) => stop.isCompleted ? null : stop.complete()),
      if (!Platform.isWindows)
        ProcessSignal.sigterm.watch().listen((_) => stop.isCompleted ? null : stop.complete()),
    ];
    await stop.future;
    for (final StreamSubscription<ProcessSignal> signal in signals) {
      await signal.cancel();
    }

    await listener.cancel();
    await firestore.waitForPendingWrites().timeout(const Duration(seconds: 5));
    await firestore.terminate(); // without it the process does not exit
  }
}

// ../../docs/guides/server.md#credentials/1
Future<void> serverGuide_credentials_1() async {
  final String? emulator = Platform.environment['FIRESTORE_EMULATOR_HOST']; // host:port
  final FirebaseApp serverApp = FirebaseApp.withOptions(
    FirebaseOptions(
      apiKey: '',
      appId: '1:1234567890:dart:server',
      projectId: emulator == null ? 'my-project' : 'demo-my-project',
    ),
    name: 'server',
  );
  Settings settings = Settings();
  if (emulator != null) {
    final int colon = emulator.lastIndexOf(':');
    settings = settings.withEmulator(
      emulator.substring(0, colon),
      int.parse(emulator.substring(colon + 1)),
    );
  } else {
    serverApp.authProvider = applicationDefaultCredentials();
  }
  final FirebaseFirestore db = FirebaseFirestore.instanceFor(app: serverApp, settings: settings);
}

// ../../docs/guides/server.md#transactions-on-the-server/1
Future<void> serverGuide_transactions_on_the_server_1() async {
  // Claim a job once, whichever process gets there first.
  final DocumentReference<Map<String, Object?>> job = firestore.doc('jobs/job-1');
  final bool claimed = await firestore.runTransaction<bool>((Transaction transaction) async {
    final DocumentSnapshot<Object?> snapshot = await transaction.get(job);
    if (!snapshot.exists || snapshot['status'] != 'pending') {
      return false;
    }
    transaction.update(job, <String, Object?>{'status': 'running', 'worker': 'worker-a'});
    return true;
  });
  print(claimed ? 'mine' : 'taken');
}

// ../../docs/guides/setup_dart_server.md#2-the-code/1
Future<void> setupDartServerGuide_2_the_code_1() async {
  Future<void> main() async {
    final FirebaseApp app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: '', // an empty key is not sent
        appId: '1:1234567890:dart:server',
        projectId: 'my-project',
      ),
    );
    app.authProvider = applicationDefaultCredentials();
    final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(app: app);
    try {
      await firestore.doc('cities/SF').set(<String, Object?>{'name': 'San Francisco'});
      final DocumentSnapshot<Map<String, Object?>> snapshot = await firestore.doc('cities/SF').get();
      print(snapshot.data());
    } finally {
      await firestore.terminate(); // without it the process does not exit
    }
  }
}

// ../../docs/guides/storage.md#how-a-request-is-built/1
Future<void> storageGuide_how_a_request_is_built_1() async {
  Future<void> signedIn(FirebaseApp app) async {
    final FirebaseUserAuth auth = await FirebaseUserAuth.forApp(app);
    await auth.signInWithEmailAndPassword(email: 'ada@example.com', password: 'a-password');

    final FirebaseStorage storage = FirebaseStorage(app);
    final Reference mine = storage.ref('users/${auth.uid}/profile.json');
    print(await mine.metadata());
  }
}

// ../../docs/guides/storage.md#rules-and-errors/1
Future<void> storageGuide_rules_and_errors_1() async {
  Future<bool> exists(Reference ref) async {
    try {
      await ref.metadata();
      return true;
    } on FirebaseStorageException catch (e) {
      if (e.code == 'object-not-found') {
        return false;
      }
      rethrow;
    }
  }
}

// ../../docs/guides/storage.md#retries/1
Future<void> storageGuide_retries_1() async {
  FirebaseStorage patient(FirebaseApp app) => FirebaseStorage(
        app,
        retry: const StorageRetryPolicy(
          operation: Duration(seconds: 30),
          upload: Duration(minutes: 30),
          download: Duration(minutes: 5),
        ),
      );
}

// ../../docs/guides/storage.md#resumable-uploads/1
Future<void> storageGuide_resumable_uploads_1() async {
  Future<void> pauseAndResume(Reference target, Uint8List data) async {
    final UploadTask task = target.startUpload(data);

    task.progress.listen((UploadProgress p) {
      if (p.state == UploadState.running && p.bytesTransferred > data.length ~/ 2) {
        task.pause();
      }
    });

    await Future<void>.delayed(const Duration(seconds: 1));
    if (task.state == UploadState.paused) {
      task.resume();
    }
    await task.result;
  }
}

// ../../docs/guides/storage.md#a-stream-of-unknown-length/1
Future<void> storageGuide_a_stream_of_unknown_length_1() async {
  Future<FullMetadata> uploadLog(Reference target, Stream<String> lines) {
    final UploadTask task = target.startStreamUpload(
      lines.transform(utf8.encoder),
      metadata: const SettableMetadata(contentType: 'text/plain'),
    );
    task.progress.listen((UploadProgress p) {
      final String total = p.totalBytes < 0 ? 'unknown' : '${p.totalBytes}';
      print('${p.bytesTransferred} of $total bytes');
    });
    return task.result;
  }
}

// ../../docs/guides/storage.md#downloads-to-a-file/1
Future<void> storageGuide_downloads_to_a_file_1() async {
  Future<void> download(Reference video) async {
    final DownloadTask task = video.startDownloadToFile(File('clip.mp4'));
    task.progress.listen((DownloadProgress p) {
      print('${p.state.name}: ${p.bytesTransferred} of ${p.totalBytes} bytes');
    });

    task.pause(); // closes the connection; the bytes written so far stay
    task.resume(); // asks for the rest with Range: bytes=<written>-

    try {
      final FullMetadata metadata = await task.result;
      print('downloaded generation ${metadata.generation}');
    } on FirebaseStorageException catch (e) {
      if (e.code == 'object-changed') {
        print('the object was overwritten during the download; start again');
      } else {
        rethrow;
      }
    }
  }
}

// ../../docs/guides/storage.md#strings-and-the-format-of-the-data/1
Future<void> storageGuide_strings_and_the_format_of_the_data_1() async {
  Future<void> strings(Reference ref) async {
    await ref.putString('aGVsbG8=', format: StringFormat.base64);
    await ref.putString('data:text/plain;base64,aGVsbG8=', format: StringFormat.dataUrl);
  }
}

// ../../docs/guides/storage.md#metadata/1
Future<void> storageGuide_metadata_1() async {
  Future<void> tag(Reference ref) async {
    final FullMetadata metadata = await ref.updateMetadata(
      const SettableMetadata(
        contentLanguage: 'en',
        customMetadata: <String, String>{'reviewed': 'yes'},
      ),
    );
    print(metadata.toJson());
  }
}

// ../../docs/guides/storage.md#test-against-the-emulator/1
Future<void> storageGuide_test_against_the_emulator_1() async {
  Future<void> roundTrip() async {
    final FirebaseApp app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: 'demo-key',
        appId: '1:1234567890:dart:demo',
        projectId: 'demo-my-app',
        storageBucket: 'demo-my-app.appspot.com',
      ),
    );
    final FirebaseStorage storage = FirebaseStorage(app, emulatorHost: '127.0.0.1:9199');
    try {
      final Reference ref = storage.ref('test/hello.txt');
      await ref.putBytes(Uint8List.fromList(utf8.encode('hello')));
      print(utf8.decode(await ref.getBytes()));
      await ref.delete();
    } finally {
      storage.close();
    }
  }
}

// ../../docs/guides/transactions_and_lifecycle.md#read-only-transactions/1
Future<void> transactionsAndLifecycleGuide_read_only_transactions_1() async {
  final total = await firestore.runTransaction((transaction) async {
    final account = await transaction.get(firestore.doc('accounts/a'));
    final orders = await transaction.getQuery(
        firestore.collection('orders').where('account', isEqualTo: 'a'));
    final count = await transaction.getAggregate(firestore.collection('orders').count());
    return (account.data(), orders.docs.length, count.count);
  }, readOnly: true);
}

// ../../docs/guides/troubleshooting.md#turn-on-logging/1
Future<void> troubleshootingGuide_turn_on_logging_1() async {
  FirebaseFirestore.setLogLevel(LogLevel.debug);
}

// ../../docs/guides/troubleshooting.md#listeners-or-writes-never-complete-on-the-web-proxies/1
Future<void> troubleshootingGuide_listeners_or_writes_never_complete_on_the_web_proxies_1() async {
  final Settings settings = Settings(
    webExperimentalForceLongPolling: true,
    webExperimentalLongPollingOptions: const WebExperimentalLongPollingOptions(timeoutDuration: Duration(seconds: 25)),
  );
}

// ../../docs/guides/web.md#a-first-page/1
Future<void> webGuide_a_first_page_1() async {
  void main() {
    final FirebaseApp app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: 'demo-key',
        appId: '1:1234567890:web:example',
        projectId: 'demo-example',
      ),
    );
    final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
      app: app,
      settings: Settings().withEmulator('127.0.0.1', 8080),
    );

    final web.Element list = web.document.querySelector('#notes')!;
    firestore.collection('notes').snapshots().listen((
      QuerySnapshot<Map<String, Object?>> snapshot,
    ) {
      list.textContent = '';
      for (final QueryDocumentSnapshot<Map<String, Object?>> doc in snapshot.docs) {
        list.append(web.document.createElement('li')..textContent = '${doc.data()['text']}');
      }
    });
  }
}

// ../../docs/guides/web.md#long-polling/1
Future<void> webGuide_long_polling_1() async {
  final Settings settings = Settings(
    webExperimentalForceLongPolling: true,
    webExperimentalLongPollingOptions: const WebExperimentalLongPollingOptions(timeoutDuration: Duration(seconds: 25)),
  );
}

// ../../docs/guides/web.md#choosing-a-cache/1
Future<void> webGuide_choosing_a_cache_1() async {
  final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
    app: app,
    openDatabase: sqliteOpener(opfsWorker: Uri.parse('sqlite_opfs_worker.js')),
    settings: Settings(cacheSettings: PersistentCacheSettings()),
  );
}

// ../../docs/guides/web.md#one-tab-at-a-time/1
Future<void> webGuide_one_tab_at_a_time_1() async {
  final FirebaseFirestore firestore = await openWithMemoryFallback(
    app: app,
    openDatabase: sqliteOpener(),
    settings: Settings(cacheSettings: PersistentCacheSettings()),
  );
  // Null with a memory cache: this tab did not get the persistent one.
  final bool persistent = firestore.persistentCacheIndexManager != null;
}

// ../../docs/guides/web.md#switching-from-the-official-js-sdk/1
Future<void> webGuide_switching_from_the_official_js_sdk_1() async {
  final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
    app: app,
    openDatabase: sqliteOpener(),
    settings: Settings(cacheSettings: PersistentCacheSettings()),
  );
  // At every start, before the first write.
  try {
    final JsSdkCacheImportResult result = await importJsSdkCache(firestore);
    print('${result.status.name}: ${result.batches} pending writes of '
        '${result.users} users, ${result.documents} documents');
  } on JsSdkCacheImportException catch (e) {
    // Nothing was imported; the next start tries again.
    print('Not imported (${e.reason.name}): ${e.message}');
  }
}

// ../../docs/guides/web.md#several-clients-in-one-page/1
Future<void> webGuide_several_clients_in_one_page_1() async {
  // One client of the page: `client` names its app ('client-left', 'client-right').
  Future<FirebaseFirestore> startClient(String client, String email) async {
    final FirebaseApp clientApp = FirebaseApp.withOptions(app.options, name: client);
    final FirebaseUserAuth auth = await FirebaseUserAuth.forApp(clientApp);
    await auth.signInWithEmailAndPassword(email: email, password: password);
    return FirebaseFirestore.instanceFor(app: clientApp);
  }
}

// ../../docs/guides/web.md#cors-and-the-emulator/1
Future<void> webGuide_cors_and_the_emulator_1() async {
  final Settings settings = Settings().withEmulator('127.0.0.1', 8080);
}

// ../../docs/guides/web.md#the-indexeddb-cache/1
Future<void> webGuide_the_indexeddb_cache_1() async {
  final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
    app: app,
    settings: Settings(
      cacheSettings: indexedDbCacheSettings(
        sizeBytes: 40 * 1024 * 1024,
        indexAutoCreation: true,
      ),
    ),
  );
}

// ../../docs/guides/web.md#multi-tab-mode-preview/1
Future<void> webGuide_multi_tab_mode_preview_1() async {
  final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
    app: app,
    settings: Settings(cacheSettings: indexedDbCacheSettings(multiTab: true)),
  );
}
