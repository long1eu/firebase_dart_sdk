// The secure store: the OS secret store behind the flow (fakes of it, of
// shared_preferences and of the probe), the BL1 marker, memory-only and
// failed runs, and the migration of 0.3 sessions. The numbers are those of
// the design's test list (design_gsi_on_secure_flow, section 5). Each
// `Harness` is one run of the app on one `Machine`.

import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in_dart/src/secure_session_store.dart';
import 'package:google_sign_in_dart/src/session_store.dart';
import 'package:google_sign_in_dart/src/token_client.dart';
import 'package:google_sign_in_dart/google_sign_in_dart.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart'
    show GoogleSignInUserData;
import 'package:secure_flow_store/secure_flow_store.dart';
// The test hook that skips the 3 s hold of an answer and the peer lookup.
// ignore: implementation_imports
import 'package:secure_flow/src/loopback_settings.dart';

import 'support/fakes.dart';
import 'support/secure_fakes.dart';

void flowTest(String name, Future<void> Function() body) {
  test(
    name,
    () => LoopbackSettings(
      launchHold: Duration.zero,
      peerOwner: (String peer, int peerPort, int localPort) async =>
          PeerOwner.own,
    ).run(body),
  );
}

Matcher platformError(String code) =>
    throwsA(isA<PlatformException>().having((e) => e.code, 'code', code));

/// One run of the app on `store`.
final class Harness {
  Harness(SessionStore store) {
    google = FakeGoogle();
    browser = FakeBrowser(google);
    plugin = GoogleSignInDart.forTesting(
      clientId: clientId,
      tokenClient: GoogleTokenClient.direct(
        clientId: clientId,
        clientSecret: clientSecret,
        httpClientFactory: google.client,
      ),
      sessionStore: store,
      presenter: browser.present,
      runTimeout: const Duration(seconds: 20),
    );
  }

  late final FakeGoogle google;
  late final FakeBrowser browser;
  late final GoogleSignInDart plugin;

  Future<void> signIn() async {
    try {
      await plugin.signIn();
    } finally {
      await browser.done;
    }
  }

  /// The tokens revoked so far, once the best-effort revokes had time to go.
  Future<List<String>> revoked() async {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    return <String>[
      for (final Recorded r in google.at('revoke')) r.fields['token']!,
    ];
  }
}

/// The lines [body] printed with debugPrint.
Future<List<String>> printed(Future<void> Function() body) async {
  final List<String> lines = <String>[];
  final DebugPrintCallback saved = debugPrint;
  debugPrint = (String? message, {int? wrapWidth}) => lines.add(message!);
  try {
    await body();
  } finally {
    debugPrint = saved;
  }
  return lines;
}

