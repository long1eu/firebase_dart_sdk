// Unit tests of AppleSignInPresenter against a fake of the plugin's method channel: the calls go
// through the real MethodChannel, and errors come back as the PlatformExceptions the Swift side
// sends.

import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:secure_flow/secure_flow.dart';
import 'package:secure_flow_flutter/secure_flow_flutter.dart';
import 'package:secure_flow_flutter/provider_app.dart' show ProviderAppChannel;
import 'package:secure_flow_flutter/src/apple_sign_in_presenter.dart'
    show appleScopes;

const MethodChannel _channel = MethodChannel('secure_flow_flutter/apple');

const String _rawNonce = 'raw-nonce-0123456789abcdefghijklmnopqrstuvwxyz';
final String _hashedNonce = sha256.convert(utf8.encode(_rawNonce)).toString();
const String _state = 'state-of-this-run';

/// An unsigned JWT with [claims], enough for the presenter's nonce check.
String _jwt(Map<String, Object?> claims) {
  String part(Object value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  return '${part(<String, String>{'alg': 'RS256', 'kid': 'k'})}.${part(claims)}.c2lnbmF0dXJl';
}

/// The native side: its availability answer, the calls it received, and what `signIn` does.
class FakeApple {
  Map<String, Object?>? availability = <String, Object?>{
    'platform': 'ios',
    'major': 17,
    'minor': 2,
    'patch': 0,
    'available': true,
  };
  final List<MethodCall> calls = <MethodCall>[];

  /// The answer of `signIn`; by default one whose token carries the nonce of the call.
  Future<Object?> Function(Map<Object?, Object?> args)? onSignIn;

  /// What `cancel` does with the generation it names; by default nothing.
  void Function(int generation)? onCancel;

  Future<Object?> handle(MethodCall call) async {
    calls.add(call);
    switch (call.method) {
      case 'availability':
        return availability;
      case 'signIn':
        final Map<Object?, Object?> args =
            call.arguments as Map<Object?, Object?>;
        final Future<Object?> Function(Map<Object?, Object?>)? custom =
            onSignIn;
        if (custom != null) {
          return custom(args);
        }
        return <String, Object?>{
          'identityToken': _jwt(<String, Object?>{
            'iss': 'https://appleid.apple.com',
            'sub': 'user-1',
            'nonce': args['nonce'],
          }),
          'authorizationCode': 'auth-code-secret',
          'user': 'user-1',
        };
      case 'cancel':
        final Map<Object?, Object?> args =
            call.arguments as Map<Object?, Object?>;
        onCancel?.call(args['generation']! as int);
        return null;
    }
    throw MissingPluginException(call.method);
  }

  List<MethodCall> get signIns => <MethodCall>[
    for (final MethodCall c in calls)
      if (c.method == 'signIn') c,
  ];
}

OAuthFlow _flow({
  List<String> scopes = const <String>['email', 'name'],
  String? rawNonce = _rawNonce,
  String? hashedNonce,
  bool useDefaultHash = true,
}) => OAuthFlow.authorization(
  providerId: 'apple.com',
  authorizationUrl: (String _) =>
      throw UnsupportedError('Sign in with Apple runs natively.'),
  state: _state,
  scopes: scopes,
  rawNonce: rawNonce,
  hashedNonce: useDefaultHash ? _hashedNonce : hashedNonce,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeApple fake;

  setUp(() {
    fake = FakeApple();
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, fake.handle);
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });

  group('canSignIn', () {
    Future<bool> canSignIn(
      TargetPlatform platform,
      Map<String, Object?>? answer, [
      String providerId = 'apple.com',
    ]) async {
      debugDefaultTargetPlatformOverride = platform;
      fake.availability = answer;
      final AppleSignInPresenter presenter =
          await AppleSignInPresenter.create();
      return presenter.canSignIn(providerId);
    }

    Map<String, Object?> os(String platform, int major, int minor) =>
        <String, Object?>{
          'platform': platform,
          'major': major,
          'minor': minor,
          'patch': 0,
          'available': true,
        };

    test('iOS 15.0 and later', () async {
      expect(await canSignIn(TargetPlatform.iOS, os('ios', 14, 8)), isFalse);
      expect(await canSignIn(TargetPlatform.iOS, os('ios', 15, 0)), isTrue);
      expect(await canSignIn(TargetPlatform.iOS, os('ios', 18, 1)), isTrue);
    });

    test('availability says why it cannot sign in', () async {
      Future<ProviderAppAvailability> availability(
        TargetPlatform platform,
        Map<String, Object?>? answer,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        fake.availability = answer;
        return (await AppleSignInPresenter.create()).availability;
      }

      expect(
        await availability(TargetPlatform.iOS, os('ios', 17, 0)),
        ProviderAppAvailability.available,
      );
      expect(
        await availability(TargetPlatform.iOS, os('ios', 12, 0)),
        ProviderAppAvailability.unsupportedVersion,
      );
      expect(
        await availability(TargetPlatform.android, os('ios', 17, 0)),
        ProviderAppAvailability.unsupportedPlatform,
      );
      expect(
        await availability(TargetPlatform.iOS, os('macos', 14, 0)),
        ProviderAppAvailability.pluginMissing,
      );
      expect(
        await availability(TargetPlatform.iOS, null),
        ProviderAppAvailability.pluginMissing,
      );
    });

    test('not iOS 12', () async {
      expect(await canSignIn(TargetPlatform.iOS, os('ios', 12, 5)), isFalse);
    });

    test('macOS 10.15 and later', () async {
      expect(
        await canSignIn(TargetPlatform.macOS, os('macos', 10, 15)),
        isTrue,
      );
      expect(await canSignIn(TargetPlatform.macOS, os('macos', 11, 0)), isTrue);
      expect(await canSignIn(TargetPlatform.macOS, os('macos', 26, 0)), isTrue);
    });

    test('not macOS 10.14', () async {
      expect(
        await canSignIn(TargetPlatform.macOS, os('macos', 10, 14)),
        isFalse,
      );
    });

    test('not when the native #available check says no', () async {
      expect(
        await canSignIn(TargetPlatform.iOS, <String, Object?>{
          ...os('ios', 17, 0),
          'available': false,
        }),
        isFalse,
      );
    });

    test('a recent OS whose native side does not answer available: true is '
        'pluginMissing (a malformed answer)', () async {
      for (final Object? value in <Object?>[false, null, 'true', 1]) {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        fake.availability = <String, Object?>{
          ...os('ios', 17, 0),
          'available': value,
        };
        expect(
          (await AppleSignInPresenter.create()).availability,
          ProviderAppAvailability.pluginMissing,
          reason: '$value',
        );
      }
    });

    test(
      'not when the native platform is not the one Flutter runs on',
      () async {
        expect(
          await canSignIn(TargetPlatform.iOS, os('macos', 14, 0)),
          isFalse,
        );
      },
    );

    test('not with a malformed answer', () async {
      expect(await canSignIn(TargetPlatform.iOS, null), isFalse);
      expect(
        await canSignIn(TargetPlatform.iOS, <String, Object?>{
          'platform': 'ios',
          'major': '17',
          'minor': 0,
          'available': true,
        }),
        isFalse,
      );
    });

    test('never on Android, Windows, Linux or Fuchsia, and the native side is '
        'not asked', () async {
      for (final TargetPlatform platform in <TargetPlatform>[
        TargetPlatform.android,
        TargetPlatform.windows,
        TargetPlatform.linux,
        TargetPlatform.fuchsia,
      ]) {
        expect(await canSignIn(platform, os('ios', 17, 0)), isFalse);
      }
      expect(fake.calls, isEmpty);
    });

    test('not without the native side', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, null);
      final AppleSignInPresenter presenter =
          await AppleSignInPresenter.create();
      expect(presenter.availability, ProviderAppAvailability.pluginMissing);
      expect(presenter.canSignIn('apple.com'), isFalse);
    });

    test('only apple.com', () async {
      final Map<String, Object?> ios = os('ios', 17, 0);
      expect(await canSignIn(TargetPlatform.iOS, ios, 'google.com'), isFalse);
      expect(await canSignIn(TargetPlatform.iOS, ios, 'facebook.com'), isFalse);
      expect(await canSignIn(TargetPlatform.iOS, ios, 'Apple.com'), isFalse);
    });

    test('is a providerApp presenter that an OAuthFlow for another provider '
        'refuses', () async {
      final AppleSignInPresenter presenter =
          await AppleSignInPresenter.create();
      expect(presenter.kind, SecurePresenterKind.providerApp);
      final OAuthFlow google = OAuthFlow.authorization(
        providerId: 'google.com',
        authorizationUrl: (String uri) => Uri.parse('https://example.com'),
        state: _state,
      );
      await expectLater(
        google.run(presenter: presenter),
        throwsA(isA<SecureFlowRefused>()),
      );
      expect(fake.signIns, isEmpty);
    });
  });

  group('nonce', () {
    test(
      'the hashed nonce is sent as the nonce, and the raw nonce never is',
      () async {
        final AppleSignInPresenter presenter =
            await AppleSignInPresenter.create();
        final OAuthResult result = await _flow().run(presenter: presenter);
        expect(result, isA<OAuthTokens>());
        expect(fake.signIns, hasLength(1));
        final Map<Object?, Object?> args =
            fake.signIns.single.arguments as Map<Object?, Object?>;
        expect(args['nonce'], _hashedNonce);
        expect(args.keys.toSet(), <String>{'nonce', 'scopes', 'generation'});
        // Nowhere in what crosses the channel: not as a value, not inside another one.
        for (final MethodCall call in fake.calls) {
          expect(jsonEncode(call.arguments), isNot(contains(_rawNonce)));
          expect(jsonEncode(call.arguments), isNot(contains(_state)));
        }
      },
    );

    test('a request without a hashed nonce fails before the sheet', () async {
      final AppleSignInPresenter presenter =
          await AppleSignInPresenter.create();
      await expectLater(
        _flow(useDefaultHash: false).run(presenter: presenter),
        throwsA(
          isA<ProviderAppSignInException>().having(
            (ProviderAppSignInException e) => e.reason,
            'reason',
            ProviderAppFailureReason.invalidRequest,
          ),
        ),
      );
      expect(fake.signIns, isEmpty);
    });

    test(
      'a raw nonce passed as the hashed nonce fails before the sheet',
      () async {
        final AppleSignInPresenter presenter =
            await AppleSignInPresenter.create();
        for (final String wrong in <String>[
          _rawNonce,
          'AB' * 32, // uppercase hex: Firebase would compare it to lowercase
          'ab' * 31,
          '',
        ]) {
          await expectLater(
            _flow(
              useDefaultHash: false,
              hashedNonce: wrong,
            ).run(presenter: presenter),
            throwsA(isA<ProviderAppSignInException>()),
          );
        }
        expect(fake.signIns, isEmpty);
      },
    );

    test('an ID token for another nonce is refused', () async {
      fake.onSignIn = (Map<Object?, Object?> args) async => <String, Object?>{
        'identityToken': _jwt(<String, Object?>{'nonce': 'cd' * 32}),
        'user': 'user-1',
      };
      final AppleSignInPresenter presenter =
          await AppleSignInPresenter.create();
      await expectLater(
        _flow().run(presenter: presenter),
        throwsA(
          isA<ProviderAppSignInException>().having(
            (ProviderAppSignInException e) => e.reason,
            'reason',
            ProviderAppFailureReason.nonceMismatch,
          ),
        ),
      );
    });

    test('an ID token without a nonce, or not a JWT, is refused', () async {
      final AppleSignInPresenter presenter =
          await AppleSignInPresenter.create();
      for (final Object? token in <Object?>[
        _jwt(<String, Object?>{'sub': 'user-1'}),
        'not-a-jwt',
        'a.%%%.c',
        '',
        null,
      ]) {
        fake.onSignIn = (Map<Object?, Object?> args) async => <String, Object?>{
          'identityToken': token,
          'user': 'user-1',
        };
        await expectLater(
          _flow().run(presenter: presenter),
          throwsA(isA<ProviderAppSignInException>()),
        );
      }
    });
  });

  group('scopes', () {
    test('email and name map to email and fullName', () {
      expect(appleScopes(<String>['email', 'name']), <String>[
        'email',
        'fullName',
      ]);
      expect(appleScopes(<String>['fullName']), <String>['fullName']);
      expect(appleScopes(<String>['openid', 'email', 'email']), <String>[
        'email',
      ]);
      expect(appleScopes(const <String>[]), isEmpty);
    });

    test('an unknown scope is refused', () {
      expect(
        () => appleScopes(<String>['email', 'profile']),
        throwsA(isA<ProviderAppSignInException>()),
      );
    });

    test('the scopes of the flow reach the native side', () async {
      final AppleSignInPresenter presenter =
          await AppleSignInPresenter.create();
      await _flow(scopes: <String>['name']).run(presenter: presenter);
      await _flow(scopes: const <String>[]).run(presenter: presenter);
      expect(
        <Object?>[
          for (final MethodCall c in fake.signIns)
            (c.arguments as Map<Object?, Object?>)['scopes'],
        ],
        <Object?>[
          <String>['fullName'],
          <String>[],
        ],
      );
    });

    test('a flow with a scope Apple does not know does not reach the native '
        'side', () async {
      final AppleSignInPresenter presenter =
          await AppleSignInPresenter.create();
      await expectLater(
        _flow(
          scopes: <String>['https://www.googleapis.com/auth/drive'],
        ).run(presenter: presenter),
        throwsA(isA<ProviderAppSignInException>()),
      );
      expect(fake.signIns, isEmpty);
    });
  });

  group('errors', () {
    Future<Object> failWith(PlatformException e) async {
      fake.onSignIn = (Map<Object?, Object?> args) async => throw e;
      final AppleSignInPresenter presenter =
          await AppleSignInPresenter.create();
      try {
        await _flow().run(presenter: presenter);
      } on Object catch (error) {
        return error;
      }
      fail('no error');
    }

    test('canceled is SecureFlowCancelled', () async {
      expect(
        await failWith(
          PlatformException(
            code: 'canceled',
            details: <String, Object>{'nativeCode': 1001},
          ),
        ),
        isA<SecureFlowCancelled>(),
      );
    });

    test("appCanceled is SecureFlowCancelled with the app's message", () async {
      final Object error = await failWith(
        PlatformException(code: 'appCanceled'),
      );
      expect(error, isA<SecureFlowCancelled>());
      expect(
        (error as SecureFlowCancelled).message,
        'The app cancelled Sign in with Apple.',
      );
      final Object person = await failWith(PlatformException(code: 'canceled'));
      expect(
        (person as SecureFlowCancelled).message,
        'The person cancelled Sign in with Apple.',
      );
    });

    test('unavailable is SecureFlowRefused', () async {
      expect(
        await failWith(PlatformException(code: 'unavailable')),
        isA<SecureFlowRefused>(),
      );
    });

    test('the other codes map to their reasons', () async {
      final Map<String, ProviderAppFailureReason> codes =
          <String, ProviderAppFailureReason>{
            'busy': ProviderAppFailureReason.busy,
            'noWindow': ProviderAppFailureReason.noWindow,
            'invalidRequest': ProviderAppFailureReason.invalidRequest,
            'invalidResponse': ProviderAppFailureReason.invalidResponse,
            'notHandled': ProviderAppFailureReason.notHandled,
            'failed': ProviderAppFailureReason.failed,
            'notInteractive': ProviderAppFailureReason.notInteractive,
            'unknown': ProviderAppFailureReason.unknown,
            'somethingNew': ProviderAppFailureReason.unknown,
          };
      for (final MapEntry<String, ProviderAppFailureReason> entry
          in codes.entries) {
        final Object error = await failWith(
          PlatformException(
            code: entry.key,
            details: <String, Object>{'nativeCode': 1004},
          ),
        );
        expect(error, isA<ProviderAppSignInException>(), reason: entry.key);
        expect(
          (error as ProviderAppSignInException).reason,
          entry.value,
          reason: entry.key,
        );
        expect(error.providerId, 'apple.com');
      }
    });

    test('an error carries no token, code, nonce or native text', () async {
      final String token = _jwt(<String, Object?>{'nonce': _hashedNonce});
      for (final String code in <String>['failed', 'unknown', 'canceled']) {
        final Object error = await failWith(
          PlatformException(
            code: code,
            message: 'token $token code auth-code-secret nonce $_hashedNonce',
            details: <String, Object>{
              'nativeCode': 1000,
              'identityToken': token,
              'authorizationCode': 'auth-code-secret',
            },
          ),
        );
        for (final String text in <String>[
          error.toString(),
          if (error is ProviderAppSignInException) error.message,
          if (error is SecureFlowException) error.message,
        ]) {
          expect(text, isNot(contains(token)), reason: code);
          expect(text, isNot(contains('auth-code-secret')), reason: code);
          expect(text, isNot(contains(_hashedNonce)), reason: code);
          expect(text, isNot(contains(_rawNonce)), reason: code);
          expect(text, isNot(contains('token ')), reason: code);
        }
      }
    });

    test(
      'the native code is kept when it is an integer, and only then',
      () async {
        final Object withCode = await failWith(
          PlatformException(
            code: 'failed',
            details: <String, Object>{'nativeCode': 1004},
          ),
        );
        expect((withCode as ProviderAppSignInException).nativeCode, 1004);
        expect(withCode.message, contains('1004'));
        final Object withText = await failWith(
          PlatformException(
            code: 'failed',
            details: <String, Object>{'nativeCode': 'secret'},
          ),
        );
        expect((withText as ProviderAppSignInException).nativeCode, isNull);
        expect(withText.toString(), isNot(contains('secret')));
      },
    );

    test('the results print no secret', () async {
      fake.onSignIn = (Map<Object?, Object?> args) async => <String, Object?>{
        'identityToken': _jwt(<String, Object?>{'nonce': args['nonce']}),
        'authorizationCode': 'auth-code-secret',
        'user': 'user-1',
        'email': 'person@example.com',
        'fullName': <String, Object?>{'givenName': 'Given'},
      };
      final AppleSignInPresenter presenter =
          await AppleSignInPresenter.create();
      final AppleOAuthTokens tokens =
          await _flow().run(presenter: presenter) as AppleOAuthTokens;
      final String printed =
          '$tokens ${tokens.details} ${tokens.details.fullName} '
          '$presenter';
      expect(printed, isNot(contains(tokens.idToken)));
      expect(printed, isNot(contains('auth-code-secret')));
      expect(printed, isNot(contains('person@example.com')));
      expect(printed, isNot(contains('Given')));
    });

    test('a second sign-in while one is on screen is busy, and the native side '
        'is not asked', () async {
      final Completer<void> close = Completer<void>();
      fake.onSignIn = (Map<Object?, Object?> args) async {
        await close.future; // the sheet stays on screen
        return <String, Object?>{
          'identityToken': _jwt(<String, Object?>{'nonce': args['nonce']}),
          'user': 'user-1',
        };
      };
      final AppleSignInPresenter presenter =
          await AppleSignInPresenter.create();
      final Future<OAuthResult> first = _flow().run(presenter: presenter);
      await expectLater(
        _flow().run(presenter: presenter),
        throwsA(
          isA<ProviderAppSignInException>().having(
            (ProviderAppSignInException e) => e.reason,
            'reason',
            ProviderAppFailureReason.busy,
          ),
        ),
      );
      close.complete();
      expect(await first, isA<OAuthTokens>());
      expect(fake.signIns, hasLength(1));
      // Once the sheet is closed, the presenter takes a new sign-in.
      expect(await _flow().run(presenter: presenter), isA<OAuthTokens>());
    });
  });

  group('nonce pairing', () {
    test('a hashed nonce that is not the hash of the raw nonce fails before '
        'the sheet', () async {
      final AppleSignInPresenter presenter =
          await AppleSignInPresenter.create();
      // 64 lowercase hex digits, but of another value: a raw nonce that is itself hex passes the
      // shape check, so the pair is checked too.
      final String other = sha256.convert(utf8.encode('other')).toString();
      await expectLater(
        _flow(
          useDefaultHash: false,
          hashedNonce: other,
        ).run(presenter: presenter),
        throwsA(isA<ProviderAppSignInException>()),
      );
      final String hexRaw = 'ab' * 32;
      await expectLater(
        _flow(
          rawNonce: hexRaw,
          useDefaultHash: false,
          hashedNonce: hexRaw,
        ).run(presenter: presenter),
        throwsA(isA<ProviderAppSignInException>()),
      );
      expect(fake.signIns, isEmpty);
    });

    test(
      'without the raw nonce in the request, a well-formed hash is sent',
      () async {
        final AppleSignInPresenter presenter =
            await AppleSignInPresenter.create();
        await _flow(rawNonce: null).run(presenter: presenter);
        expect(
          (fake.signIns.single.arguments as Map<Object?, Object?>)['nonce'],
          _hashedNonce,
        );
      },
    );
  });

  group('cancel', () {
    /// signIn answers stay open until the test completes them, per generation.
    late Map<int, Completer<Object?>> open;

    setUp(() {
      open = <int, Completer<Object?>>{};
      fake.onSignIn = (Map<Object?, Object?> args) {
        final Completer<Object?> answer = Completer<Object?>();
        open[args['generation']! as int] = answer;
        return answer.future;
      };
    });

    Map<String, Object?> credential(String user) => <String, Object?>{
      'identityToken': _jwt(<String, Object?>{
        'sub': user,
        'nonce': _hashedNonce,
      }),
      'user': user,
    };

    PlatformException appCanceled() => PlatformException(
      code: 'appCanceled',
      message: 'Sign in with Apple failed.',
    );

    /// The generations of the signIn calls, in order.
    List<int> generations() => <int>[
      for (final MethodCall c in fake.signIns)
        (c.arguments as Map<Object?, Object?>)['generation']! as int,
    ];

    List<int> cancels() => <int>[
      for (final MethodCall c in fake.calls)
        if (c.method == 'cancel')
          (c.arguments as Map<Object?, Object?>)['generation']! as int,
    ];

    /// iOS 16+: a cancel closes the sheet; the native side answers the sign-in `appCanceled`.
    void closesOnCancel() =>
        fake.onCancel = (int generation) =>
            open[generation]?.completeError(appCanceled());

    TypeMatcher<ProviderAppSignInException> reason(
      ProviderAppFailureReason r,
    ) => isA<ProviderAppSignInException>().having(
      (ProviderAppSignInException e) => e.reason,
      'reason',
      r,
    );

    test(
      'a timeout cancels the native sign-in, and a new sign-in then works',
      () async {
        closesOnCancel();
        final AppleSignInPresenter presenter =
            await AppleSignInPresenter.create();
        await expectLater(
          _flow().run(
            presenter: presenter,
            timeout: const Duration(milliseconds: 50),
          ),
          throwsA(isA<SecureFlowTimeout>()),
        );
        await pumpEventQueue();
        expect(cancels(), <int>[generations().single]);
        final Future<OAuthResult> second = _flow().run(presenter: presenter);
        await pumpEventQueue();
        open[generations().last]!.complete(credential('user-2'));
        final AppleOAuthTokens tokens = await second as AppleOAuthTokens;
        expect(tokens.details.user, 'user-2');
      },
    );

    test("the run's cancel future cancels the native sign-in", () async {
      final AppleSignInPresenter presenter =
          await AppleSignInPresenter.create();
      final Completer<void> stop = Completer<void>();
      final Future<OAuthResult> run = _flow().run(
        presenter: presenter,
        cancel: stop.future,
      );
      await pumpEventQueue();
      stop.complete();
      await expectLater(run, throwsA(isA<SecureFlowCancelled>()));
      await pumpEventQueue();
      expect(cancels(), <int>[generations().single]);
    });

    test('cancelPending cancels the sign-in in progress, with the message of '
        "an app's cancel", () async {
      closesOnCancel();
      final AppleSignInPresenter presenter =
          await AppleSignInPresenter.create();
      final Future<OAuthResult> run = _flow().run(presenter: presenter);
      await pumpEventQueue();
      await presenter.cancelPending();
      await expectLater(
        run,
        throwsA(
          isA<SecureFlowCancelled>().having(
            (SecureFlowCancelled e) => e.message,
            'message',
            'The app cancelled Sign in with Apple.',
          ),
        ),
      );
      expect(cancels(), <int>[generations().single]);
      // Nothing pending: a second call sends nothing.
      await presenter.cancelPending();
      expect(cancels(), hasLength(1));
    });

    test('each sign-in has its own generation, and a cancel names the right '
        'one', () async {
      closesOnCancel();
      final AppleSignInPresenter presenter =
          await AppleSignInPresenter.create();
      final Future<OAuthResult> first = _flow().run(presenter: presenter);
      await pumpEventQueue();
      open[generations()[0]]!.complete(credential('user-1'));
      await first;
      final Future<OAuthResult> second = _flow().run(presenter: presenter);
      await pumpEventQueue();
      await presenter.cancelPending();
      await expectLater(second, throwsA(isA<SecureFlowCancelled>()));
      expect(generations(), hasLength(2));
      expect(generations()[1], isNot(generations()[0]));
      expect(cancels(), <int>[generations()[1]]);
    });

    test('generations start at a random value per presenter, so two presenters '
        'on one native side do not share them', () async {
      final AppleSignInPresenter a = await AppleSignInPresenter.create();
      final AppleSignInPresenter b = await AppleSignInPresenter.create();
      final Future<OAuthResult> runA = _flow().run(presenter: a);
      final Future<OAuthResult> runB = _flow().run(presenter: b);
      await pumpEventQueue();
      expect(generations().toSet(), hasLength(2));
      for (final Completer<Object?> c in open.values) {
        c.complete(credential('u'));
      }
      await Future.wait(<Future<OAuthResult>>[runA, runB]);
    });

    test('after a hot restart, a request left alive natively cannot complete '
        'or be cancelled by a new one', () async {
      // A native side like the real one: one request per engine, kept across a hot restart;
      // busy while it lives; a cancel only for its generation.
      int? active;
      fake.onSignIn = (Map<Object?, Object?> args) {
        if (active != null) {
          throw PlatformException(code: 'busy');
        }
        final int generation = args['generation']! as int;
        active = generation;
        final Completer<Object?> answer = Completer<Object?>();
        open[generation] = answer;
        return answer.future;
      };
      final List<int> cancelled = <int>[];
      fake.onCancel = (int generation) {
        if (generation == active) {
          cancelled.add(generation);
        }
      };

      final AppleSignInPresenter before = await AppleSignInPresenter.create();
      unawaited(
        _flow()
            .run(presenter: before)
            .then<void>((_) {}, onError: (Object _) {}),
      );
      await pumpEventQueue();
      final int old = generations().single;

      // Hot restart: new isolate state (a new presenter with a new channel object, whose counter
      // starts again at its own random value), the native request of `old` still alive, its reply
      // going to a call that no longer listens.
      final AppleSignInPresenter after = await AppleSignInPresenter.create();
      await expectLater(
        _flow().run(presenter: after),
        throwsA(reason(ProviderAppFailureReason.busy)),
      );
      final int fresh = generations().last;
      expect(fresh, isNot(old));

      // The new isolate cancels a sign-in of its own: the old request is not touched.
      final Future<OAuthResult> retry = _flow().run(presenter: after);
      final Future<void> cancelling = after.cancelPending();
      await expectLater(retry, throwsA(isA<Exception>()));
      await cancelling;
      expect(cancelled, isEmpty);

      // The old sheet answers: its credential goes to the old call only.
      open[old]!.complete(credential('user-before-restart'));
      active = null;
      final Future<OAuthResult> third = _flow().run(presenter: after);
      await pumpEventQueue();
      final int newest = generations().last;
      expect(newest, isNot(old));
      open[newest]!.complete(credential('user-after-restart'));
      final AppleOAuthTokens tokens = await third as AppleOAuthTokens;
      expect(tokens.details.user, 'user-after-restart');
    });

    test(
      'a cancel that comes after the native result keeps the credential',
      () async {
        // The native side already answered: its cancel finds nothing to cancel.
        final AppleSignInPresenter presenter =
            await AppleSignInPresenter.create();
        final Future<OAuthResult> run = _flow().run(presenter: presenter);
        await pumpEventQueue();
        open[generations().single]!.complete(credential('user-1'));
        final Future<void> cancelling = presenter.cancelPending();
        final AppleOAuthTokens tokens = await run as AppleOAuthTokens;
        await cancelling;
        expect(tokens.details.user, 'user-1');
      },
    );

    test('a run that ends with its result sends no cancel', () async {
      final AppleSignInPresenter presenter =
          await AppleSignInPresenter.create();
      final Completer<void> stop = Completer<void>();
      final Future<OAuthResult> run = _flow().run(
        presenter: presenter,
        cancel: stop.future,
        timeout: const Duration(milliseconds: 100),
      );
      await pumpEventQueue();
      open[generations().single]!.complete(credential('user-1'));
      expect(await run, isA<OAuthTokens>());
      stop.complete();
      await Future<void>.delayed(const Duration(milliseconds: 150));
      await presenter.cancelPending();
      expect(cancels(), isEmpty);
    });

    test('an abandon signal after the answer cancels nothing and leaves a '
        'newer sign-in alone', () async {
      final AppleSignInPresenter presenter =
          await AppleSignInPresenter.create();
      final Completer<void> abandonedA = Completer<void>();
      OAuthAppRequest request(Future<void>? abandoned) => OAuthAppRequest(
        providerId: 'apple.com',
        scopes: const <String>['email'],
        state: _state,
        rawNonce: _rawNonce,
        hashedNonce: _hashedNonce,
        abandoned: abandoned,
      );
      final Future<OAuthResult> a = presenter.signIn(
        request(abandonedA.future),
      );
      await pumpEventQueue();
      open[generations()[0]]!.complete(credential('user-a'));
      await a;
      final Future<OAuthResult> b = presenter.signIn(request(null));
      await pumpEventQueue();
      abandonedA.complete(); // late: A is over
      await pumpEventQueue();
      expect(cancels(), isEmpty);
      // B is still the pending sign-in: a third one is busy without asking the native side.
      await expectLater(
        presenter.signIn(request(null)),
        throwsA(reason(ProviderAppFailureReason.busy)),
      );
      expect(generations(), hasLength(2));
      open[generations()[1]]!.complete(credential('user-b'));
      await b;
    });

    test('the late native answer of an abandoned sign-in does not free a newer '
        "sign-in's slot", () async {
      // The native side answers the cancel at once but the abandoned call only later.
      final AppleSignInPresenter presenter =
          await AppleSignInPresenter.create();
      await expectLater(
        _flow().run(
          presenter: presenter,
          timeout: const Duration(milliseconds: 50),
        ),
        throwsA(isA<SecureFlowTimeout>()),
      );
      await pumpEventQueue();
      final Future<OAuthResult> second = _flow().run(presenter: presenter);
      await pumpEventQueue();
      expect(generations(), hasLength(2));
      open[generations()[0]]!.completeError(appCanceled()); // late
      await pumpEventQueue();
      await expectLater(
        _flow().run(presenter: presenter),
        throwsA(reason(ProviderAppFailureReason.busy)),
      );
      expect(generations(), hasLength(2));
      open[generations()[1]]!.complete(credential('user-2'));
      expect(await second, isA<OAuthTokens>());
    });

    test('a new sign-in waits for the native answer to the previous cancel '
        '(iOS 16: no transient busy)', () async {
      // The native side answers `cancel` only once the old sheet is gone, and is busy until then.
      final Completer<void> sheetGone = Completer<void>();
      bool sheetUp = true;
      fake.onCancel = (int generation) {
        open[generation]?.completeError(appCanceled());
      };
      final Future<Object?> Function(MethodCall) base = fake.handle;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, (MethodCall call) async {
            if (call.method == 'cancel') {
              await base(call);
              await sheetGone.future;
              sheetUp = false;
              return null;
            }
            if (call.method == 'signIn' && fake.signIns.isNotEmpty && sheetUp) {
              fake.calls.add(call);
              throw PlatformException(code: 'busy');
            }
            return base(call);
          });
      final AppleSignInPresenter presenter =
          await AppleSignInPresenter.create();
      await expectLater(
        _flow().run(
          presenter: presenter,
          timeout: const Duration(milliseconds: 50),
        ),
        throwsA(isA<SecureFlowTimeout>()),
      );
      final Future<OAuthResult> second = _flow().run(presenter: presenter);
      await pumpEventQueue();
      expect(fake.signIns, hasLength(1)); // waiting, not busy
      sheetGone.complete();
      await pumpEventQueue();
      expect(fake.signIns, hasLength(2));
      open[generations().last]!.complete(credential('user-2'));
      expect(await second, isA<OAuthTokens>());
    });

    test('a cancel while a new sign-in waits for the previous cancel opens no '
        'sheet', () async {
      final Completer<void> sheetGone = Completer<void>();
      fake.onCancel = (int generation) {
        open[generation]?.completeError(appCanceled());
      };
      final Future<Object?> Function(MethodCall) base = fake.handle;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, (MethodCall call) async {
            if (call.method == 'cancel') {
              await base(call);
              await sheetGone.future;
              return null;
            }
            return base(call);
          });
      final AppleSignInPresenter presenter =
          await AppleSignInPresenter.create();
      await expectLater(
        _flow().run(
          presenter: presenter,
          timeout: const Duration(milliseconds: 50),
        ),
        throwsA(isA<SecureFlowTimeout>()),
      );
      final Future<OAuthResult> second = _flow().run(presenter: presenter);
      await pumpEventQueue();
      expect(fake.signIns, hasLength(1)); // waiting for the first cancel
      final Future<void> cancelling = presenter.cancelPending();
      sheetGone.complete();
      await expectLater(second, throwsA(isA<SecureFlowCancelled>()));
      await cancelling;
      expect(
        fake.signIns,
        hasLength(1),
      ); // no signIn, so no sheet nobody listens to
    });

    test('a third sign-in still waits for the first cancel after the second '
        'sign-in was cancelled while it waited (no transient busy)', () async {
      // The native side answers the cancel of the first sign-in only once its sheet is gone, and
      // the cancel of a sign-in it never saw at once.
      final Completer<void> sheetGone = Completer<void>();
      bool sheetUp = true;
      fake.onCancel = (int generation) {
        open[generation]?.completeError(appCanceled());
      };
      final Future<Object?> Function(MethodCall) base = fake.handle;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, (MethodCall call) async {
            if (call.method == 'cancel') {
              final bool active = open.containsKey(
                (call.arguments as Map<Object?, Object?>)['generation'],
              );
              await base(call);
              if (active) {
                await sheetGone.future;
                sheetUp = false;
              }
              return null;
            }
            if (call.method == 'signIn' && fake.signIns.isNotEmpty && sheetUp) {
              fake.calls.add(call);
              throw PlatformException(code: 'busy');
            }
            return base(call);
          });
      final AppleSignInPresenter presenter =
          await AppleSignInPresenter.create();
      await expectLater(
        _flow().run(
          presenter: presenter,
          timeout: const Duration(milliseconds: 50),
        ),
        throwsA(isA<SecureFlowTimeout>()),
      );
      final Future<OAuthResult> second = _flow().run(presenter: presenter);
      await pumpEventQueue();
      final Future<void> secondFails = expectLater(
        second,
        throwsA(isA<SecureFlowCancelled>()),
      );
      await presenter
          .cancelPending(); // answered at once: it never reached the native side
      expect(cancels(), hasLength(2));
      final Future<OAuthResult> third = _flow().run(presenter: presenter);
      await pumpEventQueue();
      expect(
        fake.signIns,
        hasLength(1),
      ); // waiting for the first sheet, not busy
      sheetGone.complete();
      await secondFails;
      await pumpEventQueue();
      expect(fake.signIns, hasLength(2));
      open[generations().last]!.complete(credential('user-3'));
      expect(await third, isA<OAuthTokens>());
    });

    test('a cancel the native side never answers is released after '
        'cancelWait', () async {
      // iOS 16+, if Apple never reported the sheet gone: the native cancel is never answered, and
      // the native side stays busy.
      fake.onCancel = (int generation) {
        open[generation]?.completeError(appCanceled());
      };
      final Future<Object?> Function(MethodCall) base = fake.handle;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, (MethodCall call) async {
            if (call.method == 'cancel') {
              await base(call);
              await Completer<void>().future; // never
            }
            if (call.method == 'signIn' && fake.signIns.isNotEmpty) {
              fake.calls.add(call);
              throw PlatformException(code: 'busy');
            }
            return base(call);
          });
      final AppleSignInPresenter presenter =
          await AppleSignInPresenter.create();
      final Future<OAuthResult> first = _flow().run(presenter: presenter);
      await pumpEventQueue();
      final Future<void> firstFails = expectLater(
        first,
        throwsA(isA<SecureFlowCancelled>()),
      );
      final Stopwatch clock = Stopwatch()..start();
      await presenter.cancelPending(); // completes after cancelWait
      expect(
        clock.elapsed,
        greaterThanOrEqualTo(ProviderAppChannel.cancelWait),
      );
      await firstFails;
      // Released here; the native side is still busy, and says so at once.
      clock.reset();
      await expectLater(
        _flow().run(presenter: presenter),
        throwsA(reason(ProviderAppFailureReason.busy)),
      );
      expect(clock.elapsed, lessThan(ProviderAppChannel.cancelWait));
    });

    test('iOS 15: busy while the old sheet is up, then a new sign-in gets its '
        'own answer', () async {
      bool oldSheetUp = false;
      fake.onCancel = (int generation) {
        oldSheetUp = true; // answered at once, the sheet stays
        open[generation]?.completeError(appCanceled());
      };
      final Future<Object?> Function(Map<Object?, Object?>) answering =
          fake.onSignIn!;
      fake.onSignIn = (Map<Object?, Object?> args) async {
        if (oldSheetUp) {
          throw PlatformException(code: 'busy');
        }
        return answering(args);
      };
      final AppleSignInPresenter presenter =
          await AppleSignInPresenter.create();
      await expectLater(
        _flow().run(
          presenter: presenter,
          timeout: const Duration(milliseconds: 50),
        ),
        throwsA(isA<SecureFlowTimeout>()),
      );
      await pumpEventQueue();
      await expectLater(
        _flow().run(presenter: presenter),
        throwsA(reason(ProviderAppFailureReason.busy)),
      );
      oldSheetUp = false; // the person closes it
      final Future<OAuthResult> third = _flow().run(presenter: presenter);
      await pumpEventQueue();
      open[generations().last]!.complete(credential('user-new'));
      final AppleOAuthTokens tokens = await third as AppleOAuthTokens;
      expect(tokens.details.user, 'user-new');
      expect(generations().toSet(), hasLength(generations().length));
    });
  });

  group('native side', () {
    test('missing during signIn is missingPlugin', () async {
      final AppleSignInPresenter presenter =
          await AppleSignInPresenter.create();
      fake.onSignIn = (Map<Object?, Object?> args) async =>
          throw MissingPluginException();
      await expectLater(
        _flow().run(presenter: presenter),
        throwsA(
          isA<ProviderAppSignInException>().having(
            (ProviderAppSignInException e) => e.reason,
            'reason',
            ProviderAppFailureReason.missingPlugin,
          ),
        ),
      );
    });

    test('an availability error means unavailable', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            _channel,
            (MethodCall call) async => throw PlatformException(code: 'x'),
          );
      final AppleSignInPresenter presenter =
          await AppleSignInPresenter.create();
      expect(presenter.availability, ProviderAppAvailability.pluginMissing);
    });

    test('the exception is a ProviderAppException of secure_flow, with a '
        'coarse kind', () {
      ProviderAppExceptionKind kind(ProviderAppFailureReason r) =>
          (ProviderAppSignInException('apple.com', r) as ProviderAppException)
              .kind;
      final ProviderAppException e = ProviderAppSignInException(
        'apple.com',
        ProviderAppFailureReason.failed,
      );
      expect(e.providerId, 'apple.com');
      expect(e.message, isNotEmpty);
      expect(
        kind(ProviderAppFailureReason.nonceMismatch),
        ProviderAppExceptionKind.nonceMismatch,
      );
      expect(
        kind(ProviderAppFailureReason.invalidRequest),
        ProviderAppExceptionKind.invalidRequest,
      );
      for (final ProviderAppFailureReason r
          in ProviderAppFailureReason.values) {
        if (r != ProviderAppFailureReason.nonceMismatch &&
            r != ProviderAppFailureReason.invalidRequest) {
          expect(kind(r), ProviderAppExceptionKind.other, reason: r.name);
        }
      }
    });
  });

  group('redaction', () {
    test('the authorization code and the identity token never appear in '
        'printed output', () async {
      const String code = 'c0de-single-use-authorization-code';
      final AppleSignInPresenter presenter =
          await AppleSignInPresenter.create();
      fake.onSignIn = (Map<Object?, Object?> args) async => <String, Object?>{
        'identityToken': _jwt(<String, Object?>{
          'sub': 'user-1',
          'nonce': args['nonce'],
        }),
        'authorizationCode': code,
        'user': 'user-1',
        'email': 'person@example.com',
        'fullName': <String, Object?>{'givenName': 'Given'},
      };
      final AppleOAuthTokens tokens =
          await _flow().run(presenter: presenter) as AppleOAuthTokens;
      final AppleSignInDetails details = tokens.details;
      expect(details.authorizationCode, code); // there for revocation
      final List<String> printed = <String>[
        '$tokens',
        '$details',
        '${details.fullName}',
        '$presenter',
        const AppleSignInDetails(authorizationCode: code).toString(),
      ];
      // Errors after the code came back: a nonce mismatch carrying it, and native errors whose
      // message and details hold it.
      fake.onSignIn = (Map<Object?, Object?> args) async => <String, Object?>{
        'identityToken': _jwt(<String, Object?>{'nonce': 'cd' * 32}),
        'authorizationCode': code,
      };
      for (final Future<OAuthResult> Function() attempt
          in <Future<OAuthResult> Function()>[
            () => _flow().run(presenter: presenter),
            () {
              fake.onSignIn = (Map<Object?, Object?> args) async =>
                  throw PlatformException(
                    code: 'failed',
                    message: 'code $code token ${tokens.idToken}',
                    details: <String, Object?>{
                      'authorizationCode': code,
                      'identityToken': tokens.idToken,
                      'nativeCode': 1004,
                    },
                  );
              return _flow().run(presenter: presenter);
            },
          ]) {
        try {
          await attempt();
          fail('expected an error');
        } on Object catch (e) {
          printed.add('$e');
          if (e is ProviderAppSignInException) {
            printed.add(e.message);
          }
        }
      }
      for (final String text in printed) {
        expect(text, isNot(contains(code)));
        expect(text, isNot(contains(tokens.idToken)));
        expect(text, isNot(contains('user-1')));
        expect(text, isNot(contains('person@example.com')));
      }
    });
  });

  group('details', () {
    test(
      'the first sign-in carries the name, the email and the code',
      () async {
        fake.onSignIn = (Map<Object?, Object?> args) async => <String, Object?>{
          'identityToken': _jwt(<String, Object?>{
            'sub': 'user-1',
            'email': 'person@privaterelay.appleid.com',
            'nonce': args['nonce'],
          }),
          'authorizationCode': 'auth-code-1',
          'user': 'user-1',
          'email': 'person@privaterelay.appleid.com',
          'fullName': <String, Object?>{
            'givenName': 'Given',
            'familyName': 'Family',
            'middleName': null,
          },
        };
        final AppleSignInPresenter presenter =
            await AppleSignInPresenter.create();
        final AppleOAuthTokens tokens =
            await _flow().run(presenter: presenter) as AppleOAuthTokens;
        expect(tokens.accessToken, isNull);
        final AppleSignInDetails details = tokens.details;
        expect(details.user, 'user-1');
        expect(details.authorizationCode, 'auth-code-1');
        expect(details.email, 'person@privaterelay.appleid.com');
        expect(details.fullName!.givenName, 'Given');
        expect(details.fullName!.familyName, 'Family');
        expect(details.fullName!.middleName, isNull);
        expect(details.fullName!.displayName, 'Given Family');
      },
    );

    test('a later sign-in has no name and no email', () async {
      fake.onSignIn = (Map<Object?, Object?> args) async => <String, Object?>{
        'identityToken': _jwt(<String, Object?>{'nonce': args['nonce']}),
        'authorizationCode': 'auth-code-2',
        'user': 'user-1',
        'fullName': <String, Object?>{},
      };
      final AppleSignInPresenter presenter =
          await AppleSignInPresenter.create();
      final AppleOAuthTokens tokens =
          await _flow().run(presenter: presenter) as AppleOAuthTokens;
      final AppleSignInDetails details = tokens.details;
      expect(details.fullName, isNull);
      expect(details.email, isNull);
      expect(details.authorizationCode, 'auth-code-2');
    });

    test('the details belong to their result only', () async {
      final AppleSignInPresenter presenter =
          await AppleSignInPresenter.create();
      final AppleOAuthTokens first =
          await _flow().run(presenter: presenter) as AppleOAuthTokens;
      fake.onSignIn = (Map<Object?, Object?> args) async => <String, Object?>{
        'identityToken': _jwt(<String, Object?>{
          'sub': 'user-2',
          'nonce': args['nonce'],
        }),
        'user': 'user-2',
      };
      final AppleOAuthTokens second =
          await _flow().run(presenter: presenter) as AppleOAuthTokens;
      expect(second.details.user, 'user-2');
      expect(first.details.user, isNot('user-2'));
      // A copy made from the token alone has no details: it is not an AppleOAuthTokens.
      final OAuthResult copy = OAuthTokens(idToken: first.idToken);
      expect(copy, isNot(isA<AppleOAuthTokens>()));
    });

    // The user identifier and the email cross the channel next to the token, unsigned: a value
    // the token does not carry is dropped, the rest of the result stays.
    final Map<String, (Map<String, Object?>, Map<String, Object?>)> untied =
        <String, (Map<String, Object?>, Map<String, Object?>)>{
          'a user that is not the sub of the token': (
            <String, Object?>{'sub': 'user-1', 'email': 'person@example.com'},
            <String, Object?>{'user': 'user-2', 'email': 'person@example.com'},
          ),
          'a user when the token has no sub': (
            <String, Object?>{'email': 'person@example.com'},
            <String, Object?>{'user': 'user-1', 'email': 'person@example.com'},
          ),
          'a user when the sub of the token is not a string': (
            <String, Object?>{'sub': 1, 'email': 'person@example.com'},
            <String, Object?>{'user': '1', 'email': 'person@example.com'},
          ),
          'an email that is not the email of the token': (
            <String, Object?>{'sub': 'user-1', 'email': 'person@example.com'},
            <String, Object?>{'user': 'user-1', 'email': 'other@example.com'},
          ),
          'an email when the token has none': (
            <String, Object?>{'sub': 'user-1'},
            <String, Object?>{'user': 'user-1', 'email': 'person@example.com'},
          ),
        };
    untied.forEach((
      String name,
      (Map<String, Object?>, Map<String, Object?>) sent,
    ) {
      test('$name is dropped', () async {
        final (Map<String, Object?> claims, Map<String, Object?> beside) = sent;
        fake.onSignIn = (Map<Object?, Object?> args) async => <String, Object?>{
          'identityToken': _jwt(<String, Object?>{
            ...claims,
            'nonce': args['nonce'],
          }),
          'authorizationCode': 'auth-code-1',
          ...beside,
        };
        final AppleSignInPresenter presenter =
            await AppleSignInPresenter.create();
        final AppleOAuthTokens tokens =
            await _flow().run(presenter: presenter) as AppleOAuthTokens;
        final AppleSignInDetails details = tokens.details;
        final bool userTied = beside['user'] == claims['sub'];
        final bool emailTied = beside['email'] == claims['email'];
        expect(userTied && emailTied, isFalse);
        expect(details.user, userTied ? 'user-1' : isNull);
        expect(details.email, emailTied ? 'person@example.com' : isNull);
        expect(details.authorizationCode, 'auth-code-1');
        expect(tokens.idToken, isNotEmpty);
      });
    });

    test('AppleOAuthTokens is an OAuthTokens with the ID token only', () async {
      final AppleSignInPresenter presenter =
          await AppleSignInPresenter.create();
      final OAuthResult result = await _flow().run(presenter: presenter);
      expect(result, isA<OAuthTokens>());
      final OAuthTokens tokens = result as OAuthTokens;
      expect(tokens.accessToken, isNull);
      expect(tokens.idToken, isNotEmpty);
      expect(switch (result) {
        AppleOAuthTokens(:final details) => details.user,
        _ => 'not apple',
      }, isNotEmpty);
    });
  });

  test('AppleSignInDetails and AppleFullName compare by value', () {
    const AppleFullName name = AppleFullName(givenName: 'A', familyName: 'B');
    const AppleSignInDetails a = AppleSignInDetails(
      user: 'u',
      authorizationCode: 'c',
      email: 'e@example.com',
      fullName: name,
    );
    const AppleSignInDetails b = AppleSignInDetails(
      user: 'u',
      authorizationCode: 'c',
      email: 'e@example.com',
      fullName: AppleFullName(givenName: 'A', familyName: 'B'),
    );
    expect(a, b);
    expect(a.hashCode, b.hashCode);
    expect(
      name.hashCode,
      const AppleFullName(givenName: 'A', familyName: 'B').hashCode,
    );
    expect(a, isNot(const AppleSignInDetails(user: 'u')));
    expect(name, isNot(const AppleFullName(givenName: 'A')));
    expect(a.toString(), isNot(contains('e@example.com')));
  });
}
