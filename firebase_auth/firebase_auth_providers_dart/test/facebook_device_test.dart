// FirebaseUserAuth.signInWithFacebookDevice against a fake Graph API and the fake Identity Toolkit:
// the signInWithIdp request it makes with the access token, how the errors of the device flow
// become FirebaseAuthExceptions, and that no token material reaches an error.

@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:mirrors';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:test/test.dart';

import 'harness.dart';

const String _clientAccessToken = '1234567890|c11e47t0ken0000abcd';
const String _deviceCode = 'DEVICE-code-0f-the-p0ll';
const String _accessToken = 'EAAB-user-access-token-xyz';

DeviceHttpResponse _json(int status, Object body) => DeviceHttpResponse(
  statusCode: status,
  body: Stream<List<int>>.value(utf8.encode(jsonEncode(body))),
);

DeviceHttpResponse _subcode(int subcode) => _json(400, <String, Object?>{
  'error': <String, Object?>{'code': 31, 'error_subcode': subcode},
});

/// A Graph API whose `device/login_status` answers with [status] (by poll number).
DeviceHttpPost _graph(
  FutureOr<DeviceHttpResponse> Function(int poll) status, {
  List<Uri>? sent,
}) {
  int polls = 0;
  return (Uri url, Map<String, String> form, Future<void> abort) async {
    sent?.add(url);
    if (url.path.endsWith('/device/login')) {
      return _json(200, <String, Object?>{
        'code': _deviceCode,
        'user_code': 'A1NWZ9',
        'verification_uri': 'https://www.facebook.com/device',
        'expires_in': 420,
        'interval': 5,
      });
    }
    return status(polls++);
  };
}

DeviceHttpResponse _granted(int _) =>
    _json(200, <String, Object?>{'access_token': _accessToken});

final DeviceCodeCallbackPresenter _presenter = DeviceCodeCallbackPresenter(
  (DeviceCode _) {},
);

