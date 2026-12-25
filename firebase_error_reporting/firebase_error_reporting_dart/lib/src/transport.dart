import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';

import 'loopback.dart';
import 'model.dart';
import 'wire.dart';
import 'stdout_io.dart'
    if (dart.library.js_interop) 'stdout_web.dart'
    as output;

/// How an `ErrorReporter` delivers events.
///
/// * [ErrorReportingTransport.directWithApiKey]: straight to `projects.events.report`, with the API key of the
///   Firebase options. For apps in users' hands.
/// * [ErrorReportingTransport.relay]: to a server you run, which checks the request and forwards it to Error
///   Reporting with its own service account. For an app that wants App Check or sign-in in front of the reports.
/// * [ErrorReportingTransport.directWithCredentials]: straight to `projects.events.report`, with OAuth credentials
///   (a service account, Application Default Credentials). For servers, jobs and internal tools.
/// * [ErrorReportingTransport.structuredLog]: one JSON line per event on standard output, for a program on Cloud
///   Run, Cloud Run functions, GKE or App Engine, whose logging agent passes the lines to Cloud Logging and Error
///   Reporting. No network and no credential.
///
/// Implement it to send events somewhere else, or to fake delivery in a test: [send] gets each event with a
/// [TransportContext] and answers with a [SendResult], which decides what the reporter's queue does next.
/// [TransportContext.reportedErrorEvent] builds the API's JSON for an event. Only the built-in [ErrorReportingTransport.structuredLog]
/// transport makes `recordError` complete after the event is written; a transport of your own, even one that wraps
/// it, is sent to after the send delay like the others.
abstract interface class ErrorReportingTransport {
  /// Posts each event, as the JSON of a `ReportedErrorEvent`, to [url].
  ///
  /// The request carries the App Check token of `app.appCheckProvider` in `X-Firebase-AppCheck` and, when the
  /// user who was signed in as the error was recorded still is, the ID token of `app.authProvider` as
  /// `Authorization: Bearer`. [url] must be https, or http to a loopback host for development; anything else
  /// throws an [ArgumentError], because the events and tokens would travel in clear text.
  ///
  /// **A report never goes with another user's ID token.** The reporter keeps, with each queued event, the
  /// `uid` that `app.authProvider` answered when the error was recorded (in the store too, next to the event and
  /// never in the body sent). The token is added only when the provider answers that same `uid` right before
  /// and right after it gives the token, and the token, when it is a Firebase ID token, names that user.
  /// Otherwise the report goes without `Authorization`: one recorded for a user who signed out or was replaced
  /// by another, one recorded while nobody was signed in, and one from a store written by a version that kept no
  /// user. A provider whose `uid` is null (one without users) authenticates no report.
  ///
  /// A relay that asks for sign-in answers such a report with 401 or 403. When the report went without a token
  /// because the user signed in now is not the one it was recorded for, **it is then dropped** instead of pausing
  /// the queue, so the reports behind it are not held up: the same request would be refused again for as long as
  /// that user stays away. What is lost is a report whose user left before it was sent, on a relay that takes no
  /// anonymous reports (or that refused it for another reason, such as an App Check token, at that moment).
  /// Every other 401 or 403 pauses the queue for five minutes, as before.
  ///
  /// For an app that wants App Check or sign-in in front of its reports; otherwise use
  /// [ErrorReportingTransport.directWithApiKey]. The relay must check the tokens, cap the size, limit the rate per App Check token or user, set
  /// `serviceContext` from a list it trusts rather than from the body, and forward the event to
  /// `events:report` with a service account that has the Error Reporting Writer role and nothing else.
  factory ErrorReportingTransport.relay(Uri url) = RelayTransport;

