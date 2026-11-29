import 'dart:async';
import 'dart:convert';

import 'package:secure_flow/src/device_code.dart';
import 'package:secure_flow/src/device_http_stub.dart'
    if (dart.library.io) 'package:secure_flow/src/device_http_io.dart'
    as platform;
import 'package:secure_flow/src/environment.dart';
import 'package:secure_flow/src/errors.dart';
import 'package:secure_flow/src/flow.dart';
import 'package:secure_flow/src/presenter.dart';

/// The Graph API version of the device endpoints of [FacebookDeviceFlow]:
/// `https://graph.facebook.com/<version>/device/login` and `.../device/login_status`.
///
/// Pinned, so that a new Graph version never changes what a released app sends. `v25.0` is
/// supported until 2028-07-29 (the newest version on 2026-11-04 was `v27.0`). Meta keeps a version
/// for about two years and answers a call to a retired one with the oldest version still
/// available.
///
/// To move it forward: read the Graph API changelog for changes to `device/login` and
/// `device/login_status`, change this constant, run the unit tests and the `facebook-device` check
/// of `tool/verify_production_secure_flow`, and note the change in the CHANGELOG. It moves only
/// with a release of this package.
const String facebookGraphApiVersion = 'v25.0';

/// The shortest wait between two polls of [FacebookDeviceFlow]: five seconds, Facebook's minimum
/// ("Space your requests with a minimum interval of 5 seconds") and the default of the OAuth device
/// authorization grant.
const Duration facebookMinimumPollInterval = Duration(seconds: 5);

/// How much longer [FacebookDeviceFlow] waits after each `slow_down`: five seconds, for that poll
/// and every later one.
// RFC 8628, section 3.5.
const Duration facebookSlowDownStep = Duration(seconds: 5);

/// How long [FacebookDeviceFlow.run] waits when no timeout is given: ten minutes, longer than the
/// lifetime of Facebook's code (420 seconds), so that the code's expiry ends the run first.
const Duration facebookDeviceDefaultTimeout = Duration(minutes: 10);

/// The longest polling interval [FacebookDeviceFlow] accepts from Facebook: 60 seconds. A larger
/// one is refused as an unusable answer ([FacebookDeviceFailureReason.response]).
const Duration facebookMaximumPollInterval = Duration(seconds: 60);

/// The longest code lifetime [FacebookDeviceFlow] accepts from Facebook: one hour. A longer one is
/// refused as an unusable answer ([FacebookDeviceFailureReason.response]).
const Duration facebookMaximumCodeLifetime = Duration(hours: 1);

/// How long one request of [FacebookDeviceFlow] may take: 30 seconds.
const Duration facebookDeviceRequestTimeout = Duration(seconds: 30);

/// The largest answer [FacebookDeviceFlow] reads: 64 KiB. A larger body fails with
/// [FacebookDeviceFailureReason.response].
const int maxFacebookDeviceResponseBytes = 64 * 1024;

/// The response of a [DeviceHttpPost].
final class DeviceHttpResponse {
  /// A response with [statusCode] and [body].
  const DeviceHttpResponse({required this.statusCode, required this.body});

  /// The HTTP status.
  final int statusCode;

  /// The body, as a single-subscription stream that is listened to once and does not replay. At most
  /// [maxFacebookDeviceResponseBytes] of it are read; the subscription is cancelled after that.
  final Stream<List<int>> body;
}

/// The HTTP layer of [FacebookDeviceFlow]: one POST of [form] (as
/// `application/x-www-form-urlencoded`) to [url], without following redirects. [abort] completes
/// when the request is over (done, failed, timed out, or the run ended): close the connection
/// then. The default uses `dart:io`'s `HttpClient`; on the web there is no default, pass one.
///
/// [form] carries the client access token (and, when polling, the device code): never log it.
typedef DeviceHttpPost =
    Future<DeviceHttpResponse> Function(
      Uri url,
      Map<String, String> form,
      Future<void> abort,
    );