void main() {
  late FakeBackend backend;
  late FirebaseUserAuth auth;

  setUp(() {
    backend = FakeBackend();
    auth = backend.create();
    backend.on('accounts:signInWithIdp', (Map<String, Object?> body) {
      backend.accounts['fb-user'] = <String, Object?>{
        'providerUserInfo': <Object?>[
          <String, Object?>{'providerId': 'facebook.com', 'rawId': 'raw'},
        ],
      };
      return jsonResponse(<String, Object?>{
        'providerId': 'facebook.com',
        'isNewUser': true,
        'oauthAccessToken': _accessToken,
        ...backend.tokensFor('fb-user', provider: 'facebook.com'),
      });
    });
  });

  tearDown(() => auth.dispose());

  /// Runs [body] in fake time and returns its result or error after [elapse].
  Object? run(
    Future<Object?> Function() body, {
    Duration elapse = const Duration(minutes: 1),
    void Function(FakeAsync async)? during,
  }) {
    Object? outcome;
    fakeAsync((FakeAsync async) {
      body().then<void>(
        (Object? value) => outcome = value,
        onError: (Object error) => outcome = error,
      );
      during?.call(async);
      async.elapse(elapse);
    });
    return outcome;
  }

  test('signs in with signInWithIdp and the access token, after the flow', () {
    final Object? result = run(
      () => auth.signInWithFacebookDevice(
        FacebookDeviceFlow(
          clientAccessToken: _clientAccessToken,
          post: _graph(
            (int poll) => poll < 2 ? _subcode(1349174) : _granted(poll),
          ),
        ),
        presenter: _presenter,
      ),
    );
    expect(result, isA<UserCredential>());
    final UserCredential credential = result! as UserCredential;
    expect(credential.uid, 'fb-user');
    expect(credential.additionalUserInfo?.providerId, 'facebook.com');
    final Map<String, Object?> body = backend
        .bodiesOf('accounts:signInWithIdp')
        .single;
    expect(body['requestUri'], 'http://localhost');
    expect(Uri.splitQueryString(body['postBody']! as String), <String, String>{
      'access_token': _accessToken,
      'providerId': 'facebook.com',
    });
    expect(auth.currentUser?.uid, 'fb-user');
  });

  group('errors', () {
    Object? failWith(
      FutureOr<DeviceHttpResponse> Function(int poll) status, {
      SecurePresenter? presenter,
      SecureEnvironment? environment,
      Duration timeout = const Duration(minutes: 10),
    }) => run(
      () => auth.signInWithFacebookDevice(
        FacebookDeviceFlow(
          clientAccessToken: _clientAccessToken,
          post: _graph(status),
        ),
        presenter: presenter ?? (environment == null ? _presenter : null),
        environment: environment,
        timeout: timeout,
      ),
      elapse: const Duration(minutes: 15),
    );

    TypeMatcher<FirebaseAuthException> authError(String code) =>
        isA<FirebaseAuthException>()
            .having((FirebaseAuthException e) => e.code, 'code', code)
            .having(
              (FirebaseAuthException e) => '$e ${e.message}',
              'text',
              allOf(
                isNot(contains(_accessToken)),
                isNot(contains(_deviceCode)),
                isNot(contains(_clientAccessToken.split('|').last)),
              ),
            );

    test('an expired code: timeout', () {
      expect(failWith((int _) => _subcode(1349152)), authError('timeout'));
    });

    test('the wait outlasts the timeout: timeout', () {
      expect(
        failWith(
          (int _) => _subcode(1349174),
          timeout: const Duration(seconds: 12),
        ),
        authError('timeout'),
      );
    });

    test('the app cancels: user-cancelled, and polling stops', () {
      final List<Uri> sent = <Uri>[];
      // Made inside the fake zone: a future of another zone completes outside fake time.
      late final Completer<void> cancel;
      final Object? outcome = run(
        () {
          cancel = Completer<void>();
          return auth.signInWithFacebookDevice(
            FacebookDeviceFlow(
              clientAccessToken: _clientAccessToken,
              post: _graph((int _) => _subcode(1349174), sent: sent),
            ),
            presenter: _presenter,
            cancel: cancel.future,
          );
        },
        elapse: const Duration(minutes: 15),
        during: (FakeAsync async) {
          async.elapse(const Duration(seconds: 11));
          cancel.complete();
        },
      );
      expect(outcome, authError('user-cancelled'));
      expect(sent, hasLength(3)); // device/login and two polls
      expect(backend.bodiesOf('accounts:signInWithIdp'), isEmpty);
    });

    test(
      'Login from Devices is off (code 3): invalid-oauth-response naming it',
      () {
        expect(
          failWith(
            (int _) => _json(400, <String, Object?>{
              'error': <String, Object?>{
                'message': 'Invalid API method',
                'code': 3,
              },
            }),
          ),
          authError('invalid-oauth-response')
              .having(
                (FirebaseAuthException e) => e.message,
                'message',
                contains('Login from Devices'),
              )
              .having(
                (FirebaseAuthException e) =>
                    (e.cause as FacebookDeviceFailure?)?.reason,
                'reason',
                FacebookDeviceFailureReason.deviceLoginDisabled,
              ),
        );
      },
    );

    test('Facebook cannot be reached: network-request-failed', () {
      expect(
        failWith((int _) => throw Exception('reset $_deviceCode')),
        authError('network-request-failed'),
      );
    });

    test(
      'Facebook refuses: invalid-oauth-response with the failure as cause',
      () {
        expect(
          failWith((int _) => _subcode(77)),
          authError('invalid-oauth-response').having(
            (FirebaseAuthException e) => e.cause,
            'cause',
            isA<FacebookDeviceFailure>().having(
              (FacebookDeviceFailure f) => f.errorSubcode,
              'subcode',
              77,
            ),
          ),
        );
      },
    );

    test(
      'no presenter and no terminal: operation-not-supported-in-this-environment',
      () {
        expect(
          failWith(
            _granted,
            environment: const SecureEnvironment(operatingSystem: 'macos'),
          ),
          authError('operation-not-supported-in-this-environment'),
        );
      },
    );

    test('a presenter that cannot show a code: argument-error', () {
      expect(
        failWith(_granted, presenter: CallbackPresenter((Uri _) {})),
        authError('argument-error'),
      );
    });
  });

  test(
    'without a timeout, the code\'s expiry at 420 s ends the sign-in with timeout',
    () {
      Object? outcome;
      fakeAsync((FakeAsync async) {
        auth
            .signInWithFacebookDevice(
              FacebookDeviceFlow(
                clientAccessToken: _clientAccessToken,
                post: _graph((int _) => _subcode(1349174)),
              ),
              presenter: _presenter,
            )
            .then<void>(
              (UserCredential value) => outcome = value,
              onError: (Object error) => outcome = error,
            );
        async.elapse(const Duration(seconds: 419));
        expect(outcome, isNull);
        async.elapse(const Duration(seconds: 1));
      });
      expect(
        outcome,
        isA<FirebaseAuthException>().having(
          (FirebaseAuthException e) => e.code,
          'code',
          'timeout',
        ),
      );
      expect(
        facebookDeviceDefaultTimeout,
        greaterThan(const Duration(seconds: 420)),
      );
    },
  );

  test('signInWithFacebookDevice takes no secret', () {
    final ClassMirror type = reflectClass(FirebaseUserAuth);
    final MethodMirror method =
        type.declarations[#signInWithFacebookDevice]! as MethodMirror;
    final List<String> names = <String>[
      for (final ParameterMirror p in method.parameters)
        MirrorSystem.getName(p.simpleName),
    ];
    expect(names, contains('flow'));
    expect(
      names.where((String n) => n.toLowerCase().contains('secret')),
      isEmpty,
    );
  });
}