  /// Calls `https://clouderrorreporting.googleapis.com/v1beta1/projects/<project id>/events:report`, the
  /// project being the `projectId` of the app's options.
  ///
  /// With [credentials]: a provider of OAuth access tokens with the scope
  ///   `https://www.googleapis.com/auth/cloud-platform`, for an account with the Error Reporting Writer role,
  ///   such as `OAuthTokenProvider.serviceAccount(key, scopes: [...])` of `firebase_auth_providers_dart`. On
  ///   HTTP 401 the reporter asks it for a new token once.
  /// Never put a service account key in an app. [ErrorReportingTransport.directWithApiKey] takes an API key
  /// instead.
  factory ErrorReportingTransport.directWithCredentials(
    AuthTokenProvider credentials,
  ) => DirectTransport(credentials: credentials);

  /// Calls the same endpoint as [ErrorReportingTransport.directWithCredentials] with [apiKey], sent as the `key`
  /// query parameter. In an app in users' hands, pass the key of its Firebase options (`app.options.apiKey`), after
  /// adding the Error Reporting API to the key's allowed APIs. Whoever takes the key from the app can send reports
  /// into the project, and nothing else if the key is restricted to the APIs the app needs. They cannot read the
  /// reports. With the key of the app's options, the headers that name the app to a key limited to it
  /// (`FirebaseOptions.apiKeyHeaders`) are sent too. Throws an [ArgumentError] for a value that cannot be an API key.
  factory ErrorReportingTransport.directWithApiKey(String apiKey) {
    if (apiKey.isEmpty || apiKey.contains(RegExp(r'[^A-Za-z0-9_\-]'))) {
      // The key is not quoted: it is a credential.
      throw ArgumentError(
        'The API key is empty or has characters an API key does not have.',
      );
    }
    return DirectTransport(apiKey: apiKey);
  }

  /// Writes each event as one line of JSON to [sink] (standard output by default), in the structured-logging
  /// format of Cloud Logging, with the `@type` of a `ReportedErrorEvent` so that Error Reporting takes it.
  ///
  /// The line reaches Error Reporting **only where a logging agent reads standard output** and passes it to Cloud
  /// Logging: Cloud Run, Cloud Run functions, Google Kubernetes Engine, App Engine, or a Compute Engine VM with
  /// the Ops Agent set to parse JSON. Elsewhere it is a line on standard output and nothing more. The program
  /// needs no credential; the platform's agent writes with its own.
  ///
  /// The line holds `severity` (`ERROR`, or `CRITICAL` for a fatal error), `message` (the formatted error and
  /// stack), `@type`, `eventTime`, `serviceContext` and `context` (user, request, location), `time` (so an event
  /// written late keeps its time), `logging.googleapis.com/trace`, `spanId` and `trace_sampled` when the event has
  /// a [TraceContext], and `logging.googleapis.com/labels` when [labels] is not empty. The trace is named in
  /// [traceProjectId], by default the `projectId` of the app's options; without either, the trace fields are left
  /// out. Set it when the program runs in another project than the Firebase app's.
  ///
  /// Events go through the reporter's queue like those of the other transports, but without the send delay, and
  /// `recordError` completes only once the line is written, so `await reporter.recordError(..., fatal: true)`
  /// followed by `exit(1)` loses nothing. With a file store in a directory that outlives the process (a VM, a
  /// volume), a queue left by a process that crashed is written, in order, when the next reporter on that store
  /// starts. On Cloud Run and Cloud Run functions the files of an instance do not outlive it, so the queue lives
  /// as long as the process.
  ///
  /// [sink] takes any [StringSink]. `stdout` and `stderr` are written synchronously and never flushed, so the
  /// program's own writes to them keep working; another `IOSink` is flushed after each line, and a write or flush
  /// that fails is retried with the backoff like a network error. Throws an [UnsupportedError] on the web.
  factory ErrorReportingTransport.structuredLog({
    StringSink? sink,
    Map<String, String> labels = const <String, String>{},
    String? traceProjectId,
  }) {
    if (!output.structuredLogSupported) {
      throw UnsupportedError(
        'ErrorReportingTransport.structuredLog is not available on the web: a browser has no standard output '
        'that a logging agent reads.',
      );
    }
    return StructuredLogTransport(
      sink ?? output.standardOutput(),
      labels: labels,
      traceProjectId: traceProjectId,
    );
  }