/// Why a [FacebookDeviceFailure] happened.
enum FacebookDeviceFailureReason {
  /// The request failed: no connection, TLS, a reset, a body that broke off, or no answer within
  /// [facebookDeviceRequestTimeout]. An [Error] of the HTTP layer (the [UnsupportedError] of the
  /// web without a `post`) is rethrown as it is.
  network,

  /// Facebook answered with an HTTP error status and no error object of its own.
  status,

  /// The answer is not a JSON object, is larger than [maxFacebookDeviceResponseBytes], or lacks a
  /// field the flow needs (a code, an access token, a verification URL that is an `https` page of
  /// `facebook.com`).
  response,

  /// Facebook answered "Invalid API method" (error code 3): Login from Devices is off. Turn on
  /// Facebook Login, Settings, Login from Devices in the Meta app dashboard.
  deviceLoginDisabled,

  /// Facebook refused the request with another error: a wrong app id or client token, a scope
  /// the app may not ask for, ... ([FacebookDeviceFailure.errorCode] and
  /// [FacebookDeviceFailure.errorSubcode] say which). Facebook documents no error for a person who
  /// declines; whatever it answers then lands here, or the code expires.
  refused,
}

/// A [FacebookDeviceFlow] could not get an access token. Not a [SecureFlowException]: those are
/// the run's (a [SecureFlowTimeout] when the code expired, a [SecureFlowCancelled] when the app
/// cancelled).
///
/// The message never contains the client token, the device code, an access token, or the body of
/// an answer; it holds the HTTP status and Facebook's numeric error codes only.
final class FacebookDeviceFailure implements Exception {
  /// A failure for [reason], described by [message].
  const FacebookDeviceFailure(
    this.reason,
    this.message, {
    this.statusCode,
    this.errorCode,
    this.errorSubcode,
  });

  /// What went wrong.
  final FacebookDeviceFailureReason reason;

  /// What happened, for a person.
  final String message;

  /// The HTTP status of the answer, or null when none came.
  final int? statusCode;

  /// The `code` of Facebook's error object, or null.
  final int? errorCode;

  /// The `error_subcode` of Facebook's error object, or null.
  final int? errorSubcode;

  @override
  String toString() => 'FacebookDeviceFailure(${reason.name}): $message';
}

/// The result of a [FacebookDeviceFlow]: a Facebook user access token.
final class FacebookDeviceToken {
  /// A token.
  const FacebookDeviceToken({required this.accessToken, this.expiresIn});

  /// The user access token: sign in to Firebase with it (`FacebookAuthProvider.credential`), or
  /// call the Graph API. Secret.
  final String accessToken;

  /// How long the token lives (Facebook gives about 60 days), or null when Facebook did not say.
  final Duration? expiresIn;

  /// Leaves out the token.
  @override
  String toString() => 'FacebookDeviceToken(expiresIn: $expiresIn)';
}

