import 'dart:async';
import 'dart:ui' show AppLifecycleState;

import 'package:firebase_flutter_dart/firebase_flutter_dart.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('onBackgroundChanged follows pause and resume', () async {
    final FlutterPlatformDependencies dependencies =
        FlutterPlatformDependencies();
    final List<bool> events = <bool>[];
    final StreamSubscription<bool> subscription = dependencies
        .onBackgroundChanged
        .listen(events.add);
    final TestWidgetsFlutterBinding binding =
        TestWidgetsFlutterBinding.instance;

    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await pumpEventQueue();

    expect(events, <bool>[false, true, false]);
    await subscription.cancel();
    await dependencies.dispose();
  });

  test('onNetworkConnected carries the connectivity stream', () async {
    final StreamController<bool> connectivity = StreamController<bool>();
    final FlutterPlatformDependencies dependencies =
        FlutterPlatformDependencies(connectivity: connectivity.stream);
    final List<bool> events = <bool>[];
    final StreamSubscription<bool> subscription = dependencies
        .onNetworkConnected
        .listen(events.add);

    connectivity
      ..add(false)
      ..add(true);
    await pumpEventQueue();

    expect(events, <bool>[true, false, true]);
    await subscription.cancel();
    await dependencies.dispose();
    await connectivity.close();
  });

  test('the exit actions run in order, also after one that throws', () async {
    final FlutterPlatformDependencies dependencies =
        FlutterPlatformDependencies();
    final List<String> ran = <String>[];
    dependencies
      ..onExit(() async => ran.add('first'))
      ..onExit(() async => throw StateError('failed'))
      ..onExit(() async => ran.add('third'));

    await TestWidgetsFlutterBinding.instance.handleRequestAppExit();

    expect(ran, <String>['first', 'third']);
  });
}
