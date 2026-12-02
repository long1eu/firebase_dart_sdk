// FacebookDeviceFlow against a fake Graph API, in fake time: the requests it sends, the polling
// interval (Facebook's, at least five seconds, plus five seconds for good after each slow_down),
// expiry, the run's timeout and cancel (polling stops at once, nothing in flight afterwards), the
// typed failures, and that no token material reaches a presenter, an error or a toString.

@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:fake_async/fake_async.dart';
import 'package:secure_flow/secure_flow.dart';
import 'package:test/test.dart';

const String _appId = '1234567890';
const String _clientToken = 'c11e47t0ken5ecretlo0king0000abcd';
const String _clientAccessToken = '$_appId|$_clientToken';
const String _deviceCode = 'DEVICE-code-0f-the-p0ll-9b1c3e5a7d';
const String _userCode = 'A1NWZ9';
const String _accessToken = 'EAAB-user-access-token-xyz-0123456789';

/// One request the flow sent.
final class _Request {
  _Request(this.url, this.form, this.at, Future<void> abort) {
    unawaited(abort.then<void>((_) => aborted = true));
  }

  final Uri url;
  final Map<String, String> form;
  final Duration at;
  bool aborted = false;

  bool get isStatus => url.path.endsWith('/device/login_status');
}

/// The identifiers in the Dart [source], without those in comments and string literals (the code
/// of an interpolation, `${...}`, is scanned).
List<String> _identifiers(String source) {
  final List<String> names = <String>[];
  _scanCode(source, 0, names, interpolation: false);
  return names;
}

bool _startsIdentifier(int c) =>
    (c >= 0x61 && c <= 0x7a) ||
    (c >= 0x41 && c <= 0x5a) ||
    c == 0x5f ||
    c == 0x24;

bool _continuesIdentifier(int c) =>
    _startsIdentifier(c) || (c >= 0x30 && c <= 0x39);

bool _isQuote(String source, int i) =>
    i < source.length &&
    (source.codeUnitAt(i) == 0x27 || source.codeUnitAt(i) == 0x22);

/// Scans code from [i] and returns the index after it: the end of [source], or after the `}` that
/// closes the [interpolation].
int _scanCode(
  String source,
  int i,
  List<String> names, {
  required bool interpolation,
}) {
  int depth = 0;
  while (i < source.length) {
    final int c = source.codeUnitAt(i);
    if (source.startsWith('//', i)) {
      final int newline = source.indexOf('\n', i);
      i = newline < 0 ? source.length : newline + 1;
    } else if (source.startsWith('/*', i)) {
      i = _skipBlockComment(source, i);
    } else if (_isQuote(source, i)) {
      i = _skipString(source, i, names, raw: false);
    } else if (_startsIdentifier(c)) {
      final int start = i;
      while (i < source.length && _continuesIdentifier(source.codeUnitAt(i))) {
        i++;
      }
      if (i - start == 1 && c == 0x72 && _isQuote(source, i)) {
        i = _skipString(source, i, names, raw: true);
      } else {
        names.add(source.substring(start, i));
      }
    } else if (c == 0x7d && depth == 0) {
      if (!interpolation) {
        throw StateError('an unbalanced } at $i');
      }
      return i + 1;
    } else {
      depth += c == 0x7b ? 1 : (c == 0x7d ? -1 : 0);
      i++;
    }
  }
  if (interpolation) {
    throw StateError('an unterminated interpolation');
  }
  return i;
}

int _skipBlockComment(String source, int i) {
  int depth = 0;
  while (i < source.length) {
    if (source.startsWith('/*', i)) {
      depth++;
      i += 2;
    } else if (source.startsWith('*/', i)) {
      depth--;
      i += 2;
      if (depth == 0) {
        return i;
      }
    } else {
      i++;
    }
  }
  throw StateError('an unterminated comment');
}

/// Skips the string literal whose quote is at [i], and scans the code of its interpolations.
int _skipString(String source, int i, List<String> names, {required bool raw}) {
  final String quote = source[i];
  final String delimiter = source.startsWith(quote * 3, i) ? quote * 3 : quote;
  i += delimiter.length;
  while (i < source.length) {
    if (source.startsWith(delimiter, i)) {
      return i + delimiter.length;
    }
    if (!raw && source.codeUnitAt(i) == 0x5c) {
      i += 2;
    } else if (!raw && source.startsWith(r'${', i)) {
      i = _scanCode(source, i + 2, names, interpolation: true);
    } else {
      i++;
    }
  }
  throw StateError('an unterminated string');
}

/// Whether [_FlowConstructor] is a subtype of the static type of [value].
bool _isSupertypeOf<T>(T value) => <_FlowConstructor>[] is List<T>;

/// The type of [FacebookDeviceFlow.new].
typedef _FlowConstructor =
    FacebookDeviceFlow Function({
      required String clientAccessToken,
      List<String> scopes,
      String? appName,
      DeviceHttpPost? post,
    });

typedef _Responder = FutureOr<DeviceHttpResponse> Function(_Request request);

DeviceHttpResponse _json(int status, Object body) => DeviceHttpResponse(
  statusCode: status,
  body: Stream<List<int>>.value(utf8.encode(jsonEncode(body))),
);

DeviceHttpResponse _text(int status, String body) => DeviceHttpResponse(
  statusCode: status,
  body: Stream<List<int>>.value(utf8.encode(body)),
);

/// An error of Facebook: [subcode] (left out when null) and [code].
DeviceHttpResponse _facebookError(int? subcode, {int code = 31}) =>
    _json(400, <String, Object?>{
      'error': <String, Object?>{
        'message': 'some text of Facebook with $_deviceCode in it',
        'type': 'OAuthException',
        'code': code,
        'error_subcode': ?subcode,
      },
    });