/// Facebook Login for Devices: the person opens a page (`https://www.facebook.com/device`) on any
/// device, signs in to Facebook there and types a short code, while the flow polls Facebook. No
/// browser on this machine and no loopback server, so it works in a terminal, over SSH, in a
/// container, and in desktop apps. The result is a user access token ([FacebookDeviceToken]).
///
/// 1. `POST https://graph.facebook.com/<facebookGraphApiVersion>/device/login` with
///    `access_token=<app id>|<client token>` and `scope` gives a device code, the user code, the
///    verification URL, its lifetime and the polling interval.
/// 2. The presenter shows the user code and the URL ([DeviceCodePresenter]: `ConsolePresenter`
///    writes one line to the terminal, [DeviceCodeCallbackPresenter] hands the [DeviceCode] to the
///    app). Nothing else of the flow reaches the presenter. Polling does not wait for it to
///    return (a dialog may stay open until the sign-in ends); an error of the presenter ends the
///    run.
/// 3. The flow polls `.../device/login_status` at Facebook's interval, never more often than every
///    [facebookMinimumPollInterval]; each `slow_down` adds [facebookSlowDownStep] for good. While
///    the person has not finished, Facebook answers "authorization pending" and the flow waits.
///
/// [run] ends with the token, or throws:
///
/// * a [SecureFlowTimeout] when the code expired (Facebook said so, or its `expires_in` passed),
///   or when the run's own timeout came first;
/// * a [SecureFlowCancelled] when the app's `cancel` completed;
/// * a [FacebookDeviceFailure] for a refused or broken request (Login from Devices turned off:
///   [FacebookDeviceFailureReason.deviceLoginDisabled]).
///
/// On a timeout or a cancel the polling stops at once: the waiting timer is cancelled, the request
/// in flight is aborted, and no request is sent afterwards. When the run ends, with a token or
/// not, it leaves no timer behind, so a command line tool can exit at once.
///
/// [run] waits [facebookDeviceDefaultTimeout] when no timeout is given. On the web there is no
/// HTTP layer of its own: without `post`, [run] fails with an [UnsupportedError].
///
/// The client token is not a secret. Facebook's access token guide says so: "Because client tokens
/// are embedded in apps, they are not secret." Facebook's SDKs embed it in every app
/// (`FacebookClientToken` in the iOS `Info.plist`, `com.facebook.sdk.ClientToken` on Android): it
/// identifies the app, and here it starts a sign-in that a person must approve. Find it in the
/// Meta app dashboard under App settings, Advanced, Security, Client token.
///
/// **Device-code phishing.** Because the client token is public, anyone can start a device
/// sign-in for your Meta app and send the code to one of your users with Facebook's real device
/// page ("enter this code to verify your account"). A user who approves it there hands the sender
/// an access token for your app, and with it their account in whatever accepts that token (their
/// Firebase session, for example). This is inherent to the device grant (RFC 8628, section 5.4)
/// and no client can prevent it:
///
/// * turn on "Login from Devices" only for a Meta app that needs it: the setting exposes every
///   Facebook user of that app, not only the people who use the device sign-in;
/// * show the app's name next to the code, and tell the person to enter only a code they asked
///   for themselves (the text of a [DeviceCode] always ends with [DeviceCode.caution]; `appName:`
///   puts the name in it and in [DeviceCode.appName]);
/// * after the sign-in, show which account signed in.
///
/// The **app secret** is a secret. No API of this flow has a secret parameter, and the value must
/// be the *client* token: `<app id>|<client token>`. A value without exactly one `|` is refused,
/// but an app access token (`<app id>|<app secret>`) has the same shape, so passing one is a
/// misuse this library cannot detect. Never put the app secret in an app.
///
/// The Meta app needs Facebook Login with "Login from Devices" set to Yes (Facebook Login,
/// Settings). In live mode, permissions beyond the defaults need App Review; `public_profile` is
/// granted to every app, and `email` may need review too. Check both before you ship.
final class FacebookDeviceFlow extends SecureFlow<FacebookDeviceToken> {
  /// A device sign-in for the app of [clientAccessToken], which must be
  /// `<app id>|<client token>`: the app id (digits), a `|`, and the client token. [scopes] are the
  /// permissions asked for (`public_profile` by default). [post] replaces the HTTP layer (tests,
  /// or the web, which has no default).
  ///
  /// [appName] is the name the person knows the app by, as the Meta app shows it on Facebook's
  /// device page. When given, it is on the [DeviceCode] ([DeviceCode.appName]) and in its text
  /// (which ends with [DeviceCode.caution] in either case), so that the person can compare the
  /// name with the one Facebook shows before approving. At most 64 characters, none of them a control or a text
  /// direction character.
  ///
  /// Throws an [ArgumentError] for a malformed value; the message never repeats it.
  FacebookDeviceFlow({
    required String clientAccessToken,
    List<String> scopes = const <String>['public_profile'],
    this.appName,
    DeviceHttpPost? post,
  }) : _clientAccessToken = clientAccessToken,
       scopes = List<String>.unmodifiable(scopes),
       _post = post ?? platform.defaultDevicePost {
    _checkClientAccessToken(clientAccessToken);
    for (final String scope in scopes) {
      if (!_scopePattern.hasMatch(scope)) {
        // Not ArgumentError.value: a token pasted here by mistake must not reach an error text.
        throw ArgumentError(
          'each permission is a name such as public_profile or email',
          'scopes',
        );
      }
    }
    final String? name = appName;
    if (name != null &&
        (name.trim().isEmpty || !_appNamePattern.hasMatch(name))) {
      throw ArgumentError(
        'must be 1 to 64 characters, without control or text direction characters',
        'appName',
      );
    }
  }