  /// Sends [event] once and says how it went. Must not throw: an exception counts as a [RetryLater].
  ///
  /// Check [TransportContext.wanted] right before the event leaves (after slow steps such as fetching a token),
  /// and answer [Cancelled] without sending when it is false.
  Future<SendResult> send(ErrorEvent event, TransportContext context);
}

/// What a transport gets with each event: the app, the HTTP client and the `serviceContext` of the reporter.
@immutable
final class TransportContext {
  /// A context. The reporter makes one for each attempt; [proceed] answers [wanted].
  ///
  /// The relay transport adds an ID token only with a context the reporter made, which knows the user the event
  /// was recorded for; with a context made here it sends none.
  const TransportContext({
    required this.app,
    required this.client,
    required this.service,
    this.version,
    bool Function()? proceed,
  }) : _proceed = proceed,
       _authUid = null;

  const TransportContext._recorded({
    required this.app,
    required this.client,
    required this.service,
    required this.version,
    required bool Function() proceed,
    required String? authUid,
  }) : _proceed = proceed,
       _authUid = authUid;

  /// The app of the reporter: its options and its App Check and auth providers.
  final FirebaseApp app;

  /// The client to send with. The reporter owns it; do not close it.
  final http.Client client;

  /// The `serviceContext.service`.
  final String service;

  /// The `serviceContext.version`, or null.
  final String? version;

  final bool Function()? _proceed;

  /// The Firebase user who was signed in when the event of this attempt was recorded; null for nobody and when
  /// it is not known.
  final String? _authUid;

  /// Whether the reporter still wants the event now: false once it was closed or collection was turned off. Ask
  /// it right before the event leaves.
  bool get wanted => _proceed?.call() ?? true;

  /// The `ReportedErrorEvent` JSON of [event] for this reporter's `serviceContext`, as `events:report` takes it:
  /// the body a transport of your own sends to the API or to a relay. The request's URL and referrer are without
  /// their query, fragment and user info, and left out when longer than 2,048 characters.
  Map<String, Object?> reportedErrorEvent(ErrorEvent event) =>
      reportJson(event, service: service, version: version);
}

/// The outcome of one attempt at sending an event, which decides what the reporter's queue does next.
sealed class SendResult {
  const SendResult();
}

/// The server took the event: it leaves the queue.
final class Delivered extends SendResult {
  /// The result of a 2xx answer.
  const Delivered();
}

/// The attempt failed for a reason that may pass: the event stays first in the queue, and the queue waits for the
/// backoff (at least [after], when given). After ten failed attempts in a row the event is dropped.
final class RetryLater extends SendResult {
  /// A failure with the wait the server asked for ([after]), if any, and a short [reason] for the log.
  const RetryLater(this.reason, {this.after});

  /// What happened, without tokens or keys.
  final String reason;

  /// The `Retry-After` of the answer, or the pause the transport asks for, capped at an hour.
  final Duration? after;

  @override
  bool operator ==(Object other) =>
      other is RetryLater && other.reason == reason && other.after == after;

  @override
  int get hashCode => Object.hash(reason, after);

  @override
  String toString() =>
      'RetryLater($reason${after == null ? '' : ', after: $after'})';
}

/// The server refused the event: sending it again would fail the same way, so it leaves the queue.
final class Dropped extends SendResult {
  /// A refusal with its [status] (0 when the event never left) and the start of the answer ([body]).
  const Dropped(this.status, this.body);

  /// The HTTP status, or 0.
  final int status;

  /// The start of the answer, at most 64 KiB, with the credentials of the request removed.
  final String body;

  @override
  bool operator ==(Object other) =>
      other is Dropped && other.status == status && other.body == body;

  @override
  int get hashCode => Object.hash(status, body);

  @override
  String toString() => 'Dropped(HTTP $status)';
}

/// Nothing was sent: the reporter no longer wanted the event when it was about to go out. The queue stops.
final class Cancelled extends SendResult {
  /// The result when [TransportContext.wanted] was false.
  const Cancelled();
}