// The documented errors of login_status: (subcode, code).
DeviceHttpResponse _pending(_Request _) => _facebookError(1349174, code: 31);
DeviceHttpResponse _slowDown(_Request _) => _facebookError(1349172, code: 17);
DeviceHttpResponse _expired(_Request _) => _facebookError(1349152, code: 463);
DeviceHttpResponse _granted(_Request _) => _json(200, <String, Object?>{
  'access_token': _accessToken,
  'data_access_expiration_time': 1790000000,
  'expires_in': 5183944,
});
Future<DeviceHttpResponse> _hang(_Request _) =>
    Completer<DeviceHttpResponse>().future;

_Responder _login({
  Object? interval = 5,
  int expiresIn = 420,
  String verificationUri = 'https://www.facebook.com/device',
  String userCode = _userCode,
}) =>
    (_Request _) => _json(200, <String, Object?>{
      'code': _deviceCode,
      'user_code': userCode,
      'verification_uri': verificationUri,
      'expires_in': expiresIn,
      'interval': ?interval,
    });

/// A fake Graph API: `device/login` answered by the login responder, each `device/login_status`
/// by the next of the statuses (the last one repeats).
final class _FakeGraph {
  _FakeGraph(
    this._async, {
    _Responder? login,
    List<_Responder> statuses = const <_Responder>[_granted],
  }) : _loginResponder = login ?? _login(),
       _statuses = statuses;

  final FakeAsync _async;
  final _Responder _loginResponder;
  final List<_Responder> _statuses;
  final List<_Request> requests = <_Request>[];

  List<_Request> get polls =>
      requests.where((_Request r) => r.isStatus).toList();

  List<Duration> get pollTimes => <Duration>[
    for (final _Request r in polls) r.at,
  ];

  Future<DeviceHttpResponse> post(
    Uri url,
    Map<String, String> form,
    Future<void> abort,
  ) async {
    final _Request request = _Request(
      url,
      Map<String, String>.of(form),
      _async.elapsed,
      abort,
    );
    requests.add(request);
    if (!request.isStatus) {
      return _loginResponder(request);
    }
    final int index = polls.length - 1;
    return _statuses[index < _statuses.length ? index : _statuses.length - 1](
      request,
    );
  }
}

/// Records what reaches the presenter.
final class _Presenter implements DeviceCodePresenter {
  final List<DeviceCode> shown = <DeviceCode>[];

  @override
  SecurePresenterKind get kind => SecurePresenterKind.other;

  @override
  void showDeviceCode(DeviceCode code) => shown.add(code);
}

/// The outcome of a run started in fake time.
final class _Outcome {
  FacebookDeviceToken? token;
  Object? error;
  bool get done => token != null || error != null;
}

_Outcome _start(
  SecureFlow<Object?> flow,
  SecurePresenter presenter, {
  Duration timeout = const Duration(minutes: 10),
  Future<void>? cancel,
}) {
  final _Outcome outcome = _Outcome();
  flow
      .run(presenter: presenter, timeout: timeout, cancel: cancel)
      .then<void>(
        (Object? value) => outcome.token = value as FacebookDeviceToken?,
        onError: (Object error) => outcome.error = error,
      );
  return outcome;
}

FacebookDeviceFlow _flow(
  _FakeGraph graph, {
  List<String> scopes = const <String>['public_profile'],
  String? appName,
}) => FacebookDeviceFlow(
  clientAccessToken: _clientAccessToken,
  scopes: scopes,
  appName: appName,
  post: graph.post,
);

TypeMatcher<FacebookDeviceFailure> _failure(
  FacebookDeviceFailureReason reason,
) => isA<FacebookDeviceFailure>().having(
  (FacebookDeviceFailure f) => f.reason,
  'reason',
  reason,
);

/// Fails when [text] holds token material of the fake.
void _expectNoSecrets(String text) {
  for (final String secret in <String>[
    _clientToken,
    _clientAccessToken,
    _deviceCode,
    _accessToken,
  ]) {
    expect(text, isNot(contains(secret)));
  }
}