  static final RegExp _appIdPattern = RegExp(r'^[0-9]{1,32}$');
  static final RegExp _clientTokenPattern = RegExp(r'^[A-Za-z0-9_-]{1,256}$');
  static final RegExp _scopePattern = RegExp(r'^[a-z0-9_]{1,64}$');

  /// What a user code may hold: it is written to a terminal, so no control characters.
  static final RegExp _userCodePattern = RegExp(r'^[A-Za-z0-9-]{1,64}$');

  /// What an app name may hold: it is written to a terminal next to the code, so no control
  /// characters (C0, C1), no line or paragraph separators and no text direction overrides.
  static final RegExp _appNamePattern = RegExp(
    r'^[^\x00-\x1f\x7f-\x9f\u2028\u2029\u200e\u200f\u202a-\u202e\u2066-\u2069]{1,64}$',
  );

  /// What a verification URL may hold before it is parsed: printable ASCII only, so that no
  /// control character, space or look-alike letter reaches a terminal or a dialog.
  static final RegExp _verificationUriPattern = RegExp(
    r'^[\x21-\x7e]{1,2048}$',
  );

  /// What the host of a verification URL may hold, in lower case: letters, digits, dots and
  /// hyphens. A percent-encoded character stays in the host of a parsed [Uri] as it is
  /// (`evil.example%2F.facebook.com` ends with `.facebook.com`), and a program that decodes it
  /// would open another site.
  static final RegExp _hostPattern = RegExp(r'^[a-z0-9.-]+$');

  /// Whether [uri] is a page of Facebook: `https`, the default port, no user info, and the host
  /// `facebook.com` or a subdomain of it, made of the characters of a host name only
  /// ([_hostPattern]). The person types the code there and signs in, so a page of anyone else
  /// is never shown, whatever the answer says.
  static bool _isFacebookPage(Uri uri) {
    final String host = uri.host.toLowerCase();
    return uri.isScheme('https') &&
        uri.userInfo.isEmpty &&
        uri.port == 443 &&
        _hostPattern.hasMatch(host) &&
        (host == 'facebook.com' || host.endsWith('.facebook.com'));
  }

  static void _checkClientAccessToken(String value) {
    final List<String> parts = value.split('|');
    if (parts.length != 2) {
      throw ArgumentError(
        'must be "<app id>|<client token>" (the client token of App settings, Advanced, never '
            'the app secret)',
        'clientAccessToken',
      );
    }
    if (!_appIdPattern.hasMatch(parts[0])) {
      throw ArgumentError(
        'must start with the app id (digits) before the |',
        'clientAccessToken',
      );
    }
    if (!_clientTokenPattern.hasMatch(parts[1])) {
      throw ArgumentError(
        'must end with the client token after the |',
        'clientAccessToken',
      );
    }
  }

  final String _clientAccessToken;
  final DeviceHttpPost _post;

  /// The permissions asked for.
  final List<String> scopes;

  /// The app's name for the person, or null: see the constructor.
  final String? appName;

  @override
  SecureFlowPurpose get purpose => SecureFlowPurpose.deviceCode;

  /// The terminal first, then a presenter of the app's own ([SecurePresenterKind.other], such as
  /// a [DeviceCodeCallbackPresenter]). Only a [DeviceCodePresenter] is driven.
  @override
  List<SecurePresenterKind> get presenterKinds => const <SecurePresenterKind>[
    SecurePresenterKind.console,
    SecurePresenterKind.other,
  ];

  @override
  bool canDrive(SecurePresenter presenter) => presenter is DeviceCodePresenter;

