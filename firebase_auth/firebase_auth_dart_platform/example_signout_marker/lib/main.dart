// Device proofs of the sign-out marker (design_mobile_signout_marker,
// section 9, P1 to P6). The app has no buttons: at each start it reads one
// command from <support>/proof/cmd, runs it against the Auth emulator with
// the package's default storage, and appends what happened to
// <support>/proof/log.txt (flushed line by line, so that the line survives a
// kill). tool/android.sh and tool/ios.sh write the command, start, kill and read the
// log from the host.
//
// Commands:
//   status            report only
//   signin            sign in anonymously when nobody is restored
//   signout           signOut()
//   signout_refuse    signOut() with the store refusing the delete of the
//                     session (the decorator below); the probe still works
//   kill:<ms>         signOut() started, the process SIGKILLs itself <ms>
//                     after the call began (before, during or after it
//                     returned); a returned call is logged first
//
// Nothing secret is logged: user ids of the emulator, key names and lengths.

import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_auth_dart_platform/firebase_auth_dart_platform.dart';
import 'package:firebase_auth_secure_storage_flutter/firebase_auth_secure_storage_flutter.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:path_provider/path_provider.dart';

final int Function(int, int) _kill = DynamicLibrary.process()
    .lookupFunction<Int32 Function(Int32, Int32), int Function(int, int)>(
      'kill',
    );

late final File _log;

void log(String line) {
  final String text = '${DateTime.now().toIso8601String()} pid=$pid $line';
  debugPrint('PROOF $text');
  _log.writeAsStringSync('$text\n', mode: FileMode.append, flush: true);
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final Directory support = await getApplicationSupportDirectory();
  final Directory proof = Directory('${support.path}/proof')
    ..createSync(recursive: true);
  _log = File('${proof.path}/log.txt');
  final File cmdFile = File('${proof.path}/cmd');
  final String cmd = cmdFile.existsSync()
      ? cmdFile.readAsStringSync().trim()
      : 'status';
  runApp(const Directionality(
    textDirection: TextDirection.ltr,
    child: Center(child: Text('signout marker proofs')),
  ));

  final RefusingStore store = RefusingStore(FlutterSecureStoragePlatform.instance);
  FlutterSecureStoragePlatform.instance = store;

  FirebaseAuthDart.use(useDartCore: true);
  await Firebase.initializeApp(
    options: FirebaseOptions(
      apiKey: 'demo-api-key',
      appId: Platform.isAndroid ? '1:1:android:1' : '1:1:ios:1',
      messagingSenderId: '1',
      projectId: 'demo-marker',
      iosBundleId: 'dev.upcode.proofs.signoutMarkerProofs',
    ),
  );
  final FirebaseAuth auth = FirebaseAuth.instance;
  await auth.useAuthEmulator(Platform.isAndroid ? '10.0.2.2' : '127.0.0.1', 9099);

  log('START cmd=$cmd');
  try {
    // The first event comes after the restore.
    await auth.authStateChanges().first;
  } on Object catch (e) {
    log('RESTORE_THREW ${e.runtimeType}');
  }
  log('RESTORED user=${auth.currentUser?.uid}');
  await report(support);

  try {
    switch (cmd.split(':')) {
      case ['status']:
        break;
      case ['signin']:
        if (auth.currentUser == null) {
          await auth.signInAnonymously();
        }
        log('SIGNED_IN user=${auth.currentUser?.uid}');
      case ['signout']:
        await auth.signOut();
        log('SIGNOUT_RETURNED');
      case ['signout_refuse']:
        store.refuseDeletes = true;
        try {
          await auth.signOut();
          log('SIGNOUT_RETURNED (delete refused ${store.refused} time(s))');
        } on Object catch (e) {
          log('SIGNOUT_THREW ${e.runtimeType} (delete refused ${store.refused} time(s))');
        }
      case ['kill', final String ms]:
        final int delay = int.parse(ms);
        final bool hadUser = auth.currentUser != null;
        final Stopwatch call = Stopwatch()..start();
        Timer(Duration(milliseconds: delay), () {
          // Not logged here: the line would only say when the timer ran.
          // dart:io's Process is not supported on iOS: libc kill() there.
          if (Platform.isIOS) {
            _kill(pid, 9);
          } else {
            Process.killPid(pid, ProcessSignal.sigkill);
          }
        });
        log('KILL_ARMED ms=$delay hadUser=$hadUser');
        call.reset();
        await auth.signOut();
        log('SIGNOUT_RETURNED after=${call.elapsedMicroseconds}us');
        // Waits for the kill.
        return;
      default:
        log('UNKNOWN cmd');
    }
  } on Object catch (e) {
    log('CMD_THREW ${e.runtimeType}: ${e is FirebaseException ? e.code : ''}');
  }
  await report(support);
  log('DONE');
}

/// The marker file's text (session keys and marks, no token) and the keys of
/// the secure store with the length of each value.
Future<void> report(Directory support) async {
  final File marker = File(
    '${support.path}/firebase_auth_dart_platform/sessions.json.secure',
  );
  log('MARKER ${marker.existsSync() ? marker.readAsStringSync() : '<no file>'}');
  try {
    final Map<String, String> all = await SecureAuthStorage.defaultSecureStorage()
        .readAll();
    log('STORE ${all.map((String k, String v) => MapEntry<String, int>(k, v.length))}');
  } on Object catch (e) {
    log('STORE_READALL_THREW ${e.runtimeType}');
  }
}

/// The real store, except that a delete of a session (not of the probe
/// entry) is refused while [refuseDeletes] is set.
class RefusingStore extends FlutterSecureStoragePlatform {
  RefusingStore(this._inner);

  final FlutterSecureStoragePlatform _inner;
  bool refuseDeletes = false;
  int refused = 0;

  @override
  Future<void> delete({required String key, required Map<String, String> options}) {
    if (refuseDeletes && !key.endsWith('/.probe')) {
      refused++;
      throw PlatformException(code: 'proof', message: 'delete refused by the proof app');
    }
    return _inner.delete(key: key, options: options);
  }

  @override
  Future<void> write({
    required String key,
    required String value,
    required Map<String, String> options,
  }) => _inner.write(key: key, value: value, options: options);

  @override
  Future<String?> read({required String key, required Map<String, String> options}) =>
      _inner.read(key: key, options: options);

  @override
  Future<bool> containsKey({required String key, required Map<String, String> options}) =>
      _inner.containsKey(key: key, options: options);

  @override
  Future<Map<String, String>> readAll({required Map<String, String> options}) =>
      _inner.readAll(options: options);

  @override
  Future<void> deleteAll({required Map<String, String> options}) =>
      _inner.deleteAll(options: options);

  @override
  Future<SecureStorageUpgradeStatus> checkUpgradeStatus({
    required Map<String, String> options,
  }) => _inner.checkUpgradeStatus(options: options);
}
