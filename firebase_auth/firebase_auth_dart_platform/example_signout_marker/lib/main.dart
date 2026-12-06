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
//   signin_signout    signin, then signOut()
//
// iOS only, for P7 on a locked iPhone (channel "proofs/ios" in
// ios/Runner/AppDelegate.swift):
//   p7a:<sec>         begin a UIApplication background task, wait <sec>
//                     (logging each change of isProtectedDataAvailable), log
//                     the lock state, signOut(), log the outcome, the marker
//                     and the store, end the task
//   p7b:<sec>         the same with currentUser.reload(), then
//                     updateDisplayName() (reload() writes the session only
//                     when the user changed; the new name always does)
//   arm:<sec>:<cmd>   write <cmd> to <support>/proof/bgcmd, schedule a
//                     background URLSession download (earliest begin <sec>
//                     from now) and SIGKILL the process. When the download
//                     completes iOS starts the app in the background; that
//                     start reads and deletes bgcmd and runs it
//
// bgcmd, when present, is run by the next start of any kind and deleted
// (tool/ios_device.sh writes it before a launch with --no-activate).
//
// Every store operation is logged (key suffix, ok or the error code), so a
// refusal of the locked Keychain shows. Build for a device with
// --dart-define=EMU_HOST=<the Mac's LAN IP>.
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

const String _emuHost = String.fromEnvironment('EMU_HOST');
const MethodChannel _ios = MethodChannel('proofs/ios');

Future<String> iosState() async {
  if (!Platform.isIOS) return '';
  try {
    final Map<Object?, Object?>? s = await _ios.invokeMapMethod<Object?, Object?>('state');
    return 'launch=${s?['launch']} appState=${s?['appState']} '
        'protectedData=${s?['protectedData']} bgRemaining=${s?['bgRemaining']}';
  } on Object catch (e) {
    return 'state_threw=${e.runtimeType}';
  }
}

Future<bool?> protectedData() async {
  if (!Platform.isIOS) return null;
  final Map<Object?, Object?>? s = await _ios.invokeMapMethod<Object?, Object?>('state');
  return s?['protectedData'] as bool?;
}