  /// [SecureFlow.run] with [facebookDeviceDefaultTimeout] when [timeout] is null.
  ///
  /// Only this flow's own [run] has that default: a mapped flow (`flow.map(...).run()`) is a
  /// plain [SecureFlow], and without a timeout it waits [SecureFlow.defaultTimeout] (five
  /// minutes), less than the code's lifetime. Pass a timeout to it.
  ///
  /// [requireAccountCheck] changes nothing here: this flow has no loopback server.
  @override
  Future<FacebookDeviceToken> run({
    SecurePresenter? presenter,
    SecureEnvironment? environment,
    Duration? timeout,
    Future<void>? cancel,
    bool requireAccountCheck = false,
  }) => super.run(
    presenter: presenter,
    environment: environment,
    timeout: timeout ?? facebookDeviceDefaultTimeout,
    cancel: cancel,
    requireAccountCheck: requireAccountCheck,
  );

  /// Polls until Facebook answers for good; without the signal of [run] it polls until the code
  /// expires. [run] uses [presentDirectlyUntil].
  @override
  Future<FacebookDeviceToken>? presentDirectly(SecurePresenter presenter) =>
      presentDirectlyUntil(presenter, abandoned: Completer<void>().future);

  /// Polls until Facebook answers for good, or until [abandoned] completes (the run's timeout or
  /// cancel): then the polling stops at once.
  @override
  Future<FacebookDeviceToken>? presentDirectlyUntil(
    SecurePresenter presenter, {
    required Future<void> abandoned,
  }) => presenter is DeviceCodePresenter ? _signIn(presenter, abandoned) : null;

  /// Not used: the flow never runs on the loopback server.
  @override
  SecureFlowHost get host => SecureFlowHost.loopbackIPv4;

  /// Not used: the flow never runs on the loopback server.
  @override
  SecureAnswer get answer => const SecureAnswer.query();

  /// Not used: the flow never runs on the loopback server.
  @override
  Uri start(SecureFlowSession session) =>
      throw StateError('A FacebookDeviceFlow has no loopback page.');

  /// Not used: the flow never runs on the loopback server.
  @override
  FacebookDeviceToken parse(
    Map<String, String> parameters,
    SecureFlowSession session,
  ) => throw StateError('A FacebookDeviceFlow has no loopback answer.');

  Uri _endpoint(String path) =>
      Uri.https('graph.facebook.com', '/$facebookGraphApiVersion/$path');

  Future<FacebookDeviceToken> _signIn(
    DeviceCodePresenter presenter,
    Future<void> cancel,
  ) async {
    final _Poll poll = _Poll(_post, cancel);
    try {
      final _Reply login = await poll.post(
        _endpoint('device/login'),
        <String, String>{
          'access_token': _clientAccessToken,
          'scope': scopes.join(','),
        },
      );
      final _DeviceLogin started = _DeviceLogin.parse(login, appName);
      poll.expireAfter(started.code.expiresIn);
      // Not awaited: a presenter may return only when the sign-in is over (a dialog that closes
      // then). Its error ends the run.
      unawaited(
        Future<void>.sync(
          () => presenter.showDeviceCode(started.code),
        ).catchError(poll.fail),
      );
      Duration interval = started.interval;
      while (true) {
        await poll.sleep(interval);
        final _Reply reply = await poll.post(
          _endpoint('device/login_status'),
          <String, String>{
            'access_token': _clientAccessToken,
            'code': started.deviceCode,
          },
        );
        switch (_PollAnswer.of(reply)) {
          case _Granted(:final FacebookDeviceToken token):
            return token;
          case _Pending():
            break;
          case _SlowDown():
            interval += facebookSlowDownStep;
          case _Expired():
            throw _Poll.expired(started.code.expiresIn);
        }
      }
    } finally {
      poll.close();
    }
  }

  /// Leaves out the client access token.
  @override
  String toString() => 'FacebookDeviceFlow(scopes: ${scopes.join(',')})';
}