void main() {
  group('12: the session in the secret store', () {
    flowTest(
      'after a sign-in the secret store holds one value with the '
      'refresh token; shared_preferences holds the mark and no token',
      () async {
        final Machine m = Machine(clientId: clientId);
        await Harness(m.run(available)).signIn();

        expect(m.secrets.values.keys, <String>[m.account]);
        final Map<String, Object?> json =
            jsonDecode(m.stored!) as Map<String, Object?>;
        expect(json['refreshToken'], 'refresh-token-1');
        expect(json['accessToken'], 'ya29.access-1');
        expect(json['idToken'], isA<String>());
        expect(m.preferences.values, <String, String>{
          'DataStorage___${clientId}__secureSession': 'secure',
        });
        // The mark comes before the first write.
        expect(
          m.log.indexOf('prefs.set secureSession=secure'),
          lessThan(m.log.indexOf('secret.write')),
        );
      },
    );

    flowTest('the next run reads the session back and refreshes with the '
        'stored refresh token', () async {
      final Machine m = Machine(clientId: clientId);
      final Harness first = Harness(m.run(available));
      first.google.expiresIn = 30;
      await first.signIn();

      final Harness h = Harness(m.run(available));
      final GoogleSignInUserData? user = await h.plugin.signInSilently();
      expect(user!.id, 'sub-1');
      expect(
        h.google.at('token').single.fields['refresh_token'],
        'refresh-token-1',
      );
      expect(h.browser.shown, isEmpty);
    });

    flowTest('the account is <namespace>/<clientId> of the service '
        'google_sign_in_dart; the namespace hashes the program path', () async {
      expect(secureSessionService, 'google_sign_in_dart');
      expect(secureSessionService, isNot(SecretStore.defaultService));
      final String a = SecureSessionStore.namespaceFor(executable: '/a/app');
      expect(a, hasLength(16));
      expect(a, isNot(SecureSessionStore.namespaceFor(executable: '/b/app')));
    });
  });

  group('the probe', () {
    test(
      'runs at the first call, not when the store is made, and once',
      () async {
        final Machine m = Machine();
        final SecureSessionStore store = m.run(available);
        expect(m.probes, 0);
        expect(await store.availability(), SessionStoreAvailability.available);
        expect(await store.availability(), SessionStoreAvailability.available);
        expect(m.probes, 1);
      },
    );

    flowTest('the plugin does not probe before its first call', () async {
      final Machine m = Machine(clientId: clientId);
      final Harness h = Harness(m.run(available));
      expect(m.probes, 0);
      await expectLater(
        h.plugin.signInSilently(),
        platformError('sign_in_required'),
      );
      expect(m.probes, 1);
    });

    test('maps available, unavailable, locked and unreachable', () async {
      Future<SessionStoreAvailability> of(ProbeAnswer a) =>
          Machine().run(a).availability();
      await printed(() async {
        expect(await of(available), SessionStoreAvailability.available);
        expect(await of(unavailable), SessionStoreAvailability.memoryOnly);
        expect(await of(locked), SessionStoreAvailability.failed);
        expect(await of(unreachable), SessionStoreAvailability.failed);
      });
    });

    test('a SecretStoreProbeException or an Error is failed, never memory '
        'only', () async {
      final List<Object> errors = <Object>[
        const SecretStoreProbeException(
          operation: 'read',
          cause: SecretStoreError(function: 'f', message: 'm'),
          readBackDiffers: true,
        ),
        StateError('boom'),
        ArgumentError('boom'),
        Exception('other'),
      ];
      for (final Object e in errors) {
        final Machine m = Machine();
        final List<String> lines = await printed(() async {
          expect(
            await m.run(ProbeThrows(e)).availability(),
            SessionStoreAvailability.failed,
            reason: '$e',
          );
        });
        expect(lines, hasLength(1));
        expect(m.secretOps, isEmpty);
      }
    });

    test('a failed probe is asked again; memory only is kept', () async {
      final Machine m = Machine();
      final SecureSessionStore failed = m.run(locked);
      await printed(() async {
        await failed.availability();
        await failed.availability();
      });
      expect(m.probes, 2);
      final SecureSessionStore memory = m.run(unavailable);
      final List<String> lines = await printed(() async {
        await memory.availability();
        await memory.availability();
      });
      expect(m.probes, 3);
      expect(lines, hasLength(1));
    });

    test('runs off the calling isolate', () async {
      final ReceivePort port = ReceivePort();
      final SendPort send = port.sendPort;
      final String? here = Isolate.current.debugName;
      final SecretStoreProbe probe = await probeOffIsolate(
        () => _IsolateReportingStore(send),
        accountPrefix: 'ns/.probe',
      );
      final Object? there = await port.first;
      expect(probe.availability, SecretStoreAvailability.available);
      expect(there, isNot(here));
      expect(there, 'google_sign_in_dart secret store probe');
    });
  });

  group('memory only (no secret store in this run)', () {
    flowTest('never reads, writes or deletes the store, sign-out and '
        'disconnect included', () async {
      final Machine m = Machine(clientId: clientId);
      m.secrets.values[m.account] = 'a session of another run';
      final Harness h = Harness(m.run(unavailable));

      await printed(() async {
        await expectLater(
          h.plugin.signInSilently(),
          platformError('sign_in_required'),
        );
        await h.signIn();
        expect((await h.plugin.signInSilently())!.id, 'sub-1');
        await h.plugin.signOut();
        await h.signIn();
        await h.plugin.disconnect();
      });

      expect(m.secretOps, isEmpty);
      expect(m.stored, 'a session of another run');
      expect(m.mark, 'sign-out');
    });
  });

  group('17: failed (the store may hold a session)', () {
    for (final ProbeAnswer answer in <ProbeAnswer>[
      locked,
      unreachable,
      ProbeThrows(
        const SecretStoreProbeException(
          operation: 'write',
          cause: SecretStoreError(function: 'f', message: 'm'),
        ),
      ),
      ProbeThrows(StateError('an Error')),
    ]) {
      flowTest(
        '$answer: signInSilently is sign_in_failed, never '
        'sign_in_required, and nothing is read, written or deleted',
        () async {
          final Machine m = Machine(clientId: clientId);
          await Harness(m.run(available)).signIn();
          final String? before = m.stored;
          m.log.clear();

          final Harness h = Harness(m.run(answer));
          await printed(() async {
            await expectLater(
              h.plugin.signInSilently(),
              platformError('sign_in_failed'),
            );
            await expectLater(
              h.plugin.signInSilently(),
              platformError('sign_in_failed'),
            );
            await h.plugin.signOut();
          });
          expect(m.secretOps, isEmpty);
          expect(m.stored, before);
          expect(m.mark, 'sign-out');
        },
      );
    }
  });

  group('BL1: the sign-out marker', () {
    for (final ProbeAnswer without in <ProbeAnswer>[unavailable, locked]) {
      flowTest(
        '14 ($without): a sign-out in a run without the store; the '
        'next run with it deletes the stored session before any read',
        () async {
          final Machine m = Machine(clientId: clientId);
          await Harness(m.run(available)).signIn();
          expect(m.stored, isNotNull);

          final Harness second = Harness(m.run(without));
          await printed(() async {
            await expectLater(
              second.plugin.signInSilently(),
              throwsA(isA<PlatformException>()),
            );
            await second.plugin.signOut();
          });
          expect(m.mark, 'sign-out');
          expect(m.stored, isNotNull, reason: 'not touched without the store');

          m.log.clear();
          final Harness third = Harness(m.run(available));
          await expectLater(
            third.plugin.signInSilently(),
            platformError('sign_in_required'),
          );
          expect(m.stored, isNull);
          expect(m.mark, isNull);
          expect(
            m.secretOps.first,
            'secret.delete',
            reason: 'deleted before anything is read',
          );
        },
      );

      flowTest('15 ($without): a sign-in to account B in a run without the '
          'store; the next run with it has no session of A', () async {
        final Machine m = Machine(clientId: clientId);
        await Harness(m.run(available)).signIn();

        final Harness second = Harness(m.run(without));
        second.google
          ..subject = 'sub-B'
          ..email = 'b@example.com'
          ..refreshTokenOfExchange = 'refresh-token-B';
        await printed(() async {
          await second.signIn();
        });
        expect((await second.plugin.signInSilently())!.id, 'sub-B');
        expect(m.mark, 'sign-out');

        m.log.clear();
        final Harness third = Harness(m.run(available));
        await expectLater(
          third.plugin.signInSilently(),
          platformError('sign_in_required'),
        );
        expect(m.stored, isNull);
        expect(m.secretOps.first, 'secret.delete');
      });
    }

    flowTest('the delete at the start fails: the store is failed and the '
        'stored session is not read', () async {
      final Machine m = Machine(clientId: clientId);
      await Harness(m.run(available)).signIn();
      await printed(() => Harness(m.run(unavailable)).plugin.signOut());

      m.secrets.failDelete = true;
      m.log.clear();
      final Harness h = Harness(m.run(available));
      await expectLater(
        h.plugin.signInSilently(),
        platformError('sign_in_failed'),
      );
      expect(m.secretOps, isNot(contains('secret.read')));
      expect(m.mark, 'sign-out');
    });

    flowTest('16: a signOut whose delete fails completes with one printed '
        'line and leaves the mark; the next start deletes the value', () async {
      final Machine m = Machine(clientId: clientId);
      final Harness h = Harness(m.run(available));
      await h.signIn();
      m.secrets.failDelete = true;
      m.log.clear();

      final List<String> lines = await printed(h.plugin.signOut);
      expect(lines, hasLength(1));
      expect(lines.single, isNot(contains('refresh-token')));
      expect(await h.plugin.isSignedIn(), isFalse);
      expect(m.mark, 'sign-out');
      expect(m.stored, isNotNull);
      expect(
        m.log.indexOf('prefs.set secureSession=sign-out'),
        lessThan(m.log.indexOf('secret.delete')),
        reason: 'the mark is written before the delete',
      );

      m.secrets.failDelete = false;
      final Harness next = Harness(m.run(available));
      await expectLater(
        next.plugin.signInSilently(),
        platformError('sign_in_required'),
      );
      expect(m.stored, isNull);
    });

    flowTest('a signOut that deletes drops the mark', () async {
      final Machine m = Machine(clientId: clientId);
      final Harness h = Harness(m.run(available));
      await h.signIn();
      m.log.clear();

      await h.plugin.signOut();
      expect(m.stored, isNull);
      expect(m.mark, isNull);
      expect(
        m.log,
        containsAllInOrder(<String>[
          'prefs.set secureSession=sign-out',
          'secret.delete',
          'prefs.remove secureSession',
        ]),
      );
    });

    flowTest('a mark that cannot be written in a run without the store: '
        'signOut throws, and a sign-in is refused', () async {
      final Machine m = Machine(clientId: clientId);
      await Harness(m.run(available)).signIn();
      m.preferences.failSet = true;
      m.log.clear();

      final Harness h = Harness(m.run(unavailable));
      await printed(() async {
        await expectLater(h.plugin.signOut(), platformError('sign_in_failed'));
        expect(await h.plugin.isSignedIn(), isFalse);
        await expectLater(h.signIn(), platformError('sign_in_failed'));
      });
      expect(await h.plugin.isSignedIn(), isFalse);
      expect(await h.revoked(), <String>['refresh-token-1']);
      expect(m.secretOps, isEmpty);
    });

    flowTest('with the store, signOut throws only when neither the mark nor '
        'the delete worked', () async {
      final Machine m = Machine(clientId: clientId);
      final Harness h = Harness(m.run(available));
      await h.signIn();
      m.preferences.failSet = true;
      m.secrets.failDelete = true;

      await expectLater(h.plugin.signOut(), platformError('sign_in_failed'));
      expect(await h.plugin.isSignedIn(), isFalse);

      // The mark fails but the delete works: the session is gone.
      m.secrets.failDelete = false;
      await h.plugin.signOut();
      expect(m.stored, isNull);
    });

    flowTest('a sign-in after a failed delete in the same run replaces the '
        'value before the mark says secure', () async {
      final Machine m = Machine(clientId: clientId);
      final Harness h = Harness(m.run(available));
      await h.signIn();
      m.secrets.failDelete = true;
      await printed(h.plugin.signOut);
      m.log.clear();

      await h.signIn();
      expect(
        m.log,
        containsAllInOrder(<String>[
          'secret.write',
          'prefs.set secureSession=secure',
        ]),
      );
      final Harness next = Harness(m.run(available));
      expect((await next.plugin.signInSilently())!.id, 'sub-1');
    });
  });

  group('19: the sessions of 0.3', () {
    Machine legacy() {
      final Machine m = Machine(clientId: clientId);
      String key(String field) => 'DataStorage___${clientId}__$field';
      m.preferences.values.addAll(<String, String>{
        key('refreshToken'): 'old-refresh',
        key('accessToken'): 'old-access',
        key('idToken'): 'old.id.token',
        key('expiresAt'): '2999-01-01T00:00:00Z',
        key('scope'): 'openid email',
        key('id'): 'sub-1',
        key('email'): 'ada@example.com',
        'app_setting': 'kept',
      });
      return m;
    }

    Set<String> keysLeft(Machine m) => m.preferences.values.keys
        .map(
          (String k) =>
              k.contains('__') ? k.substring(k.lastIndexOf('__') + 2) : k,
        )
        .toSet();

    flowTest(
      'macOS and Windows: the refresh token moves to the secret store, '
      'read back before the plaintext is deleted; nothing is revoked',
      () async {
        final Machine m = legacy();
        final Harness h = Harness(m.run(available, migrateLegacy: true));

        final GoogleSignInUserData? user = await h.plugin.signInSilently();

        expect(user!.id, 'sub-1');
        expect(
          h.google.at('token').single.fields['refresh_token'],
          'old-refresh',
        );
        expect(await h.revoked(), isEmpty);
        expect(keysLeft(m), <String>{
          'id',
          'email',
          'secureSession',
          'app_setting',
        });
        expect(
          m.log,
          containsAllInOrder(<String>[
            'secret.write',
            'secret.read',
            'prefs.remove refreshToken',
          ]),
        );
        expect(
          (jsonDecode(m.stored!) as Map<String, Object?>)['refreshToken'],
          'old-refresh',
        );
      },
    );

    flowTest(
      'macOS and Windows: a refresh for another account is refused',
      () async {
        final Machine m = legacy();
        final Harness h = Harness(m.run(available, migrateLegacy: true));
        h.google.refreshSubject = 'someone-else';
        h.google.subject = 'someone-else';

        await expectLater(
          h.plugin.signInSilently(),
          platformError('sign_in_failed'),
        );
      },
    );

    flowTest('macOS and Windows: a read-back that differs keeps the plaintext '
        'token, revokes nothing, and is sign_in_failed', () async {
      final Machine m = legacy();
      m.secrets.readBackDiffers = true;
      final Harness h = Harness(m.run(available, migrateLegacy: true));

      await expectLater(
        h.plugin.signInSilently(),
        platformError('sign_in_failed'),
      );
      expect(await h.revoked(), isEmpty);
      expect(keysLeft(m), contains('refreshToken'));
    });

    flowTest('Linux: the old refresh token is revoked, nothing is moved, and '
        'the token keys are deleted', () async {
      final Machine m = legacy();
      final Harness h = Harness(m.run(available));

      await expectLater(
        h.plugin.signInSilently(),
        platformError('sign_in_required'),
      );
      expect(await h.revoked(), <String>['old-refresh']);
      expect(m.secretOps.where((String op) => op == 'secret.write'), isEmpty);
      expect(m.stored, isNull);
      expect(keysLeft(m), <String>{'id', 'email', 'app_setting'});
      await h.signIn();
      expect(
        h.browser.authorizationUrl!.queryParameters['login_hint'],
        'sub-1',
      );
    });

    flowTest('memory only, even on macOS: revoked and deleted, the store '
        'untouched', () async {
      final Machine m = legacy();
      final Harness h = Harness(m.run(unavailable, migrateLegacy: true));

      await printed(() async {
        await expectLater(
          h.plugin.signInSilently(),
          platformError('sign_in_required'),
        );
      });
      expect(await h.revoked(), <String>['old-refresh']);
      expect(keysLeft(m), <String>{'id', 'email', 'app_setting'});
      expect(m.secretOps, isEmpty);
    });

    flowTest(
      'failed: the 0.3 keys are left for a run that can move them',
      () async {
        final Machine m = legacy();
        final Harness h = Harness(m.run(locked, migrateLegacy: true));

        await printed(() async {
          await expectLater(
            h.plugin.signInSilently(),
            platformError('sign_in_failed'),
          );
        });
        expect(await h.revoked(), isEmpty);
        expect(keysLeft(m), contains('refreshToken'));
      },
    );
  });
}

/// A store that reports the isolate it runs in and accepts the probe.
final class _IsolateReportingStore implements SecretStore {
  _IsolateReportingStore(this._report);

  final SendPort _report;
  final Map<String, String> _values = <String, String>{};

  @override
  Future<String?> read(String account) async => _values[account];

  @override
  Future<void> write(String account, String secret) async {
    _report.send(Isolate.current.debugName);
    _values[account] = secret;
  }

  @override
  Future<void> delete(String account) async => _values.remove(account);
}