/// Waits [sec] seconds and logs each change of isProtectedDataAvailable.
Future<void> waitWatchingLock(int sec) async {
  bool? last = await protectedData();
  log('WAIT ${sec}s protectedData=$last');
  for (int i = 0; i < sec * 2; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 500));
    final bool? now = await protectedData();
    if (now != last) {
      log('PROTECTED_DATA_CHANGED to=$now at=${(i + 1) / 2}s');
      last = now;
    }
  }
}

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
  if (Platform.isIOS) {
    _ios.setMethodCallHandler((MethodCall call) async {
      if (call.method == 'bgExpired') log('BG_TASK_EXPIRED');
    });
  }
  final String state = await iosState();
  // A command armed for the next start (bgcmd) runs once, whatever started
  // the app; it is deleted when read. Otherwise cmd, kept for every start.
  final File bgCmdFile = File('${proof.path}/bgcmd');
  final bool armed = bgCmdFile.existsSync();
  final File cmdFile = armed ? bgCmdFile : File('${proof.path}/cmd');
  final String cmd = cmdFile.existsSync()
      ? cmdFile.readAsStringSync().trim()
      : 'status';
  if (armed) {
    bgCmdFile.deleteSync();
    if (Platform.isIOS) await _ios.invokeMethod<bool>('beginBgTask');
  }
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
      iosBundleId: 'dev.upcode.proofs.signoutmarker',
    ),
  );
  final FirebaseAuth auth = FirebaseAuth.instance;
  final String emuHost = _emuHost.isNotEmpty
      ? _emuHost
      : Platform.isAndroid
      ? '10.0.2.2'
      : '127.0.0.1';
  await auth.useAuthEmulator(emuHost, 9099);

  log('START cmd=$cmd${armed ? ' (armed)' : ''} $state');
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
      case ['signin_signout']:
        if (auth.currentUser == null) {
          await auth.signInAnonymously();
        }
        log('SIGNED_IN user=${auth.currentUser?.uid}');
        await report(support);
        try {
          await auth.signOut();
          log('SIGNOUT_RETURNED');
        } on Object catch (e) {
          log('SIGNOUT_THREW ${e.runtimeType}');
        }
      case ['p7a' || 'p7b', final String sec]:
        final bool began = await _ios.invokeMethod<bool>('beginBgTask') ?? false;
        log('BG_TASK began=$began ${await iosState()}');
        await waitWatchingLock(int.parse(sec));
        log('ACT ${cmd.split(':').first} user=${auth.currentUser?.uid} ${await iosState()}');
        try {
          if (cmd.startsWith('p7a')) {
            await auth.signOut();
            log('SIGNOUT_RETURNED user=${auth.currentUser?.uid}');
          } else if (auth.currentUser == null) {
            log('NO_USER to reload');
          } else {
            await auth.currentUser!.reload();
            log('RELOAD_RETURNED user=${auth.currentUser?.uid}');
            // reload() stores the session only when the user changed, and a
            // token refresh only when the refresh token changed (the
            // emulator keeps it). A new display name always changes the
            // user: a session write.
            await auth.currentUser!.updateDisplayName('p7b ${DateTime.now().millisecondsSinceEpoch}');
            log('UPDATE_RETURNED user=${auth.currentUser?.uid}');
          }
        } on Object catch (e) {
          log('ACT_THREW ${e.runtimeType}: ${e is FirebaseException ? e.code : e}');
        }
        await report(support);
        log('AFTER ${await iosState()}');
        await _ios.invokeMethod<void>('endBgTask');
      case ['arm', final String sec, final String next]:
        File('${proof.path}/bgcmd').writeAsStringSync(next, flush: true);
        final int? id = await _ios.invokeMethod<int>('scheduleBgLaunch', <String, Object>{
          'url': 'http://$emuHost:9099/',
          'delaySec': int.parse(sec),
        });
        log('ARMED bgcmd=$next task=$id earliest=+${sec}s user=${auth.currentUser?.uid}');
        // Leave time for nsurlsessiond to take the task, then die the way the
        // system terminates an app (not a user force-quit, which would cancel
        // the download).
        await Future<void>.delayed(const Duration(seconds: 2));
        log('ARM_KILL');
        _kill(pid, 9);
        return;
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
  if (armed && Platform.isIOS) {
    log('BG_DONE ${await iosState()}');
    await _ios.invokeMethod<void>('bgDone');
  }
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

  /// Logs one store operation: the part of the key after the last '/', and
  /// ok or the error (for a PlatformException its code, e.g. -25308 for
  /// errSecInteractionNotAllowed).
  Future<T> _op<T>(String op, String key, Future<T> Function() run) async {
    final String k = key.substring(key.lastIndexOf('/') + 1);
    try {
      final T value = await run();
      log('OP $op $k ok${op == 'read' ? (value == null ? ' null' : ' value') : ''}');
      return value;
    } on PlatformException catch (e) {
      log('OP $op $k threw PlatformException code=${e.code} ${e.message}');
      rethrow;
    } on Object catch (e) {
      log('OP $op $k threw ${e.runtimeType}');
      rethrow;
    }
  }

  @override
  Future<void> delete({required String key, required Map<String, String> options}) {
    if (refuseDeletes && !key.endsWith('/.probe')) {
      refused++;
      throw PlatformException(code: 'proof', message: 'delete refused by the proof app');
    }
    return _op('delete', key, () => _inner.delete(key: key, options: options));
  }

  @override
  Future<void> write({
    required String key,
    required String value,
    required Map<String, String> options,
  }) => _op('write', key, () => _inner.write(key: key, value: value, options: options));

  @override
  Future<String?> read({required String key, required Map<String, String> options}) =>
      _op('read', key, () => _inner.read(key: key, options: options));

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