/// An answer: its status and its JSON object (null when the body is not one).
final class _Reply {
  const _Reply(this.statusCode, this.json);

  final int statusCode;
  final Map<String, Object?>? json;

  /// Facebook's error object, or null.
  Map<String, Object?>? get errorObject => switch (json?['error']) {
    final Map<String, Object?> error => error,
    _ => null,
  };

  /// The failure of an answer that is neither a success nor an error the flow knows.
  FacebookDeviceFailure failure(String request) {
    if (errorObject case final Map<String, Object?> error) {
      final int? code = _int(error['code']);
      final int? subcode = _int(error['error_subcode']);
      if (code == _invalidApiMethodCode) {
        return FacebookDeviceFailure(
          FacebookDeviceFailureReason.deviceLoginDisabled,
          'Facebook answered the $request with "Invalid API method" (error 3, HTTP $statusCode): '
          'turn on Facebook Login, Settings, Login from Devices in the Meta app dashboard.',
          statusCode: statusCode,
          errorCode: code,
          errorSubcode: subcode,
        );
      }
      return FacebookDeviceFailure(
        FacebookDeviceFailureReason.refused,
        'Facebook refused the $request (error ${code ?? '-'}, subcode ${subcode ?? '-'}, '
        'HTTP $statusCode). Check the app id and the client token, that Login from Devices is '
        'on, and the permissions asked for.',
        statusCode: statusCode,
        errorCode: code,
        errorSubcode: subcode,
      );
    }
    if (json?['error'] != null) {
      return FacebookDeviceFailure(
        FacebookDeviceFailureReason.refused,
        'Facebook refused the $request (HTTP $statusCode, an error without codes).',
        statusCode: statusCode,
      );
    }
    if (statusCode != 200) {
      return FacebookDeviceFailure(
        FacebookDeviceFailureReason.status,
        'Facebook answered the $request with HTTP $statusCode.',
        statusCode: statusCode,
      );
    }
    return FacebookDeviceFailure(
      FacebookDeviceFailureReason.response,
      json == null
          ? 'Facebook answered the $request with something that is not a JSON object.'
          : 'The answer of Facebook to the $request lacks a field the flow needs, or holds one '
                'out of range.',
      statusCode: statusCode,
    );
  }

  /// Facebook's error code for "Invalid API method": Login from Devices is off.
  static const int _invalidApiMethodCode = 3;
}

int? _int(Object? value) => value is int ? value : null;

/// The checked answer of `device/login`.
final class _DeviceLogin {
  const _DeviceLogin(this.deviceCode, this.code, this.interval);

  factory _DeviceLogin.parse(_Reply reply, String? appName) {
    final Map<String, Object?>? json = reply.json;
    if (reply.statusCode != 200 || json == null || json['error'] != null) {
      throw reply.failure('device login request');
    }
    final Object? deviceCode = json['code'];
    final Object? userCode = json['user_code'];
    final Uri? verificationUri = switch (json['verification_uri']) {
      final String value
          when FacebookDeviceFlow._verificationUriPattern.hasMatch(value) =>
        Uri.tryParse(value),
      _ => null,
    };
    final int? expiresIn = _int(json['expires_in']);
    final Object? interval = json['interval'];
    final bool valid =
        deviceCode is String &&
        deviceCode.isNotEmpty &&
        deviceCode.length <= 1024 &&
        userCode is String &&
        FacebookDeviceFlow._userCodePattern.hasMatch(userCode) &&
        verificationUri != null &&
        FacebookDeviceFlow._isFacebookPage(verificationUri) &&
        expiresIn != null &&
        expiresIn > 0 &&
        expiresIn <= facebookMaximumCodeLifetime.inSeconds &&
        (interval == null ||
            (interval is int &&
                interval >= 0 &&
                interval <= facebookMaximumPollInterval.inSeconds));
    if (!valid) {
      throw reply.failure('device login request');
    }
    final Duration asked = Duration(seconds: interval as int? ?? 0);
    return _DeviceLogin(
      deviceCode,
      DeviceCode(
        userCode: userCode,
        verificationUri: verificationUri,
        expiresIn: Duration(seconds: expiresIn),
        appName: appName,
      ),
      asked < facebookMinimumPollInterval ? facebookMinimumPollInterval : asked,
    );
  }