/// The transports of this package: they build the `ReportedErrorEvent` JSON and send it.
@internal
abstract base class BuiltInTransport implements ErrorReportingTransport {
  /// A transport.
  const BuiltInTransport();

  @override
  Future<SendResult> send(ErrorEvent event, TransportContext context) =>
      sendBody(
        context.client,
        context.app,
        context.reportedErrorEvent(event),
        proceed: () => context.wanted,
        event: event,
        authUid: context._authUid,
      );

  /// Sends [body], the JSON of [event], once. Never throws. [proceed] is asked right before the request goes out
  /// (after the tokens were fetched); when it answers false nothing is sent and the result is [Cancelled].
  /// [authUid] is the Firebase user who was signed in when [event] was recorded, null for nobody and when it is
  /// not known: only the relay reads it, to decide whether the ID token may go with the event.
  Future<SendResult> sendBody(
    http.Client client,
    FirebaseApp app,
    Map<String, Object?> body, {
    bool Function()? proceed,
    ErrorEvent? event,
    String? authUid,
  });
}

/// The context of one attempt at an event recorded while [authUid] was signed in (null for nobody and when it
/// is not known).
@internal
TransportContext contextOfAttempt({
  required FirebaseApp app,
  required http.Client client,
  required String service,
  required String? version,
  required bool Function() proceed,
  required String? authUid,
}) => TransportContext._recorded(
  app: app,
  client: client,
  service: service,
  version: version,
  proceed: proceed,
  authUid: authUid,
);

/// The most of an answer that is read.
@internal
const int maxResponseBytes = 64 * 1024;

/// How long one request may take, from sending to the end of the answer.
@internal
const Duration requestTimeout = Duration(seconds: 30);

/// How long a token provider may take.
@internal
const Duration tokenTimeout = Duration(seconds: 10);

/// How long the queue pauses when the relay refuses the tokens (401 or 403).
@internal
const Duration relayRefusalPause = Duration(minutes: 5);

/// Whether tokens may travel to [url]: over https, or to a loopback host.
@internal
bool mayCarryTokens(Uri url) {
  if (url.scheme == 'https') {
    return true;
  }
  if (url.scheme != 'http') {
    return false;
  }
  return isLoopbackHost(url.host);
}

/// Whether [value] may go into a header: printable ASCII without spaces (tokens and keys have none).
bool _isHeaderSafe(String value) =>
    value.isNotEmpty && RegExp(r'^[\x21-\x7e]+$').hasMatch(value);

/// A token from a provider: the token, null when there is none to send, or a [RetryLater] when the provider
/// failed.
typedef _Token = ({String? token, RetryLater? failure});

/// The ID token for one event, as a [_Token]. `withheld` says that no token goes with the event because the user
/// signed in now is not the one it was recorded for.
typedef _IdToken = ({String? token, RetryLater? failure, bool withheld});

/// The relay transport.
@internal
final class RelayTransport extends BuiltInTransport {
  /// A relay at [url].
  RelayTransport(this.url) {
    if (!mayCarryTokens(url) || url.host.isEmpty) {
      throw ArgumentError(
        'The relay URL must be https, or http to a loopback host; it was ${url.scheme}.',
      );
    }
  }

  /// Where events go.
  final Uri url;