void main() {
  group('requests', () {
    test(
      'device/login, the code to the presenter, then login_status until granted',
      () {
        fakeAsync((FakeAsync async) {
          final _FakeGraph graph = _FakeGraph(
            async,
            statuses: <_Responder>[_pending, _pending, _granted],
          );
          final _Presenter presenter = _Presenter();
          final _Outcome outcome = _start(
            _flow(graph, scopes: const <String>['public_profile', 'email']),
            presenter,
          );
          async.elapse(const Duration(minutes: 1));

          expect(outcome.error, isNull);
          expect(outcome.token?.accessToken, _accessToken);
          expect(outcome.token?.expiresIn, const Duration(seconds: 5183944));

          final _Request login = graph.requests.first;
          expect(
            login.url,
            Uri.parse(
              'https://graph.facebook.com/$facebookGraphApiVersion/device/login',
            ),
          );
          expect(login.form, <String, String>{
            'access_token': _clientAccessToken,
            'scope': 'public_profile,email',
          });
          for (final _Request poll in graph.polls) {
            expect(
              poll.url,
              Uri.parse(
                'https://graph.facebook.com/$facebookGraphApiVersion/device/login_status',
              ),
            );
            expect(poll.form, <String, String>{
              'access_token': _clientAccessToken,
              'code': _deviceCode,
            });
          }
          expect(graph.pollTimes, const <Duration>[
            Duration(seconds: 5),
            Duration(seconds: 10),
            Duration(seconds: 15),
          ]);
          expect(graph.requests.every((_Request r) => r.aborted), isTrue);
          // The code's expiry timer and the waits are gone: a command line tool can exit.
          expect(async.pendingTimers, isEmpty);

          expect(presenter.shown, hasLength(1));
          final DeviceCode code = presenter.shown.single;
          expect(code.userCode, _userCode);
          expect(
            code.verificationUri,
            Uri.parse('https://www.facebook.com/device'),
          );
          expect(code.expiresIn, const Duration(seconds: 420));
          expect(
            code.verificationUriWithCode,
            Uri.parse('https://www.facebook.com/device?user_code=$_userCode'),
          );
          expect(
            code.toString(),
            'Open https://www.facebook.com/device on any device and enter the code $_userCode. '
            '${DeviceCode.caution}',
          );
        });
      },
    );

    test('the Graph API version is pinned', () {
      expect(facebookGraphApiVersion, matches(RegExp(r'^v\d+\.0$')));
    });

    test('an expires_in of 0 or none gives no lifetime', () {
      fakeAsync((FakeAsync async) {
        final _FakeGraph graph = _FakeGraph(
          async,
          statuses: <_Responder>[
            (_Request _) => _json(200, <String, Object?>{
              'access_token': _accessToken,
              'expires_in': 0,
            }),
          ],
        );
        final _Outcome outcome = _start(_flow(graph), _Presenter());
        async.elapse(const Duration(seconds: 6));
        expect(outcome.token?.expiresIn, isNull);
      });
    });
  });

  group('interval', () {
    List<Duration> pollTimesWith(Object? interval, {int polls = 3}) {
      late List<Duration> times;
      fakeAsync((FakeAsync async) {
        final _FakeGraph graph = _FakeGraph(
          async,
          login: _login(interval: interval),
          statuses: <_Responder>[_pending],
        );
        _start(_flow(graph), _Presenter());
        async.elapse(const Duration(seconds: 60));
        times = graph.pollTimes.take(polls).toList();
      });
      return times;
    }

    test('Facebook\'s interval when it is longer than five seconds', () {
      expect(pollTimesWith(7), const <Duration>[
        Duration(seconds: 7),
        Duration(seconds: 14),
        Duration(seconds: 21),
      ]);
    });

    test('at least five seconds, whatever Facebook says', () {
      for (final Object? interval in <Object?>[1, 0, null]) {
        expect(pollTimesWith(interval), const <Duration>[
          Duration(seconds: 5),
          Duration(seconds: 10),
          Duration(seconds: 15),
        ], reason: 'interval $interval');
      }
    });

    test('slow_down adds five seconds, for that poll and every later one', () {
      fakeAsync((FakeAsync async) {
        final _FakeGraph graph = _FakeGraph(
          async,
          statuses: <_Responder>[
            _pending,
            _slowDown,
            _pending,
            _slowDown,
            _pending,
            _granted,
          ],
        );
        final _Outcome outcome = _start(_flow(graph), _Presenter());
        async.elapse(const Duration(minutes: 2));
        expect(outcome.token?.accessToken, _accessToken);
        expect(graph.pollTimes, const <Duration>[
          Duration(seconds: 5),
          Duration(seconds: 10), // slow_down
          Duration(seconds: 20),
          Duration(seconds: 30), // slow_down
          Duration(seconds: 45),
          Duration(seconds: 60),
        ]);
      });
    });

    test(
      'without a subcode, the error code decides (17 slow down, 31 pending)',
      () {
        fakeAsync((FakeAsync async) {
          final _FakeGraph graph = _FakeGraph(
            async,
            statuses: <_Responder>[
              (_Request _) => _facebookError(null, code: 17),
              (_Request _) => _facebookError(null, code: 31),
              _granted,
            ],
          );
          _start(_flow(graph), _Presenter());
          async.elapse(const Duration(minutes: 1));
          expect(graph.pollTimes, const <Duration>[
            Duration(seconds: 5),
            Duration(seconds: 15),
            Duration(seconds: 25),
          ]);
        });
      },
    );
  });

  test('the largest interval (60 s) and lifetime (one hour) are accepted', () {
    fakeAsync((FakeAsync async) {
      final _FakeGraph graph = _FakeGraph(
        async,
        login: _login(interval: 60, expiresIn: 3600),
        statuses: <_Responder>[_pending, _granted],
      );
      final _Presenter presenter = _Presenter();
      final _Outcome outcome = _start(_flow(graph), presenter);
      async.elapse(const Duration(minutes: 3));
      expect(outcome.token?.accessToken, _accessToken);
      expect(presenter.shown.single.expiresIn, const Duration(hours: 1));
      expect(graph.pollTimes, const <Duration>[
        Duration(seconds: 60),
        Duration(seconds: 120),
      ]);
    });
  });

  group('expiry, timeout and cancel', () {
    test(
      'Facebook\'s "code expired" is a SecureFlowTimeout; polling stops',
      () {
        fakeAsync((FakeAsync async) {
          final _FakeGraph graph = _FakeGraph(
            async,
            statuses: <_Responder>[_pending, _expired, _granted],
          );
          final _Outcome outcome = _start(_flow(graph), _Presenter());
          async.elapse(const Duration(minutes: 5));
          expect(outcome.error, isA<SecureFlowTimeout>());
          expect(graph.polls, hasLength(2));
        });
      },
    );

    test('error code 463 without a subcode is a SecureFlowTimeout', () {
      fakeAsync((FakeAsync async) {
        final _FakeGraph graph = _FakeGraph(
          async,
          statuses: <_Responder>[
            (_Request _) => _facebookError(null, code: 463),
          ],
        );
        final _Outcome outcome = _start(_flow(graph), _Presenter());
        async.elapse(const Duration(seconds: 6));
        expect(outcome.error, isA<SecureFlowTimeout>());
      });
    });

    test(
      'the code\'s expires_in ends the run with a SecureFlowTimeout, at once',
      () {
        fakeAsync((FakeAsync async) {
          final _FakeGraph graph = _FakeGraph(
            async,
            login: _login(expiresIn: 23),
            statuses: <_Responder>[_pending],
          );
          final _Outcome outcome = _start(_flow(graph), _Presenter());
          async.elapse(const Duration(seconds: 22));
          expect(outcome.done, isFalse);
          async.elapse(const Duration(seconds: 1));
          expect(
            outcome.error,
            isA<SecureFlowTimeout>().having(
              (SecureFlowTimeout e) => e.timeout,
              'timeout',
              const Duration(seconds: 23),
            ),
          );
          final int sent = graph.requests.length;
          async.elapse(const Duration(minutes: 10));
          expect(graph.requests, hasLength(sent));
          expect(graph.pollTimes.last, const Duration(seconds: 20));
        });
      },
    );

    test('expiry aborts a poll in flight', () {
      fakeAsync((FakeAsync async) {
        final _FakeGraph graph = _FakeGraph(
          async,
          login: _login(expiresIn: 8),
          statuses: <_Responder>[_hang],
        );
        final _Outcome outcome = _start(_flow(graph), _Presenter());
        async.elapse(const Duration(seconds: 8));
        expect(outcome.error, isA<SecureFlowTimeout>());
        expect(graph.polls.single.aborted, isTrue);
      });
    });

    test(
      'the app\'s cancel while waiting: SecureFlowCancelled, no request afterwards',
      () {
        fakeAsync((FakeAsync async) {
          final _FakeGraph graph = _FakeGraph(
            async,
            statuses: <_Responder>[_pending],
          );
          final Completer<void> cancel = Completer<void>();
          final _Outcome outcome = _start(
            _flow(graph),
            _Presenter(),
            cancel: cancel.future,
          );
          async.elapse(const Duration(seconds: 12));
          expect(graph.polls, hasLength(2));
          cancel.complete();
          async.flushMicrotasks();
          expect(outcome.error, isA<SecureFlowCancelled>());
          async.elapse(const Duration(minutes: 10));
          expect(graph.polls, hasLength(2));
          expect(async.pendingTimers, isEmpty);
        });
      },
    );

    test('the app\'s cancel during a poll aborts it at once', () {
      fakeAsync((FakeAsync async) {
        final _FakeGraph graph = _FakeGraph(
          async,
          statuses: <_Responder>[_pending, _hang],
        );
        final Completer<void> cancel = Completer<void>();
        final _Outcome outcome = _start(
          _flow(graph),
          _Presenter(),
          cancel: cancel.future,
        );
        async.elapse(const Duration(seconds: 11));
        expect(graph.polls.last.aborted, isFalse);
        cancel.complete();
        async.flushMicrotasks();
        expect(outcome.error, isA<SecureFlowCancelled>());
        expect(graph.polls.last.aborted, isTrue);
        async.elapse(const Duration(minutes: 10));
        expect(graph.polls, hasLength(2));
        expect(async.pendingTimers, isEmpty);
      });
    });

    test(
      'the app\'s cancel during device/login aborts it; nothing is shown',
      () {
        fakeAsync((FakeAsync async) {
          final _FakeGraph graph = _FakeGraph(async, login: _hang);
          final _Presenter presenter = _Presenter();
          final Completer<void> cancel = Completer<void>();
          final _Outcome outcome = _start(
            _flow(graph),
            presenter,
            cancel: cancel.future,
          );
          async.elapse(const Duration(seconds: 3));
          cancel.completeError(StateError('closed'));
          async.flushMicrotasks();
          expect(outcome.error, isA<SecureFlowCancelled>());
          expect(graph.requests.single.aborted, isTrue);
          async.elapse(const Duration(minutes: 10));
          expect(graph.requests, hasLength(1));
          expect(presenter.shown, isEmpty);
        });
      },
    );

    test('the run\'s timeout stops polling at once', () {
      fakeAsync((FakeAsync async) {
        final _FakeGraph graph = _FakeGraph(
          async,
          statuses: <_Responder>[_pending],
        );
        final _Outcome outcome = _start(
          _flow(graph),
          _Presenter(),
          timeout: const Duration(seconds: 17),
        );
        async.elapse(const Duration(seconds: 17));
        expect(
          outcome.error,
          isA<SecureFlowTimeout>().having(
            (SecureFlowTimeout e) => e.timeout,
            'timeout',
            const Duration(seconds: 17),
          ),
        );
        async.elapse(const Duration(minutes: 10));
        expect(graph.pollTimes, const <Duration>[
          Duration(seconds: 5),
          Duration(seconds: 10),
          Duration(seconds: 15),
        ]);
        expect(async.pendingTimers, isEmpty);
      });
    });

    test('a mapped flow stops polling on cancel too', () {
      fakeAsync((FakeAsync async) {
        final _FakeGraph graph = _FakeGraph(
          async,
          statuses: <_Responder>[_pending],
        );
        final Completer<void> cancel = Completer<void>();
        Object? error;
        _flow(graph)
            .map((FacebookDeviceToken token) => token.accessToken.length)
            .run(presenter: _Presenter(), cancel: cancel.future)
            .then<void>((int _) {}, onError: (Object e) => error = e);
        async.elapse(const Duration(seconds: 6));
        cancel.complete();
        async.flushMicrotasks();
        expect(error, isA<SecureFlowCancelled>());
        async.elapse(const Duration(minutes: 10));
        expect(graph.polls, hasLength(1));
      });
    });

    test('polling does not wait for a presenter that never returns', () {
      fakeAsync((FakeAsync async) {
        final _FakeGraph graph = _FakeGraph(
          async,
          statuses: <_Responder>[_pending, _granted],
        );
        final List<DeviceCode> shown = <DeviceCode>[];
        final _Outcome outcome = _start(
          _flow(graph),
          DeviceCodeCallbackPresenter((DeviceCode code) {
            shown.add(code);
            // A dialog that stays open until the app closes it after the sign-in.
            return Completer<void>().future;
          }),
        );
        async.elapse(const Duration(seconds: 11));
        expect(shown, hasLength(1));
        expect(outcome.token?.accessToken, _accessToken);
        expect(graph.pollTimes, const <Duration>[
          Duration(seconds: 5),
          Duration(seconds: 10),
        ]);
        expect(async.pendingTimers, isEmpty);
      });
    });

    test('a presenter that fails later ends the run; polling stops', () {
      fakeAsync((FakeAsync async) {
        final _FakeGraph graph = _FakeGraph(
          async,
          statuses: <_Responder>[_pending],
        );
        final Completer<void> window = Completer<void>();
        final _Outcome outcome = _start(
          _flow(graph),
          DeviceCodeCallbackPresenter((DeviceCode _) => window.future),
        );
        async.elapse(const Duration(seconds: 7));
        expect(graph.polls, hasLength(1));
        window.completeError(StateError('the window broke'));
        async.flushMicrotasks();
        expect(outcome.error, isA<StateError>());
        async.elapse(const Duration(minutes: 10));
        expect(graph.polls, hasLength(1));
        expect(async.pendingTimers, isEmpty);
      });
    });

    test(
      'without a timeout, the run outlasts the code: its expiry ends it',
      () {
        fakeAsync((FakeAsync async) {
          final _FakeGraph graph = _FakeGraph(
            async,
            statuses: <_Responder>[_pending],
          );
          Object? error;
          _flow(graph)
              .run(presenter: _Presenter())
              .then<void>(
                (FacebookDeviceToken _) {},
                onError: (Object e) => error = e,
              );
          async.elapse(const Duration(seconds: 419));
          expect(error, isNull);
          async.elapse(const Duration(seconds: 1));
          expect(
            error,
            isA<SecureFlowTimeout>().having(
              (SecureFlowTimeout e) => e.timeout,
              'timeout',
              const Duration(seconds: 420),
            ),
          );
          expect(
            facebookDeviceDefaultTimeout,
            greaterThan(const Duration(seconds: 420)),
          );
        });
      },
    );

    test('a presenter that throws ends the run before any poll', () {
      fakeAsync((FakeAsync async) {
        final _FakeGraph graph = _FakeGraph(async);
        final _Outcome outcome = _start(
          _flow(graph),
          DeviceCodeCallbackPresenter(
            (DeviceCode _) => throw StateError('no window'),
          ),
        );
        async.elapse(const Duration(minutes: 1));
        expect(outcome.error, isA<StateError>());
        expect(graph.polls, isEmpty);
        expect(async.pendingTimers, isEmpty);
      });
    });
  });

  group('failures', () {
    _Outcome failWith(
      FakeAsync async, {
      _Responder? login,
      List<_Responder> statuses = const <_Responder>[_granted],
    }) {
      final _FakeGraph graph = _FakeGraph(
        async,
        login: login,
        statuses: statuses,
      );
      final _Outcome outcome = _start(_flow(graph), _Presenter());
      async.elapse(const Duration(minutes: 1));
      return outcome;
    }

    test(
      'a subcode Facebook does not document wins over a known code: refused',
      () {
        fakeAsync((FakeAsync async) {
          final _Outcome outcome = failWith(
            async,
            statuses: <_Responder>[
              (_Request _) => _facebookError(99, code: 31),
            ],
          );
          expect(outcome.error, _failure(FacebookDeviceFailureReason.refused));
        });
      },
    );

    test('"Invalid API method" (code 3): Login from Devices is off, named', () {
      for (final bool atLogin in <bool>[true, false]) {
        fakeAsync((FakeAsync async) {
          DeviceHttpResponse invalidMethod(_Request _) =>
              _facebookError(null, code: 3);
          final _Outcome outcome = atLogin
              ? failWith(async, login: invalidMethod)
              : failWith(async, statuses: <_Responder>[invalidMethod]);
          expect(
            outcome.error,
            _failure(FacebookDeviceFailureReason.deviceLoginDisabled)
                .having((FacebookDeviceFailure f) => f.errorCode, 'code', 3)
                .having(
                  (FacebookDeviceFailure f) => f.message,
                  'message',
                  contains('Login from Devices'),
                ),
          );
          _expectNoSecrets(outcome.error.toString());
        });
      }
    });

    test(
      'an error object of Facebook: refused, with its codes and no text',
      () {
        fakeAsync((FakeAsync async) {
          final _Outcome outcome = failWith(
            async,
            login: (_Request _) => _facebookError(0, code: 190),
          );
          expect(
            outcome.error,
            _failure(FacebookDeviceFailureReason.refused)
                .having((FacebookDeviceFailure f) => f.errorCode, 'code', 190)
                .having(
                  (FacebookDeviceFailure f) => f.statusCode,
                  'status',
                  400,
                ),
          );
          expect(outcome.error.toString(), isNot(contains('some text')));
          _expectNoSecrets(outcome.error.toString());
        });
      },
    );

    test('an unknown error object while polling: refused', () {
      fakeAsync((FakeAsync async) {
        final _Outcome outcome = failWith(
          async,
          statuses: <_Responder>[(_Request _) => _facebookError(42)],
        );
        expect(
          outcome.error,
          _failure(
            FacebookDeviceFailureReason.refused,
          ).having((FacebookDeviceFailure f) => f.errorSubcode, 'subcode', 42),
        );
      });
    });

    test('an error that is not an object (no codes): refused, not echoed', () {
      fakeAsync((FakeAsync async) {
        final _Outcome outcome = failWith(
          async,
          statuses: <_Responder>[
            (_Request _) =>
                _json(400, <String, Object?>{'error': 'Bad $_deviceCode'}),
          ],
        );
        expect(outcome.error, _failure(FacebookDeviceFailureReason.refused));
        _expectNoSecrets(outcome.error.toString());
        expect(outcome.error.toString(), isNot(contains('Bad')));
      });
    });

    test('an HTTP error without an error object: status, body not echoed', () {
      fakeAsync((FakeAsync async) {
        final _Outcome outcome = failWith(
          async,
          statuses: <_Responder>[
            (_Request _) => _text(502, '<html>bad gateway $_deviceCode</html>'),
          ],
        );
        expect(
          outcome.error,
          _failure(
            FacebookDeviceFailureReason.status,
          ).having((FacebookDeviceFailure f) => f.statusCode, 'status', 502),
        );
        expect(outcome.error.toString(), isNot(contains('bad gateway')));
        _expectNoSecrets(outcome.error.toString());
      });
    });

    test('a 200 that is not JSON, or not an object: response', () {
      for (final DeviceHttpResponse Function(_Request) reply
          in <DeviceHttpResponse Function(_Request)>[
            (_Request _) => _text(200, 'access_token=$_accessToken'),
            (_Request _) => _json(200, <Object?>[_accessToken]),
            (_Request _) => DeviceHttpResponse(
              statusCode: 200,
              body: Stream<List<int>>.value(<int>[0xff, 0xfe, 0x7b]),
            ),
          ]) {
        fakeAsync((FakeAsync async) {
          final _Outcome outcome = failWith(
            async,
            statuses: <_Responder>[reply],
          );
          expect(outcome.error, _failure(FacebookDeviceFailureReason.response));
          _expectNoSecrets(outcome.error.toString());
        });
      }
    });

    test('a 200 without an access token: response', () {
      fakeAsync((FakeAsync async) {
        final _Outcome outcome = failWith(
          async,
          statuses: <_Responder>[
            (_Request _) => _json(200, <String, Object?>{'access_token': ''}),
          ],
        );
        expect(outcome.error, _failure(FacebookDeviceFailureReason.response));
      });
    });

    test('a body larger than 64 KiB: response', () {
      fakeAsync((FakeAsync async) {
        final _Outcome outcome = failWith(
          async,
          login: (_Request _) => DeviceHttpResponse(
            statusCode: 200,
            body: Stream<List<int>>.fromIterable(<List<int>>[
              List<int>.filled(maxFacebookDeviceResponseBytes, 0x20),
              <int>[0x20],
            ]),
          ),
        );
        expect(outcome.error, _failure(FacebookDeviceFailureReason.response));
      });
    });

    test('an exception of the HTTP layer: network, its message not echoed', () {
      fakeAsync((FakeAsync async) {
        final _Outcome outcome = failWith(
          async,
          statuses: <_Responder>[
            (_Request _) => throw Exception('reset while sending $_deviceCode'),
          ],
        );
        expect(outcome.error, _failure(FacebookDeviceFailureReason.network));
        _expectNoSecrets(outcome.error.toString());
      });
    });

    test('an Error of the HTTP layer is rethrown as it is', () {
      fakeAsync((FakeAsync async) {
        final _Outcome outcome = failWith(
          async,
          login: (_Request _) => throw UnsupportedError('no HTTP here'),
        );
        expect(outcome.error, isA<UnsupportedError>());
      });
    });

    test('no answer within 30 seconds: network, the request aborted', () {
      fakeAsync((FakeAsync async) {
        final _FakeGraph graph = _FakeGraph(async, login: _hang);
        final _Outcome outcome = _start(_flow(graph), _Presenter());
        async.elapse(const Duration(seconds: 29));
        expect(outcome.done, isFalse);
        async.elapse(const Duration(seconds: 1));
        expect(outcome.error, _failure(FacebookDeviceFailureReason.network));
        expect(graph.requests.single.aborted, isTrue);
      });
    });

    test('a device/login answer the flow cannot trust: response, nothing shown', () {
      final List<_Responder> answers = <_Responder>[
        _login(verificationUri: 'http://www.facebook.com/device'),
        _login(verificationUri: 'javascript:alert(1)'),
        _login(verificationUri: 'https://user@www.facebook.com/device'),
        // A page that is not Facebook's: the person would type the code, and sign in, there.
        _login(verificationUri: 'https://evil.example/device'),
        _login(verificationUri: 'https://www.facebook.com.evil.example/device'),
        _login(verificationUri: 'https://evilfacebook.com/device'),
        // A host with a percent-encoded character stays as it is in a parsed Uri and ends with
        // .facebook.com; whatever decodes it opens evil.example.
        _login(verificationUri: 'https://evil.example%2F.facebook.com/device'),
        _login(verificationUri: 'https://evil.example%2f.facebook.com/device'),
        _login(verificationUri: 'https://evil.example%23.facebook.com/device'),
        _login(verificationUri: 'https://evil.example%3F@facebook.com/'),
        _login(verificationUri: 'https://www_x.facebook.com/device'),
        _login(verificationUri: 'https://[::1].facebook.com/device'),
        _login(verificationUri: r'https://evil.example\.facebook.com/device'),
        _login(verificationUri: 'https://facebook.com.:443@evil.example/'),
        _login(verificationUri: 'https://www.facebook.com:8443/device'),
        _login(verificationUri: 'https:///device'),
        // Control characters, a space or a letter outside ASCII: nothing of it is shown.
        _login(verificationUri: 'https://www.facebook.com/device\u001b[2J'),
        _login(verificationUri: 'https://www.facebook.com/device\r\nOpen x'),
        _login(verificationUri: 'https://www.facebook.com/\u0000device'),
        _login(verificationUri: 'https://www.facebook.com/device now'),
        _login(verificationUri: 'https://www.f\u0430cebook.com/device'),
        _login(verificationUri: 'https://www.facebook.com/\u202edevice'),
        _login(userCode: 'A1\u001b[2JNWZ9'),
        _login(userCode: ''),
        _login(expiresIn: 0),
        _login(interval: '5'),
        _login(interval: 61),
        _login(expiresIn: 3601),
        (_Request _) => _json(200, <String, Object?>{
          'user_code': _userCode,
          'verification_uri': 'https://www.facebook.com/device',
          'expires_in': 420,
        }),
      ];
      for (final _Responder answer in answers) {
        fakeAsync((FakeAsync async) {
          final _FakeGraph graph = _FakeGraph(async, login: answer);
          final _Presenter presenter = _Presenter();
          final _Outcome outcome = _start(_flow(graph), presenter);
          async.elapse(const Duration(minutes: 1));
          expect(outcome.error, _failure(FacebookDeviceFailureReason.response));
          expect(presenter.shown, isEmpty);
          expect(graph.polls, isEmpty);
        });
      }
    });
  });

  test('a verification URL on facebook.com or a subdomain of it is shown', () {
    for (final (String answered, String shown) in <(String, String)>[
      ('https://facebook.com/device', 'https://facebook.com/device'),
      ('https://m.facebook.com/device', 'https://m.facebook.com/device'),
      ('HTTPS://WWW.FACEBOOK.COM/device', 'https://www.facebook.com/device'),
      (
        'https://www.facebook.com:443/device?x=1',
        'https://www.facebook.com/device?x=1',
      ),
    ]) {
      fakeAsync((FakeAsync async) {
        final _FakeGraph graph = _FakeGraph(
          async,
          login: _login(verificationUri: answered),
        );
        final _Presenter presenter = _Presenter();
        final _Outcome outcome = _start(_flow(graph), presenter);
        async.elapse(const Duration(seconds: 6));
        expect(outcome.token, isNotNull, reason: answered);
        expect('${presenter.shown.single.verificationUri}', shown);
      });
    }
  });

  group('the app name', () {
    test('is on the code and in its text, with the caution', () {
      fakeAsync((FakeAsync async) {
        final _FakeGraph graph = _FakeGraph(async);
        final _Presenter presenter = _Presenter();
        final StringBuffer sink = StringBuffer();
        _start(_flow(graph, appName: 'Example Notes'), presenter);
        _start(
          _flow(graph, appName: 'Example Notes'),
          ConsolePresenter(sink: sink),
        );
        async.elapse(const Duration(seconds: 6));
        expect(presenter.shown.single.appName, 'Example Notes');
        expect(
          sink.toString(),
          'Open https://www.facebook.com/device on any device and enter the code $_userCode '
          'to sign in to Example Notes. ${DeviceCode.caution}\n',
        );
        expect(DeviceCode.caution, contains('only if you asked for it'));
      });
    });

    test('without one the code has none, and its text still has the caution', () {
      fakeAsync((FakeAsync async) {
        final _FakeGraph graph = _FakeGraph(async);
        final _Presenter presenter = _Presenter();
        _start(_flow(graph), presenter);
        async.elapse(const Duration(seconds: 6));
        expect(presenter.shown.single.appName, isNull);
        expect(
          '${presenter.shown.single}',
          'Open https://www.facebook.com/device on any device and enter the code $_userCode. '
              '${DeviceCode.caution}',
        );
      });
    });

    test('a name that could not be shown safely is refused, not echoed', () {
      for (final String name in <String>[
        '',
        '   ',
        'Example\u001b[2JNotes',
        'Example\nNotes',
        'Example\u0085Notes',
        'Example\u2028Notes',
        'Example\u202eNotes',
        'N' * 65,
      ]) {
        expect(
          () => FacebookDeviceFlow(
            clientAccessToken: _clientAccessToken,
            appName: name,
          ),
          throwsA(
            isA<ArgumentError>()
                .having((ArgumentError e) => e.name, 'name', 'appName')
                .having(
                  (ArgumentError e) =>
                      name.trim().isEmpty || !'$e'.contains(name),
                  'does not echo the value',
                  isTrue,
                ),
          ),
          reason: name.runes.toList().toString(),
        );
      }
      expect(
        FacebookDeviceFlow(
          clientAccessToken: _clientAccessToken,
          appName: 'N' * 64,
        ).appName,
        'N' * 64,
      );
      expect(
        FacebookDeviceFlow(
          clientAccessToken: _clientAccessToken,
          appName: 'Caf\u00e9 \u65e5\u672c',
        ).appName,
        'Caf\u00e9 \u65e5\u672c',
      );
    });
  });

  group('presenters', () {
    test('the console presenter writes the page and the user code only', () {
      fakeAsync((FakeAsync async) {
        final _FakeGraph graph = _FakeGraph(async);
        final StringBuffer sink = StringBuffer();
        final _Outcome outcome = _start(
          _flow(graph),
          ConsolePresenter(sink: sink),
        );
        async.elapse(const Duration(seconds: 6));
        expect(outcome.token, isNotNull);
        expect(
          sink.toString(),
          'Open https://www.facebook.com/device on any device and enter the code $_userCode. '
          '${DeviceCode.caution}\n',
        );
      });
    });

    test('without a presenter: the console of the environment', () {
      final FacebookDeviceFlow flow = FacebookDeviceFlow(
        clientAccessToken: _clientAccessToken,
      );
      const SecureEnvironment both = SecureEnvironment(
        operatingSystem: 'macos',
        hasTerminal: true,
      );
      expect(flow.choosePresenter(both), isA<ConsolePresenter>());
      const SecureEnvironment browserOnly = SecureEnvironment(
        operatingSystem: 'macos',
      );
      expect(
        () => flow.choosePresenter(browserOnly),
        throwsA(isA<SecureFlowNoPresenter>()),
      );
      final DeviceCodeCallbackPresenter app = DeviceCodeCallbackPresenter(
        (DeviceCode _) {},
      );
      expect(
        flow.choosePresenter(
          SecureEnvironment(
            operatingSystem: 'macos',
            registered: <SecurePresenter>[app],
          ),
        ),
        same(app),
      );
    });

    test(
      'a presenter that cannot show a code is refused before any request',
      () async {
        final List<Uri> sent = <Uri>[];
        final FacebookDeviceFlow flow = FacebookDeviceFlow(
          clientAccessToken: _clientAccessToken,
          post: (Uri url, Map<String, String> form, Future<void> abort) {
            sent.add(url);
            return Completer<DeviceHttpResponse>().future;
          },
        );
        await expectLater(
          flow.run(presenter: CallbackPresenter((Uri _) {})),
          throwsA(isA<SecureFlowRefused>()),
        );
        await expectLater(
          flow.run(presenter: const SystemBrowserPresenter()),
          throwsA(isA<SecureFlowRefused>()),
        );
        expect(sent, isEmpty);
      },
    );
  });

  group('the client token and the app secret', () {
    test(
      'a value without exactly one |, or of another shape, is refused unechoed',
      () {
        for (final String value in <String>[
          _clientToken, // a bare client token, or an app secret
          '',
          '|$_clientToken',
          '$_appId|',
          '$_appId|$_clientToken|extra',
          'my-app|$_clientToken',
          '$_appId|$_clientToken ',
          '$_appId|has space',
        ]) {
          expect(
            () => FacebookDeviceFlow(clientAccessToken: value),
            throwsA(
              isA<ArgumentError>()
                  .having(
                    (ArgumentError e) => e.name,
                    'name',
                    'clientAccessToken',
                  )
                  .having(
                    (ArgumentError e) => e.toString(),
                    'toString',
                    allOf(
                      isNot(contains(_clientToken)),
                      isNot(contains(_appId)),
                    ),
                  ),
            ),
            reason: 'value of length ${value.length}',
          );
        }
      },
    );

    test('scopes are permission names', () {
      for (final String scope in <String>[
        '',
        'email,public_profile',
        'a b',
        'E',
      ]) {
        expect(
          () => FacebookDeviceFlow(
            clientAccessToken: _clientAccessToken,
            scopes: <String>[scope],
          ),
          throwsArgumentError,
        );
      }
    });

    test('a bad scope is not echoed (a token pasted there by mistake)', () {
      for (final String pasted in <String>[_accessToken, _clientAccessToken]) {
        expect(
          () => FacebookDeviceFlow(
            clientAccessToken: _clientAccessToken,
            scopes: <String>['public_profile', pasted],
          ),
          throwsA(
            isA<ArgumentError>()
                .having((ArgumentError e) => e.name, 'name', 'scopes')
                .having((ArgumentError e) => e.invalidValue, 'value', isNull)
                .having(
                  (ArgumentError e) => '$e',
                  'text',
                  allOf(isNot(contains(pasted)), isNot(contains(_clientToken))),
                ),
          ),
        );
      }
    });

    test(
      'the identifier scan leaves out comments and strings, not interpolations',
      () {
        const String source = r"""
        // lineSecret
        /* block /* nestedSecret */ still */ int a;
        final String b = 'q$c ${d + 'e${f}'} \' g';
        final String h = r'raw $i ${j}';
        final String k = '''multi " l
        ${m}''';
        void n({required String o}) => {p: 1};
      """;
        expect(_identifiers(source), <String>[
          'int',
          'a',
          'final',
          'String',
          'b',
          'd',
          'f',
          'final',
          'String',
          'h', //
          'final',
          'String',
          'k',
          'm',
          'void',
          'n',
          'required',
          'String',
          'o',
          'p',
        ]);
        expect(() => _identifiers('a }'), throwsStateError);
        expect(() => _identifiers("'open"), throwsStateError);
        expect(() => _identifiers('/* open'), throwsStateError);
      },
    );

    test(
      'no API of secure_flow takes a secret, and the flow takes one token string',
      () async {
        // Every identifier in the code of lib/ (comments and string literals left out): the names
        // of declarations, parameters and function types, public or private, so that a secret
        // parameter added anywhere fails here.
        final Uri library = (await Isolate.resolvePackageUri(
          Uri.parse('package:secure_flow/secure_flow.dart'),
        ))!;
        final List<File> files = <File>[
          for (final FileSystemEntity entity in Directory.fromUri(
            library.resolve('.'),
          ).listSync(recursive: true))
            if (entity is File && entity.path.endsWith('.dart')) entity,
        ];
        expect(files.length, greaterThan(10));
        final List<String> names = <String>[
          for (final File file in files)
            ..._identifiers(file.readAsStringSync()),
        ];
        // The scan reaches constructors, methods and the parameters of a typedef.
        expect(
          names,
          containsAll(<String>[
            'clientAccessToken',
            'scopes',
            'post',
            'presentDirectlyUntil',
            'abandoned',
            'form',
          ]),
        );
        expect(
          names.where((String n) => n.toLowerCase().contains('secret')),
          isEmpty,
        );

        // The constructor of the flow is exactly this: two strings, the client access token and
        // the app's name for the person (shown next to the code, not a credential). A parameter
        // added, removed or retyped changes the type of the tear-off and fails here: the two
        // function types are each a subtype of the other.
        expect(FacebookDeviceFlow.new, isA<_FlowConstructor>());
        expect(_isSupertypeOf(FacebookDeviceFlow.new), isTrue);
      },
    );

    test('no token material in a presenter call, an error or a toString', () {
      fakeAsync((FakeAsync async) {
        final _FakeGraph graph = _FakeGraph(
          async,
          statuses: <_Responder>[_pending, _slowDown, _granted],
        );
        final _Presenter presenter = _Presenter();
        final FacebookDeviceFlow flow = _flow(graph);
        final _Outcome outcome = _start(flow, presenter);
        async.elapse(const Duration(minutes: 1));
        final DeviceCode code = presenter.shown.single;
        for (final String text in <String>[
          flow.toString(),
          code.toString(),
          code.userCode,
          code.verificationUri.toString(),
          outcome.token.toString(),
        ]) {
          _expectNoSecrets(text);
        }
      });
    });
  });
}