  /// The secret code the flow polls with; never shown.
  final String deviceCode;

  /// What the person sees.
  final DeviceCode code;

  /// The first wait between polls: Facebook's interval, at least five seconds.
  final Duration interval;
}

/// What one poll of `device/login_status` said.
sealed class _PollAnswer {
  const _PollAnswer();

  /// Facebook's errors of the device login (Login for Devices, "Error codes"), as
  /// (subcode, code): authorization pending, polling too fast ("OAuth Device Excessive Polling"),
  /// and an expired code ("Activation Code Expired"). Facebook documents no HTTP status for them.
  static const (int, int) _pending = (1349174, 31);
  static const (int, int) _slowDown = (1349172, 17);
  static const (int, int) _expired = (1349152, 463);

  /// Whether [error] is [known]: its subcode when it has one, else its code.
  static bool _is(Map<String, Object?> error, (int, int) known) {
    final int? subcode = _int(error['error_subcode']);
    return subcode != null
        ? subcode == known.$1
        : _int(error['code']) == known.$2;
  }

  /// The answer of [reply]: a token, a known error, or a [FacebookDeviceFailure] thrown.
  factory _PollAnswer.of(_Reply reply) {
    if (reply.errorObject case final Map<String, Object?> error) {
      if (_is(error, _pending)) {
        return const _Pending();
      }
      if (_is(error, _slowDown)) {
        return const _SlowDown();
      }
      if (_is(error, _expired)) {
        return const _Expired();
      }
      throw reply.failure('device login status request');
    }
    if (reply.json?['error'] != null) {
      throw reply.failure('device login status request');
    }
    final Object? accessToken = reply.json?['access_token'];
    if (reply.statusCode != 200 ||
        accessToken is! String ||
        accessToken.isEmpty) {
      throw reply.failure('device login status request');
    }
    final int? expiresIn = _int(reply.json?['expires_in']);
    return _Granted(
      FacebookDeviceToken(
        accessToken: accessToken,
        expiresIn: expiresIn == null || expiresIn <= 0
            ? null
            : Duration(seconds: expiresIn),
      ),
    );
  }
}

final class _Granted extends _PollAnswer {
  const _Granted(this.token);

  final FacebookDeviceToken token;
}

final class _Pending extends _PollAnswer {
  const _Pending();
}

final class _SlowDown extends _PollAnswer {
  const _SlowDown();
}

final class _Expired extends _PollAnswer {
  const _Expired();
}

/// The requests and waits of one run, and how they stop: when the run's cancel signal completes
/// (a timeout or the app's cancel: [SecureFlowCancelled]) or when the code expires
/// ([SecureFlowTimeout]), the wait in progress ends with that error, the request in flight ends
/// with it too and is aborted (its `finally`), and no request starts afterwards.
final class _Poll {
  _Poll(this._post, Future<void> cancel) {
    void cancelled([Object? _]) =>
        _stop(const SecureFlowCancelled(), StackTrace.current);
    unawaited(cancel.then<void>(cancelled, onError: cancelled));
  }

  final DeviceHttpPost _post;

  (Object, StackTrace)? _stopped;
  Timer? _expiry;
  Timer? _wait;
  Completer<void>? _woken;
  Completer<_Reply>? _reply;

  static SecureFlowTimeout expired(Duration expiresIn) => SecureFlowTimeout(
    'The Facebook device code expired after ${expiresIn.inSeconds} seconds before the sign-in '
    'was approved.',
    timeout: expiresIn,
  );

  void _stop(Object error, StackTrace stackTrace) {
    if (_stopped != null) {
      return;
    }
    _stopped = (error, stackTrace);
    _expiry?.cancel();
    _wait?.cancel();
    final Completer<void>? woken = _woken;
    if (woken != null && !woken.isCompleted) {
      woken.completeError(error, stackTrace);
    }
    final Completer<_Reply>? reply = _reply;
    if (reply != null && !reply.isCompleted) {
      reply.completeError(error, stackTrace);
    }
  }