  @override
  Future<SendResult> sendBody(
    http.Client client,
    FirebaseApp app,
    Map<String, Object?> body, {
    bool Function()? proceed,
    ErrorEvent? event,
    String? authUid,
  }) async {
    final Map<String, String> headers = <String, String>{};
    final _Token appCheck = await _appCheckToken(app);
    if (appCheck.failure != null) {
      return appCheck.failure!;
    }
    if (appCheck.token != null) {
      headers['x-firebase-appcheck'] = appCheck.token!;
    }
    final _IdToken idToken = await _idToken(app, authUid);
    if (idToken.failure != null) {
      return idToken.failure!;
    }
    if (idToken.token != null) {
      headers['authorization'] = 'Bearer ${idToken.token}';
    }
    if (proceed != null && !proceed()) {
      return const Cancelled();
    }
    final SendResult result = await _post(client, url, headers, body);
    if (result is Dropped && (result.status == 401 || result.status == 403)) {
      if (idToken.withheld) {
        // The event went without an ID token because its user is not the one signed in now, and the relay wants
        // one. It would be refused again for as long as that user stays away, and the events behind it wait
        // meanwhile: it is dropped. The answer is not quoted: it says nothing more.
        return Dropped(
          result.status,
          'the relay refused a report sent without an ID token, because the user signed in is not the one '
          'it was recorded for',
        );
      }
      // The relay refused the tokens: that may pass (a provider that recovers, a relay being fixed), so the
      // queue pauses instead of dropping every event in turn.
      return RetryLater(
        'the relay refused the request (HTTP ${result.status})',
        after: relayRefusalPause,
      );
    }
    return result;
  }

  static Future<_Token> _appCheckToken(FirebaseApp app) async {
    final AppCheckTokenProvider? provider = app.appCheckProvider;
    if (provider == null) {
      return (token: null, failure: null);
    }
    try {
      final AppCheckTokenResult result = await provider
          .getToken(forceRefresh: false)
          .timeout(tokenTimeout);
      return _checked(result.token, 'App Check');
    } on Object catch (error) {
      // A configured App Check that fails: the relay would refuse the request, so try again later.
      return (
        token: null,
        failure: RetryLater(
          'the App Check token failed (${error.runtimeType})',
        ),
      );
    }
  }

  /// The ID token of [owner], the user the event was recorded for: only when the provider answers that uid
  /// both right before the token is asked for and at once after it came. An event of nobody ([owner] null)
  /// gets none, whoever is signed in now.
  static Future<_IdToken> _idToken(FirebaseApp app, String? owner) async {
    final AuthTokenProvider provider = app.authProvider;
    if (identical(provider, app)) {
      // The app is its own provider when none was set: nobody can be signed in.
      return (token: null, failure: null, withheld: owner != null);
    }
    // Before the token is asked for too: the provider may choose the token now, and the user be back by the
    // time it answers.
    final String? before = _uidOf(provider);
    if (owner == null || before != owner) {
      return (token: null, failure: null, withheld: before != owner);
    }
    try {
      final (String, bool) result = await provider
          .getAccessToken(forceRefresh: false)
          // At once after the token, before any other code runs: whether it is the owner's.
          .then(
            (IdTokenResult result) =>
                (result.token, _isTokenOf(provider, result, owner)),
          )
          .timeout(tokenTimeout);
      if (!result.$2) {
        return (token: null, failure: null, withheld: true);
      }
      final _Token checked = _checked(result.$1, 'ID');
      return (token: checked.token, failure: checked.failure, withheld: false);
    } on FirebaseNoSignedInUserException {
      return (token: null, failure: null, withheld: _uidOf(provider) != owner);
    } on FirebaseApiNotAvailableException {
      return (token: null, failure: null, withheld: _uidOf(provider) != owner);
    } on Object catch (error) {
      return (
        token: null,
        failure: RetryLater('the ID token failed (${error.runtimeType})'),
        withheld: false,
      );
    }
  }

  /// The uid of [provider], null when it is null or empty or cannot be read.
  static String? _uidOf(AuthTokenProvider provider) {
    try {
      final String? uid = provider.uid;
      return uid == null || uid.isEmpty ? null : uid;
    } on Object {
      return null;
    }
  }

  /// Whether [token], which [provider] just gave, is of [owner]: the provider answers that uid now, and a
  /// Firebase ID token names it as its `sub` (a user who came and went inside `getAccessToken` shows only
  /// there).
  static bool _isTokenOf(
    AuthTokenProvider provider,
    IdTokenResult token,
    String owner,
  ) {
    if (_uidOf(provider) != owner) {
      return false;
    }
    final Map<String, dynamic> claims = token.claims;
    final Object? sub = claims['sub'];
    return claims['firebase'] == null || sub is! String || sub == owner;
  }

