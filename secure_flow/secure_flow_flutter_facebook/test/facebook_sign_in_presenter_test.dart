// Unit tests of FacebookSignInPresenter against a fake of the plugin's method channel: the calls go
// through the real MethodChannel, and errors come back as the PlatformExceptions the native sides
// send.

import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:secure_flow/secure_flow.dart';
import 'package:secure_flow_flutter_facebook/secure_flow_flutter_facebook.dart';
import 'package:secure_flow_flutter_facebook/src/facebook_sign_in_presenter.dart'
    show facebookPermissions;

const MethodChannel _channel = MethodChannel('secure_flow_flutter/facebook');

const String _rawNonce = 'raw-nonce-0123456789abcdefghijklmnopqrstuvwxyz';
final String _hashedNonce = sha256.convert(utf8.encode(_rawNonce)).toString();
const String _state = 'state-of-this-run';
const String _accessTokenValue = 'EAAB-access-token-secret';

/// An unsigned JWT with [claims], enough for the presenter's nonce check.
String _jwt(Map<String, Object?> claims) {
  String part(Object value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  return '${part(<String, String>{'alg': 'RS256', 'kid': 'k'})}.${part(claims)}.c2lnbmF0dXJl';
}

/// The native side: its availability answer, the calls it received, and what `signIn` does.
class FakeFacebook {
  FakeFacebook(this.platform);

  /// `ios` or `android`: what availability reports and what `signIn` returns by default.
  String platform;
  bool configured = true;
  Map<String, Object?>? Function()? availabilityOverride;
  final List<MethodCall> calls = <MethodCall>[];

  /// The answer of `signIn`; by default an ID token with the nonce of the call (iOS) or an access
  /// token (Android).
  Future<Object?> Function(Map<Object?, Object?> args)? onSignIn;

  Future<Object?> handle(MethodCall call) async {
    calls.add(call);
    switch (call.method) {
      case 'availability':
        final Map<String, Object?>? Function()? custom = availabilityOverride;
        if (custom != null) {
          return custom();
        }
        return <String, Object?>{
          'platform': platform,
          'configured': configured,
        };
      case 'cancel':
        return null;
      case 'signIn':
        final Map<Object?, Object?> args =
            call.arguments as Map<Object?, Object?>;
        final Future<Object?> Function(Map<Object?, Object?>)? custom =
            onSignIn;
        if (custom != null) {
          return custom(args);
        }
        if (platform == 'android') {
          return <String, Object?>{'accessToken': _accessTokenValue};
        }
        return <String, Object?>{
          'idToken': _jwt(<String, Object?>{
            'iss': 'https://www.facebook.com',
            'aud': '0000000000',
            'sub': 'user-1',
            'nonce': args['nonce'],
          }),
        };
    }
    throw MissingPluginException(call.method);
  }

  List<MethodCall> get cancels => <MethodCall>[
    for (final MethodCall c in calls)
      if (c.method == 'cancel') c,
  ];

  List<MethodCall> get signIns => <MethodCall>[
    for (final MethodCall c in calls)
      if (c.method == 'signIn') c,
  ];
}

OAuthFlow _flow({
  String providerId = FacebookSignInPresenter.providerId,
  List<String> scopes = const <String>['email', 'public_profile'],
  String? rawNonce = _rawNonce,
  String? hashedNonce,
  bool useDefaultHash = true,
}) => OAuthFlow.authorization(
  providerId: providerId,
  authorizationUrl: (String _) =>
      throw UnsupportedError('Facebook Login runs natively.'),
  state: _state,
  scopes: scopes,
  rawNonce: rawNonce,
  hashedNonce: useDefaultHash ? _hashedNonce : hashedNonce,
);

/// Every string an error can show, for the checks that no secret leaks.
String _texts(Object error) => <String>[
  error.toString(),
  if (error is ProviderAppSignInException) error.message,
  if (error is SecureFlowException) error.message,
].join('\n');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeFacebook fake;

  void onPlatform(TargetPlatform platform) {
    debugDefaultTargetPlatformOverride = platform;
    fake.platform = platform == TargetPlatform.android ? 'android' : 'ios';
  }

  setUp(() {
    fake = FakeFacebook('ios');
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
    test('iOS, configured: Limited Login for facebook.com only', () async {
      final FacebookSignInPresenter presenter =
          await FacebookSignInPresenter.create();
      expect(presenter.tokenKind, FacebookTokenKind.idToken);
      expect(presenter.availability, ProviderAppAvailability.available);
      expect(presenter.canSignIn('facebook.com'), isTrue);
      expect(presenter.canSignIn('apple.com'), isFalse);
      expect(presenter.canSignIn('google.com'), isFalse);
      expect(presenter.kind, SecurePresenterKind.providerApp);
    });

    test('iOS, not configured: false', () async {
      fake.configured = false;
      final FacebookSignInPresenter presenter =
          await FacebookSignInPresenter.create();
      expect(presenter.availability, ProviderAppAvailability.notConfigured);
      expect(presenter.canSignIn('facebook.com'), isFalse);
    });

    test(
      'Android: false without acceptAccessTokenOnly, true with it',
      () async {
        onPlatform(TargetPlatform.android);
        final FacebookSignInPresenter strict =
            await FacebookSignInPresenter.create();
        expect(strict.tokenKind, FacebookTokenKind.accessToken);
        expect(strict.canSignIn('facebook.com'), isFalse);

        final FacebookSignInPresenter optedIn =
            await FacebookSignInPresenter.create(acceptAccessTokenOnly: true);
        expect(optedIn.canSignIn('facebook.com'), isTrue);
        expect(optedIn.canSignIn('github.com'), isFalse);
      },
    );

    test('Android, opted in but not configured: false', () async {
      onPlatform(TargetPlatform.android);
      fake.configured = false;
      final FacebookSignInPresenter presenter =
          await FacebookSignInPresenter.create(acceptAccessTokenOnly: true);
      expect(presenter.canSignIn('facebook.com'), isFalse);
    });

    for (final TargetPlatform platform in <TargetPlatform>[
      TargetPlatform.macOS,
      TargetPlatform.windows,
      TargetPlatform.linux,
      TargetPlatform.fuchsia,
    ]) {
      test('${platform.name}: false, the native side is not asked', () async {
        debugDefaultTargetPlatformOverride = platform;
        final FacebookSignInPresenter presenter =
            await FacebookSignInPresenter.create(acceptAccessTokenOnly: true);
        expect(presenter.tokenKind, isNull);
        expect(
          presenter.availability,
          ProviderAppAvailability.unsupportedPlatform,
        );
        expect(presenter.canSignIn('facebook.com'), isFalse);
        expect(fake.calls, isEmpty);
      });
    }

    test('an answer for another platform: false', () async {
      fake.platform = 'android';
      final FacebookSignInPresenter presenter =
          await FacebookSignInPresenter.create(acceptAccessTokenOnly: true);
      expect(presenter.availability, ProviderAppAvailability.pluginMissing);
      expect(presenter.canSignIn('facebook.com'), isFalse);
    });

    test(
      'no answer, a configured that is not true, a native error: false',
      () async {
        for (final Map<String, Object?>? Function() answer
            in <Map<String, Object?>? Function()>[
              () => null,
              () => <String, Object?>{'platform': 'ios', 'configured': 'yes'},
              () => <String, Object?>{'platform': 'ios'},
              () => throw PlatformException(code: 'boom'),
            ]) {
          fake.availabilityOverride = answer;
          final FacebookSignInPresenter presenter =
              await FacebookSignInPresenter.create();
          expect(presenter.canSignIn('facebook.com'), isFalse);
        }
      },
    );

    test('no native side (MissingPluginException): false', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, null);
      final FacebookSignInPresenter presenter =
          await FacebookSignInPresenter.create();
      expect(presenter.availability, ProviderAppAvailability.pluginMissing);
      expect(presenter.canSignIn('facebook.com'), isFalse);
    });

    test('toString holds the options only', () async {
      final FacebookSignInPresenter presenter =
          await FacebookSignInPresenter.create();
      expect(
        presenter.toString(),
        'FacebookSignInPresenter(availability: available, tokenKind: idToken, '
        'acceptAccessTokenOnly: false)',
      );
    });
  });

  group('iOS, Limited Login', () {
    test(
      'sends the hashed nonce and the permissions, returns the ID token',
      () async {
        final FacebookSignInPresenter presenter =
            await FacebookSignInPresenter.create();
        final OAuthResult result = await _flow(
          scopes: const <String>['openid', 'email', 'public_profile', 'email'],
        ).run(presenter: presenter);

        expect(fake.signIns, hasLength(1));
        final Map<Object?, Object?> args =
            fake.signIns.single.arguments as Map<Object?, Object?>;
        expect(args['nonce'], _hashedNonce);
        expect(args['permissions'], <String>['email', 'public_profile']);
        expect(
          args.keys,
          unorderedEquals(<String>['nonce', 'permissions', 'generation']),
        );
        expect(args['generation'], isA<int>());
        expect(args.values.toString(), isNot(contains(_rawNonce)));

        expect(result, isA<OAuthTokens>());
        final OAuthTokens tokens = result as OAuthTokens;
        expect(tokens.accessToken, isNull);
        final String payload = tokens.idToken!.split('.')[1];
        final Object? claims = jsonDecode(
          utf8.decode(base64Url.decode(base64Url.normalize(payload))),
        );
        expect((claims! as Map<String, Object?>)['nonce'], _hashedNonce);
      },
    );

    test(
      'a token whose nonce is not the hashed nonce: nonceMismatch',
      () async {
        for (final Object? nonce in <Object?>[_rawNonce, null, 'ef' * 32, 42]) {
          fake.onSignIn = (Map<Object?, Object?> _) async => <String, Object?>{
            'idToken': _jwt(<String, Object?>{'sub': 'u', 'nonce': ?nonce}),
          };
          final FacebookSignInPresenter presenter =
              await FacebookSignInPresenter.create();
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
        }
      },
    );

    test(
      'no hashed nonce, or a raw one in its place: invalidRequest before the native side',
      () async {
        final FacebookSignInPresenter presenter =
            await FacebookSignInPresenter.create();
        for (final String? hashed in <String?>[
          null,
          _rawNonce,
          'AB' * 32,
          'ab' * 31,
          '${'ab' * 32}\n',
          'ab' * 32, // well formed, but not the SHA-256 of the raw nonce
        ]) {
          await expectLater(
            _flow(
              useDefaultHash: false,
              hashedNonce: hashed,
            ).run(presenter: presenter),
            throwsA(
              isA<ProviderAppSignInException>().having(
                (ProviderAppSignInException e) => e.reason,
                'reason',
                ProviderAppFailureReason.invalidRequest,
              ),
            ),
          );
        }
        expect(fake.signIns, isEmpty);
      },
    );

    test('an answer without a usable ID token: invalidResponse', () async {
      for (final Object? answer in <Object?>[
        null,
        <String, Object?>{},
        <String, Object?>{'idToken': ''},
        <String, Object?>{'idToken': 42},
        <String, Object?>{'idToken': 'not-a-jwt'},
        <String, Object?>{'idToken': 'a.%%%.c'},
        <String, Object?>{'accessToken': _accessTokenValue},
      ]) {
        fake.onSignIn = (Map<Object?, Object?> _) async => answer;
        final FacebookSignInPresenter presenter =
            await FacebookSignInPresenter.create();
        await expectLater(
          _flow().run(presenter: presenter),
          throwsA(
            isA<ProviderAppSignInException>().having(
              (ProviderAppSignInException e) => e.reason,
              'reason',
              ProviderAppFailureReason.invalidResponse,
            ),
          ),
        );
      }
    });
  });

  group('Android, classic login', () {
    test(
      'with acceptAccessTokenOnly: sends the permissions, no nonce, returns the access token',
      () async {
        onPlatform(TargetPlatform.android);
        final FacebookSignInPresenter presenter =
            await FacebookSignInPresenter.create(acceptAccessTokenOnly: true);
        final OAuthResult result = await _flow().run(presenter: presenter);

        final Map<Object?, Object?> args =
            fake.signIns.single.arguments as Map<Object?, Object?>;
        expect(
          args.keys,
          unorderedEquals(<String>['permissions', 'generation']),
        );
        expect(args['permissions'], <String>['email', 'public_profile']);

        final OAuthTokens tokens = result as OAuthTokens;
        expect(tokens.accessToken, _accessTokenValue);
        expect(tokens.idToken, isNull);
      },
    );

    test('does not need a nonce', () async {
      onPlatform(TargetPlatform.android);
      final FacebookSignInPresenter presenter =
          await FacebookSignInPresenter.create(acceptAccessTokenOnly: true);
      final OAuthResult result = await _flow(
        rawNonce: null,
        useDefaultHash: false,
      ).run(presenter: presenter);
      expect((result as OAuthTokens).accessToken, _accessTokenValue);
    });

    test(
      'without acceptAccessTokenOnly: refused, nothing shown, no fallback',
      () async {
        onPlatform(TargetPlatform.android);
        final FacebookSignInPresenter presenter =
            await FacebookSignInPresenter.create();
        await expectLater(
          _flow().run(presenter: presenter),
          throwsA(isA<SecureFlowRefused>()),
        );
        await expectLater(
          presenter.signIn(
            OAuthAppRequest(
              providerId: 'facebook.com',
              scopes: const <String>['email'],
              state: _state,
              rawNonce: _rawNonce,
              hashedNonce: _hashedNonce,
            ),
          ),
          throwsA(
            isA<SecureFlowRefused>().having(
              (SecureFlowRefused e) => e.message,
              'message',
              contains('acceptAccessTokenOnly'),
            ),
          ),
        );
        expect(fake.signIns, isEmpty);
      },
    );

    test('an answer without an access token: invalidResponse', () async {
      onPlatform(TargetPlatform.android);
      for (final Object? answer in <Object?>[
        null,
        <String, Object?>{'accessToken': ''},
        <String, Object?>{
          'idToken': _jwt(<String, Object?>{'nonce': 'x'}),
        },
      ]) {
        fake.onSignIn = (Map<Object?, Object?> _) async => answer;
        final FacebookSignInPresenter presenter =
            await FacebookSignInPresenter.create(acceptAccessTokenOnly: true);
        await expectLater(
          _flow().run(presenter: presenter),
          throwsA(
            isA<ProviderAppSignInException>().having(
              (ProviderAppSignInException e) => e.reason,
              'reason',
              ProviderAppFailureReason.invalidResponse,
            ),
          ),
        );
      }
    });
  });

  group('refusals', () {
    test(
      'another provider: SecureFlowRefused from the flow and from signIn',
      () async {
        final FacebookSignInPresenter presenter =
            await FacebookSignInPresenter.create();
        await expectLater(
          _flow(providerId: 'apple.com').run(presenter: presenter),
          throwsA(isA<SecureFlowRefused>()),
        );
        await expectLater(
          presenter.signIn(
            OAuthAppRequest(
              providerId: 'apple.com',
              scopes: const <String>[],
              state: _state,
              hashedNonce: _hashedNonce,
            ),
          ),
          throwsA(isA<SecureFlowRefused>()),
        );
        expect(fake.signIns, isEmpty);
      },
    );

    test('not configured, or no native side: SecureFlowRefused', () async {
      fake.configured = false;
      final FacebookSignInPresenter notConfigured =
          await FacebookSignInPresenter.create();
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final FacebookSignInPresenter elsewhere =
          await FacebookSignInPresenter.create();
      for (final FacebookSignInPresenter presenter in <FacebookSignInPresenter>[
        notConfigured,
        elsewhere,
      ]) {
        await expectLater(
          presenter.signIn(
            OAuthAppRequest(
              providerId: 'facebook.com',
              scopes: const <String>[],
              state: _state,
              hashedNonce: _hashedNonce,
            ),
          ),
          throwsA(isA<SecureFlowRefused>()),
        );
      }
      expect(fake.signIns, isEmpty);
    });

    test(
      'a scope that is not a permission: invalidRequest before the native side',
      () async {
        final FacebookSignInPresenter presenter =
            await FacebookSignInPresenter.create();
        for (final String scope in <String>[
          'email,public_profile',
          'email public_profile',
          '',
          'Email',
          'https://www.facebook.com/x',
        ]) {
          await expectLater(
            _flow(scopes: <String>[scope]).run(presenter: presenter),
            throwsA(
              isA<ProviderAppSignInException>().having(
                (ProviderAppSignInException e) => e.reason,
                'reason',
                ProviderAppFailureReason.invalidRequest,
              ),
            ),
          );
        }
        expect(fake.signIns, isEmpty);
      },
    );
  });

  group('errors', () {
    Future<Object> failWith(
      PlatformException error, {
      TargetPlatform platform = TargetPlatform.iOS,
    }) async {
      onPlatform(platform);
      fake.onSignIn = (Map<Object?, Object?> _) async => throw error;
      final FacebookSignInPresenter presenter =
          await FacebookSignInPresenter.create(acceptAccessTokenOnly: true);
      try {
        await _flow().run(presenter: presenter);
      } on Object catch (e) {
        return e;
      }
      fail('The sign-in did not fail.');
    }

    for (final TargetPlatform platform in <TargetPlatform>[
      TargetPlatform.iOS,
      TargetPlatform.android,
    ]) {
      test('${platform.name}: a cancel is a SecureFlowCancelled', () async {
        final Object error = await failWith(
          PlatformException(
            code: 'canceled',
            message: 'Facebook Login failed.',
          ),
          platform: platform,
        );
        expect(error, isA<SecureFlowCancelled>());
      });
    }

    test(
      'unavailable (the SDK is not configured) is a SecureFlowRefused',
      () async {
        expect(
          await failWith(PlatformException(code: 'unavailable')),
          isA<SecureFlowRefused>(),
        );
      },
    );

    test(
      'each code maps to its reason, with the native code where sent',
      () async {
        final Map<String, ProviderAppFailureReason> reasons =
            <String, ProviderAppFailureReason>{
              'busy': ProviderAppFailureReason.busy,
              'noWindow': ProviderAppFailureReason.noWindow,
              'invalidRequest': ProviderAppFailureReason.invalidRequest,
              'invalidResponse': ProviderAppFailureReason.invalidResponse,
              'failed': ProviderAppFailureReason.failed,
              'somethingNew': ProviderAppFailureReason.unknown,
            };
        for (final MapEntry<String, ProviderAppFailureReason> entry
            in reasons.entries) {
          final Object error = await failWith(
            PlatformException(
              code: entry.key,
              message: 'Facebook Login failed.',
              details: <String, Object?>{'nativeCode': 308},
            ),
          );
          expect(
            error,
            isA<ProviderAppSignInException>()
                .having(
                  (ProviderAppSignInException e) => e.reason,
                  'reason',
                  entry.value,
                )
                .having(
                  (ProviderAppSignInException e) => e.providerId,
                  'providerId',
                  'facebook.com',
                ),
            reason: entry.key,
          );
        }
        final Object failed = await failWith(
          PlatformException(
            code: 'failed',
            details: <String, Object?>{'nativeCode': 308},
          ),
        );
        expect((failed as ProviderAppSignInException).nativeCode, 308);
      },
    );

    test('no token, nonce or native text in any error', () async {
      final String idToken = _jwt(<String, Object?>{'nonce': _hashedNonce});
      final List<String> secrets = <String>[
        _rawNonce,
        _hashedNonce,
        _accessTokenValue,
        idToken,
        'native secret text',
      ];
      final List<Object> errors = <Object>[
        for (final String code in <String>[
          'canceled',
          'unavailable',
          'busy',
          'noWindow',
          'invalidRequest',
          'invalidResponse',
          'failed',
          'unknown',
        ])
          await failWith(
            PlatformException(
              code: code,
              message: 'native secret text $_accessTokenValue',
              details: <String, Object?>{
                'nativeCode': 1,
                'token': idToken,
                'nonce': _hashedNonce,
              },
            ),
          ),
      ];
      // A nonce mismatch, whose token carries the raw nonce.
      fake.onSignIn = (Map<Object?, Object?> _) async => <String, Object?>{
        'idToken': _jwt(<String, Object?>{'nonce': _rawNonce}),
      };
      onPlatform(TargetPlatform.iOS);
      try {
        await _flow().run(presenter: await FacebookSignInPresenter.create());
      } on ProviderAppSignInException catch (e) {
        errors.add(e);
      }
      expect(errors, hasLength(9));
      for (final Object error in errors) {
        for (final String secret in secrets) {
          expect(_texts(error), isNot(contains(secret)), reason: '$error');
        }
      }
    });

    test('no native side at sign-in: missingPlugin', () async {
      final FacebookSignInPresenter presenter =
          await FacebookSignInPresenter.create();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, null);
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
  });

  group('busy', () {
    test(
      'a second sign-in while one is on screen fails with busy; the presenter is free after',
      () async {
        final Completer<Object?> pending = Completer<Object?>();
        fake.onSignIn = (Map<Object?, Object?> _) => pending.future;
        final FacebookSignInPresenter presenter =
            await FacebookSignInPresenter.create();
        final OAuthAppRequest request = OAuthAppRequest(
          providerId: 'facebook.com',
          scopes: const <String>['email'],
          state: _state,
          rawNonce: _rawNonce,
          hashedNonce: _hashedNonce,
        );
        final Future<OAuthResult> first = presenter.signIn(request);
        await expectLater(
          presenter.signIn(request),
          throwsA(
            isA<ProviderAppSignInException>().having(
              (ProviderAppSignInException e) => e.reason,
              'reason',
              ProviderAppFailureReason.busy,
            ),
          ),
        );
        pending.complete(<String, Object?>{
          'idToken': _jwt(<String, Object?>{'nonce': _hashedNonce}),
        });
        expect(await first, isA<OAuthTokens>());

        fake.onSignIn = null;
        expect(await presenter.signIn(request), isA<OAuthTokens>());
        expect(fake.signIns, hasLength(2));
      },
    );

    for (final TargetPlatform platform in <TargetPlatform>[
      TargetPlatform.iOS,
      TargetPlatform.android,
    ]) {
      test(
        '${platform.name}: a run that times out cancels its native sign-in and frees the presenter',
        () async {
          onPlatform(platform);
          final Completer<Object?> pending = Completer<Object?>();
          fake.onSignIn = (Map<Object?, Object?> _) => pending.future;
          final FacebookSignInPresenter presenter =
              await FacebookSignInPresenter.create(acceptAccessTokenOnly: true);
          await expectLater(
            _flow().run(
              presenter: presenter,
              timeout: const Duration(milliseconds: 10),
            ),
            throwsA(isA<SecureFlowTimeout>()),
          );
          await pumpEventQueue();
          final int generation =
              (fake.signIns.single.arguments
                      as Map<Object?, Object?>)['generation']!
                  as int;
          expect(fake.cancels, hasLength(1));
          expect(
            (fake.cancels.single.arguments
                as Map<Object?, Object?>)['generation'],
            generation,
          );

          // Free at once, without waiting for the native answer of the abandoned sign-in.
          fake.onSignIn = null;
          expect(await _flow().run(presenter: presenter), isA<OAuthTokens>());
          final int next =
              (fake.signIns.last.arguments
                      as Map<Object?, Object?>)['generation']!
                  as int;
          expect(next, greaterThan(generation));

          // The late answer of the abandoned sign-in changes nothing.
          pending.completeError(PlatformException(code: 'canceled'));
          await pumpEventQueue();
          expect(await _flow().run(presenter: presenter), isA<OAuthTokens>());
        },
      );
    }

    test('two presenters have their own guard and generations; the native side '
        'keeps the one slot', () async {
      // A native side like the real one: one request per engine, busy while it lives.
      Completer<Object?>? active;
      fake.onSignIn = (Map<Object?, Object?> _) {
        if (active != null) {
          throw PlatformException(code: 'busy');
        }
        return (active = Completer<Object?>()).future;
      };
      final FacebookSignInPresenter first =
          await FacebookSignInPresenter.create();
      final FacebookSignInPresenter second =
          await FacebookSignInPresenter.create();
      final Future<OAuthResult> running = _flow().run(presenter: first);
      await pumpEventQueue();
      // Not the guard of `second` (it is idle): the native side says busy.
      await expectLater(
        _flow().run(presenter: second),
        throwsA(
          isA<ProviderAppSignInException>().having(
            (ProviderAppSignInException e) => e.reason,
            'reason',
            ProviderAppFailureReason.busy,
          ),
        ),
      );
      active!.complete(<String, Object?>{
        'idToken': _jwt(<String, Object?>{'nonce': _hashedNonce}),
      });
      await running;
      active = null;
      fake.onSignIn = null;
      await _flow().run(presenter: second);
      final List<int> generations = <int>[
        for (final MethodCall call in fake.signIns)
          (call.arguments as Map<Object?, Object?>)['generation']! as int,
      ];
      expect(generations, hasLength(3));
      expect(generations.toSet(), hasLength(3));

      // A cancel of one presenter names that presenter's generation only.
      final Completer<Object?> third = Completer<Object?>();
      fake.onSignIn = (Map<Object?, Object?> _) => third.future;
      final Future<OAuthResult> cancelled = _flow().run(presenter: second);
      await pumpEventQueue();
      await first.cancelPending();
      expect(fake.cancels, isEmpty);
      await second.cancelPending();
      third.completeError(PlatformException(code: 'appCanceled'));
      await expectLater(cancelled, throwsA(isA<SecureFlowCancelled>()));
      expect(
        (fake.cancels.single.arguments as Map<Object?, Object?>)['generation'],
        (fake.signIns.last.arguments as Map<Object?, Object?>)['generation'],
      );
    });

    test('after a hot restart, the answer of a request left alive natively never '
        'completes or cancels a new one', () async {
      // One request per engine, kept across a hot restart; a cancel only for its generation.
      final Map<int, Completer<Object?>> open = <int, Completer<Object?>>{};
      int? active;
      fake.onSignIn = (Map<Object?, Object?> args) {
        if (active != null) {
          throw PlatformException(code: 'busy');
        }
        final int generation = args['generation']! as int;
        active = generation;
        return (open[generation] = Completer<Object?>()).future;
      };
      final FacebookSignInPresenter before =
          await FacebookSignInPresenter.create();
      unawaited(
        _flow()
            .run(presenter: before)
            .then<void>((_) {}, onError: (Object _) {}),
      );
      await pumpEventQueue();
      final int old = open.keys.single;

      // Hot restart: a new presenter with a new channel object and its own counter.
      final FacebookSignInPresenter after =
          await FacebookSignInPresenter.create();
      await expectLater(
        _flow().run(presenter: after),
        throwsA(isA<ProviderAppSignInException>()),
      );
      expect(
        (fake.signIns.last.arguments as Map<Object?, Object?>)['generation'],
        isNot(old),
      );
      await after.cancelPending();
      expect(fake.cancels, isEmpty); // the old request is not touched

      // The old request answers: its answer goes to the old call only.
      open[old]!.complete(<String, Object?>{
        'idToken': _jwt(<String, Object?>{'nonce': _hashedNonce}),
      });
      active = null;
      fake.onSignIn = null;
      final OAuthTokens tokens =
          await _flow().run(presenter: after) as OAuthTokens;
      expect(tokens.idToken, isNotNull);
      expect(
        (fake.signIns.last.arguments as Map<Object?, Object?>)['generation'],
        isNot(old),
      );
    });

    test(
      "a person's cancel and the app's cancel give the same neutral message",
      () async {
        Future<String> cancelledMessage(Future<OAuthResult> run) async {
          try {
            await run;
          } on SecureFlowCancelled catch (e) {
            return e.message;
          }
          fail('The sign-in was not cancelled.');
        }

        // The person closes Facebook's screen: the native side answers `canceled`.
        fake.onSignIn = (Map<Object?, Object?> _) async =>
            throw PlatformException(code: 'canceled');
        final FacebookSignInPresenter presenter =
            await FacebookSignInPresenter.create();
        final String byPerson = await cancelledMessage(
          _flow().run(presenter: presenter),
        );

        // The app cancels with cancelPending: the native side answers that sign-in `appCanceled`.
        final Completer<Object?> pending = Completer<Object?>();
        fake.onSignIn = (Map<Object?, Object?> _) => pending.future;
        final Future<OAuthResult> running = _flow().run(presenter: presenter);
        await pumpEventQueue();
        await presenter.cancelPending();
        pending.completeError(PlatformException(code: 'appCanceled'));
        final String byApp = await cancelledMessage(running);

        expect(byPerson, 'Facebook Login was cancelled.');
        expect(byApp, byPerson);
        for (final String word in <String>['person', 'user', 'you', 'app']) {
          expect(byPerson.toLowerCase(), isNot(contains(word)));
        }
      },
    );

    test('cancelPending cancels the pending sign-in only', () async {
      final Completer<Object?> pending = Completer<Object?>();
      fake.onSignIn = (Map<Object?, Object?> _) => pending.future;
      final FacebookSignInPresenter presenter =
          await FacebookSignInPresenter.create();
      await presenter.cancelPending(); // nothing pending: no call
      expect(fake.cancels, isEmpty);

      final Future<OAuthResult> first = _flow().run(presenter: presenter);
      await pumpEventQueue();
      await presenter.cancelPending();
      expect(fake.cancels, hasLength(1));
      // The native side answers a sign-in the app cancelled with `appCanceled`.
      pending.completeError(PlatformException(code: 'appCanceled'));
      await expectLater(first, throwsA(isA<SecureFlowCancelled>()));

      fake.onSignIn = null;
      expect(await _flow().run(presenter: presenter), isA<OAuthTokens>());
      await presenter.cancelPending(); // answered already: no call
      expect(fake.cancels, hasLength(1));
    });

    test('an answer that came before the cancel is kept', () async {
      final FacebookSignInPresenter presenter =
          await FacebookSignInPresenter.create();
      final Future<OAuthResult> result = _flow().run(presenter: presenter);
      final OAuthResult tokens = await result;
      await presenter.cancelPending();
      expect(tokens, isA<OAuthTokens>());
      expect(fake.cancels, isEmpty);
    });
  });

  group('facebookPermissions', () {
    test('drops openid, keeps order, removes duplicates', () {
      expect(facebookPermissions(const <String>[]), isEmpty);
      expect(facebookPermissions(const <String>['openid']), isEmpty);
      expect(
        facebookPermissions(const <String>[
          'public_profile',
          'openid',
          'email',
          'public_profile',
          'user_birthday',
        ]),
        <String>['public_profile', 'email', 'user_birthday'],
      );
    });

    test('rejects what is not lowercase letters and underscores', () {
      for (final String scope in <String>['a b', 'a,b', 'A', '1', 'é', '']) {
        expect(
          () => facebookPermissions(<String>[scope]),
          throwsA(isA<ProviderAppSignInException>()),
          reason: scope,
        );
      }
    });
  });
}