  /// Ends the run with [error] (an error of the presenter), as a cancel would.
  void fail(Object error, StackTrace stackTrace) => _stop(error, stackTrace);

  void _checkRunning() {
    if (_stopped case (final Object error, final StackTrace stackTrace)) {
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  /// Ends the run with a [SecureFlowTimeout] once [expiresIn] has passed.
  void expireAfter(Duration expiresIn) {
    _checkRunning();
    _expiry = Timer(
      expiresIn,
      () => _stop(expired(expiresIn), StackTrace.current),
    );
  }

  /// Waits [duration], unless the run stops first.
  Future<void> sleep(Duration duration) {
    _checkRunning();
    final Completer<void> woken = _woken = Completer<void>();
    _wait = Timer(duration, () {
      if (!woken.isCompleted) {
        woken.complete();
      }
    });
    return woken.future;
  }

  /// One POST, bounded by [facebookDeviceRequestTimeout] and the run.
  Future<_Reply> post(Uri url, Map<String, String> form) async {
    _checkRunning();
    final Completer<void> abort = Completer<void>();
    final Completer<_Reply> reply = _reply = Completer<_Reply>();
    void fail(Object error) {
      if (!reply.isCompleted) {
        reply.completeError(error);
      }
    }

    final Timer limit = Timer(
      facebookDeviceRequestTimeout,
      () => fail(
        FacebookDeviceFailure(
          FacebookDeviceFailureReason.network,
          'Facebook did not answer within '
          '${facebookDeviceRequestTimeout.inSeconds} seconds.',
        ),
      ),
    );
    unawaited(
      Future<DeviceHttpResponse>.sync(() => _post(url, form, abort.future))
          .then(_read)
          .then<void>(
            (_Reply value) {
              if (!reply.isCompleted) {
                reply.complete(value);
              }
            },
            onError: (Object error, StackTrace stackTrace) {
              fail(
                error is FacebookDeviceFailure || error is Error
                    ? error
                    : const FacebookDeviceFailure(
                        FacebookDeviceFailureReason.network,
                        'Facebook could not be reached.',
                      ),
              );
            },
          ),
    );
    try {
      return await reply.future;
    } finally {
      limit.cancel();
      if (!abort.isCompleted) {
        abort.complete();
      }
    }
  }

  /// The body of [response], at most [maxFacebookDeviceResponseBytes] of it. The subscription
  /// is cancelled without waiting for the cancel to finish: a cancel future of a stream made in
  /// another zone may never complete.
  static Future<_Reply> _read(DeviceHttpResponse response) {
    final Completer<_Reply> done = Completer<_Reply>();
    final List<int> bytes = <int>[];
    late final StreamSubscription<List<int>> subscription;
    subscription = response.body.listen(
      (List<int> chunk) {
        bytes.addAll(chunk);
        if (bytes.length > maxFacebookDeviceResponseBytes &&
            !done.isCompleted) {
          unawaited(subscription.cancel());
          done.completeError(
            FacebookDeviceFailure(
              FacebookDeviceFailureReason.response,
              'The answer of Facebook is larger than $maxFacebookDeviceResponseBytes bytes.',
              statusCode: response.statusCode,
            ),
          );
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!done.isCompleted) {
          done.completeError(error, stackTrace);
        }
      },
      onDone: () {
        if (!done.isCompleted) {
          done.complete(_Reply(response.statusCode, _decode(bytes)));
        }
      },
      cancelOnError: true,
    );
    return done.future;
  }

  /// [bytes] as a JSON object, or null when they are not one.
  static Map<String, Object?>? _decode(List<int> bytes) {
    try {
      final Object? decoded = jsonDecode(utf8.decode(bytes));
      return decoded is Map<String, Object?> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  /// Cancels the timers once the run is over.
  void close() {
    _expiry?.cancel();
    _wait?.cancel();
  }
}