  static _Token _checked(String token, String kind) {
    if (token.isEmpty) {
      return (token: null, failure: null);
    }
    if (!_isHeaderSafe(token)) {
      return (
        token: null,
        failure: RetryLater(
          'the $kind token has characters a header cannot hold',
        ),
      );
    }
    return (token: token, failure: null);
  }
}

/// The direct transport.
@internal
final class DirectTransport extends BuiltInTransport {
  /// A transport with [credentials] or [apiKey].
  const DirectTransport({this.credentials, this.apiKey});

  /// The OAuth token provider, or null with an API key.
  final AuthTokenProvider? credentials;

  /// The API key, or null with credentials.
  final String? apiKey;

  /// The endpoint of [projectId].
  Uri endpoint(String projectId) => Uri.https(
    'clouderrorreporting.googleapis.com',
    '/v1beta1/projects/$projectId/events:report',
    apiKey == null ? null : <String, String>{'key': apiKey!},
  );

  @override
  Future<SendResult> sendBody(
    http.Client client,
    FirebaseApp app,
    Map<String, Object?> body, {
    bool Function()? proceed,
    ErrorEvent? event,
    String? authUid,
  }) async {
    final String projectId = app.options.projectId ?? '';
    final Uri url = endpoint(projectId);
    final AuthTokenProvider? provider = credentials;
    if (provider == null) {
      if (proceed != null && !proceed()) {
        return const Cancelled();
      }
      return _post(
        client,
        url,
        // So that an API key limited to the app works; the app's identity goes with its own key only.
        apiKey == app.options.apiKey
            ? app.options.apiKeyHeaders
            : const <String, String>{},
        body,
        secrets: <String>[apiKey!],
        quoteAnswer: false,
      );
    }
    for (bool refresh = false; ; refresh = true) {
      final String token;
      try {
        token =
            (await provider
                    .getAccessToken(forceRefresh: refresh)
                    .timeout(tokenTimeout))
                .token;
      } on Object catch (error) {
        // The provider's message may quote what it was given; only the type.
        return RetryLater('the credentials failed (${error.runtimeType})');
      }
      if (!_isHeaderSafe(token)) {
        return const RetryLater(
          'the credentials gave an empty token, or one a header cannot hold',
        );
      }
      if (proceed != null && !proceed()) {
        return const Cancelled();
      }
      final SendResult result = await _post(client, url, <String, String>{
        'authorization': 'Bearer $token',
      }, body);
      if (result is Dropped && result.status == 401 && !refresh) {
        continue;
      }
      return result;
    }
  }
}

/// The structured-log transport.
@internal
final class StructuredLogTransport extends BuiltInTransport {
  /// A transport that writes to [sink].
  StructuredLogTransport(
    this.sink, {
    Map<String, String> labels = const <String, String>{},
    this.traceProjectId,
  }) : labels = Map<String, String>.unmodifiable(labels),
       super() {
    final String? project = traceProjectId;
    if (project != null &&
        !RegExp(r'^[a-z][a-z0-9.:\-]{3,62}$').hasMatch(project)) {
      throw ArgumentError.value(
        project,
        'traceProjectId',
        'is not a Google Cloud project id',
      );
    }
  }

  /// The project the trace fields name, or null for the app's `projectId`.
  final String? traceProjectId;

  /// Where the lines go.
  final StringSink sink;

  /// The `logging.googleapis.com/labels` of every line.
  final Map<String, String> labels;

  /// The `@type` that makes Error Reporting take a log entry as a `ReportedErrorEvent`.
  static const String reportedErrorEventType =
      'type.googleapis.com/google.devtools.clouderrorreporting.v1beta1.ReportedErrorEvent';

  /// How long a flush of [sink] may take.
  static const Duration flushTimeout = Duration(seconds: 5);

  /// The line for [body], the `ReportedErrorEvent` of [event], as a JSON object.
  Map<String, Object?> line(
    Map<String, Object?> body,
    ErrorEvent? event,
    String? projectId,
  ) {
    final TraceContext? trace = event?.trace;
    final bool linked =
        trace != null && projectId != null && projectId.isNotEmpty;
    return <String, Object?>{
      'severity': event != null && event.fatal ? 'CRITICAL' : 'ERROR',
      'message': body['message'],
      '@type': reportedErrorEventType,
      'eventTime': ?body['eventTime'],
      'serviceContext': ?body['serviceContext'],
      'context': ?body['context'],
      'time': ?body['eventTime'],
      if (linked)
        'logging.googleapis.com/trace':
            'projects/$projectId/traces/${trace.traceId}',
      if (linked && trace.spanId != null)
        'logging.googleapis.com/spanId': trace.spanId,
      if (linked && trace.sampled != null)
        'logging.googleapis.com/trace_sampled': trace.sampled,
      if (labels.isNotEmpty) 'logging.googleapis.com/labels': labels,
    };
  }

  @override
  Future<SendResult> sendBody(
    http.Client client,
    FirebaseApp app,
    Map<String, Object?> body, {
    bool Function()? proceed,
    ErrorEvent? event,
    String? authUid,
  }) async {
    final String text;
    try {
      // jsonEncode escapes line breaks, so the event is one line whatever its message holds.
      text = jsonEncode(
        line(body, event, traceProjectId ?? app.options.projectId),
      );
    } on Object catch (error) {
      return Dropped(
        0,
        'the event could not be encoded (${error.runtimeType})',
      );
    }
    if (proceed != null && !proceed()) {
      return const Cancelled();
    }
    try {
      sink.writeln(text);
    } on Object catch (error) {
      return RetryLater('writing the log line failed (${error.runtimeType})');
    }
    final Object? failure = await output.flushSink(sink, flushTimeout);
    if (failure != null) {
      return RetryLater('writing the log line failed (${failure.runtimeType})');
    }
    return const Delivered();
  }
}

/// Posts [body] to [url] with [headers], within [requestTimeout] from the start to the end of the answer. The
/// request is aborted at the deadline. The values of [headers] and [secrets] are removed from the body of a
/// refusal before it is returned.
Future<SendResult> _post(
  http.Client client,
  Uri url,
  Map<String, String> headers,
  Map<String, Object?> body, {
  List<String> secrets = const <String>[],
  bool quoteAnswer = true,
}) async {
  final List<int> bytes;
  try {
    bytes = utf8.encode(jsonEncode(body));
  } on Object catch (error) {
    // A value JSON cannot hold (a non-finite number from a store, say): it can never be sent.
    return Dropped(0, 'the event could not be encoded (${error.runtimeType})');
  }
  final Completer<void> abort = Completer<void>();
  final Timer deadline = Timer(requestTimeout, () {
    if (!abort.isCompleted) {
      abort.complete();
    }
  });
  try {
    final http.AbortableRequest request =
        http.AbortableRequest('POST', url, abortTrigger: abort.future)
          ..followRedirects = false
          ..headers.addAll(headers)
          ..headers['content-type'] = 'application/json; charset=utf-8'
          ..bodyBytes = bytes;
    final http.StreamedResponse response;
    try {
      response = await client.send(request).timeout(requestTimeout);
    } on TimeoutException {
      return const RetryLater('no answer in time');
    } on Object catch (error) {
      // The message of a client error can quote the URL, which may hold the key.
      return RetryLater('the request failed (${error.runtimeType})');
    }
    final String text = await _read(response, abort.future);
    final int status = response.statusCode;
    if (status >= 200 && status < 300) {
      return const Delivered();
    }
    if (status == 408 || status == 429 || status >= 500) {
      return RetryLater(
        'HTTP $status',
        after: _retryAfter(response.headers['retry-after']),
      );
    }
    return Dropped(
      status,
      // The answer may quote the app's identity, in a spelling [_redact] does not find.
      !quoteAnswer && headers.isNotEmpty
          ? 'the answer is not shown: it may name the app'
          : _redact(text, <String>[...headers.values, ...secrets]),
    );
  } finally {
    deadline.cancel();
  }
}

/// [text] without control characters, with each run covered by an occurrence of a secret replaced by one
/// `<redacted>`.
///
/// The secrets are each of [secrets] and each whitespace-separated part of one (the bare token of
/// `Bearer <token>`), as written and percent-decoded, of eight characters or more. Every occurrence of every
/// secret is covered, also where occurrences overlap: the covered ranges are marked first and replaced after.
/// Control characters are removed from the text and the secrets before matching, so they cannot split a secret so
/// that it escapes the match.
///
/// The algorithm of `_redact` in `firebase_core/_firebase_transport_dart/lib/src/http_rules.dart`, which this
/// package does not depend on; a fix to one copy must be made in the other.
String _redact(String text, List<String> secrets) {
  final Set<String> forms = <String>{};
  for (final String secret in secrets) {
    _addForms(forms, secret);
    for (final String part in secret.split(_whitespace)) {
      _addForms(forms, part);
    }
  }
  final String plain = _withoutControls(text);
  final List<bool> covered = List<bool>.filled(plain.length, false);
  for (final String secret in forms) {
    int start = plain.indexOf(secret);
    while (start >= 0) {
      covered.fillRange(start, start + secret.length, true);
      start = plain.indexOf(secret, start + 1);
    }
  }
  final StringBuffer buffer = StringBuffer();
  for (int index = 0; index < plain.length; index++) {
    if (!covered[index]) {
      buffer.writeCharCode(plain.codeUnitAt(index));
    } else if (index == 0 || !covered[index - 1]) {
      buffer.write('<redacted>');
    }
  }
  return buffer.toString();
}

/// The shortest secret [_redact] removes: shorter text is too likely to be ordinary words of the answer.
const int _minSecretLength = 8;

final RegExp _whitespace = RegExp(r'\s+');

/// Adds [text] as written and percent-decoded, without control characters, to [forms]; each form only when it has
/// at least [_minSecretLength] characters.
void _addForms(Set<String> forms, String text) {
  final List<String> decoded = <String>[text];
  try {
    decoded
      ..add(Uri.decodeFull(text))
      ..add(Uri.decodeQueryComponent(text));
  } on ArgumentError {
    // Malformed percent-encoding: only the forms decoded so far can appear.
  } on FormatException {
    // Percent-encoding of bytes that are not UTF-8: only the forms decoded so far can appear.
  }
  for (final String form in decoded) {
    final String plain = _withoutControls(form);
    if (plain.length >= _minSecretLength) {
      forms.add(plain);
    }
  }
}

bool _isControl(int rune) => rune < 0x20 || (rune >= 0x7f && rune <= 0x9f);

String _withoutControls(String text) =>
    String.fromCharCodes(text.runes.where((int rune) => !_isControl(rune)));

Future<String> _read(http.StreamedResponse response, Future<void> abort) async {
  final BytesBuilder builder = BytesBuilder(copy: false);
  final Completer<void> done = Completer<void>();
  void finish() {
    if (!done.isCompleted) {
      done.complete();
    }
  }

  late final StreamSubscription<List<int>> subscription;
  subscription = response.stream.listen(
    (List<int> chunk) {
      final int room = maxResponseBytes - builder.length;
      if (chunk.length >= room) {
        builder.add(chunk.sublist(0, room));
        subscription.cancel();
        finish();
        return;
      }
      builder.add(chunk);
    },
    onDone: finish,
    // Keep what arrived: the status is what matters.
    onError: (Object _) => finish(),
    cancelOnError: true,
  );
  unawaited(
    abort.then((_) {
      subscription.cancel();
      finish();
    }),
  );
  await done.future;
  return utf8.decode(builder.takeBytes(), allowMalformed: true);
}

Duration? _retryAfter(String? value) {
  final int? seconds = value == null ? null : int.tryParse(value.trim());
  if (seconds == null || seconds < 0) {
    return null;
  }
  return Duration(seconds: seconds > 3600 ? 3600 : seconds);
}
