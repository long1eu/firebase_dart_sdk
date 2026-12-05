// Copyright 2021 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//      http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import 'dart:async';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_app_dart/internal.dart';

/// An App Check token fetched for one request, with the source it came from, so that the caller can check with
/// [FirebaseAppCheckTokenProvider.isCurrent] that the source is still the one to use right before it sends the token.
class AppCheckHeader {
  /// A token for the header; [source] is the provider read from the app's slot, or null when the token is not tied
  /// to the slot (an explicit provider).
  const AppCheckHeader(this.value, {this.source});

  /// The value of the `x-firebase-appcheck` header.
  final String value;

  /// The provider of the app's slot the token came from; null for an explicit provider.
  final AppCheckTokenProvider? source;

  @override
  String toString() => 'AppCheckHeader(<redacted>)';
}

/// Gets the App Check token for the `x-firebase-appcheck` header of one request.
///
/// The source of the token is resolved at each [fetch], never kept:
/// 1. the explicit provider given to the constructor, when there is one: it wins and is never re-read;
/// 2. otherwise `appCheckProvider` of the [FirebaseApp] object this wrapper was made with. Only that object's slot is
///    read; an app is never looked up by name, so a new app under the same name is never asked.
///
/// No header is sent, and no provider is called, when there is no source, when the app was deleted, when the app's
/// provider outlived its host (`appCheckProviderOutlivedHost`), or after [close]. The provider call is bounded by
/// [providerWait]; a provider that did not answer in time is not asked again for [stuckProviderPause] or until it
/// answers. A token whose source changed, whose host is gone, or whose app was deleted while it was being fetched is
/// dropped, and the caller checks the same again with [isCurrent] right before it sends. A token failure never fails
/// the request: enforcement is the backend's.
class FirebaseAppCheckTokenProvider {
  /// Creates the wrapper of a Firestore instance: [explicit] is the provider the caller passed to the instance (null
  /// when none), [app] the app object the instance was made for. With neither, [fetch] always answers null.
  FirebaseAppCheckTokenProvider(
    AppCheckTokenProvider? explicit, {
    FirebaseApp? app,
  }) : _explicit = explicit,
       _app = app;

  /// How long one provider call may take before the request is sent without the header:
  /// [AppCheckTokenProvider.responseDeadline] plus a margin of 2 s, as the shared token helper of the other clients.
  static const Duration providerWait = Duration(seconds: 10);

  /// How long a provider is not asked again after a call to it timed out and has not answered, as the shared token
  /// helper of the other clients. Requests go out without the App Check header meanwhile, at once.
  static const Duration stuckProviderPause = Duration(seconds: 60);

  static const String _tag = 'AppCheckTokenProvider';

  final AppCheckTokenProvider? _explicit;
  final FirebaseApp? _app;
  final Set<_Pending> _pending = <_Pending>{};
  bool _forceRefresh = false;
  bool _closed = false;
  bool _warnedOfTimeout = false;

  /// The provider whose call timed out and has not answered, while its pause lasts.
  AppCheckTokenProvider? _stuck;
  Timer? _stuckTimer;

  /// The value of the header for one request, or null; see [fetch]. Does not say whether the source is still current
  /// when the request is sent: a caller that sends checks [isCurrent] on the result of [fetch].
  Future<String?> get token async => (await fetch())?.value;

  /// The header of one request, or null to send the request without it. Never throws.
  ///
  /// | Result of the provider | Answer |
  /// |---|---|
  /// | a token without an error | the token |
  /// | a token with an error (the placeholder, or a real unexpired token) | that token; a warning names the error's type |
  /// | an empty token, with or without an error | null |
  /// | a throw | null; a warning names the error's type |
  /// | no answer within [providerWait] | null; one warning for this wrapper; the provider is paused |
  Future<AppCheckHeader?> fetch() async {
    final AppCheckTokenProvider? source = _resolve();
    if (source == null) {
      // A provider installed later owes nothing to a token it did not give.
      _forceRefresh = false;
      return null;
    }
    if (identical(source, _stuck)) {
      // Its last call timed out and has not answered: not asked during the pause.
      return null;
    }
    final AppCheckHeader Function(String) header = identical(source, _explicit)
        ? (String value) => AppCheckHeader(value)
        : (String value) => AppCheckHeader(value, source: source);
    final bool forceRefresh = _forceRefresh;
    _forceRefresh = false;

    final _Answer answer = await _ask(source, forceRefresh);

    if (answer is _Dropped || !isCurrent(header(''))) {
      // Closed, deleted, or the slot was swapped, emptied or outlived its host while the token was fetched.
      return null;
    }
    switch (answer) {
      case _Dropped():
        return null;
      case _TimedOut():
        if (!_warnedOfTimeout) {
          _warnedOfTimeout = true;
          Log.w(
            _tag,
            'The App Check provider did not answer within '
            '${providerWait.inSeconds} s; sending requests without the App Check token, and not asking it again for '
            '${stuckProviderPause.inSeconds} s or until it answers.',
          );
        }
        return null;
      case _Threw(:final Object error):
        Log.w(
          _tag,
          'Failed to get AppCheck token; sending the request without it. '
          'Error: ${error.runtimeType}',
        );
        return null;
      case _Result(:final AppCheckTokenResult result):
        if (result.token.isEmpty) {
          // A closed provider (S7) or one written before the failure token (legacy): no App Check, not a failure.
          return null;
        }
        final Object? error = result.error;
        if (error != null) {
          Log.w(
            _tag,
            result.token == AppCheckTokenResult.placeholderToken
                ? 'Error getting App Check token; using placeholder token instead. '
                      'Error: ${error.runtimeType}'
                : 'Error getting App Check token; using the unexpired token the provider returned. '
                      'Error: ${error.runtimeType}',
          );
        }
        Log.d(_tag, 'Successfully fetched AppCheck token.');
        return header(result.token);
    }
  }

  /// Whether [header] may still be sent: this wrapper is open, the app is not deleted and, for a token from the app's
  /// slot, the slot still holds the provider it came from and that provider did not outlive its host.
  bool isCurrent(AppCheckHeader header) {
    if (_closed || _appDeleted) {
      return false;
    }
    final AppCheckTokenProvider? source = header.source;
    if (source == null) {
      return true;
    }
    final FirebaseApp? app = _app;
    return app != null &&
        identical(app.appCheckProvider, source) &&
        !app.appCheckProviderOutlivedHost;
  }

  /// The source of this call, or null when no header is to be sent.
  AppCheckTokenProvider? _resolve() {
    if (_closed || _appDeleted) {
      return null;
    }
    final AppCheckTokenProvider? explicit = _explicit;
    if (explicit != null) {
      return explicit;
    }
    final FirebaseApp? app = _app;
    if (app == null || app.appCheckProviderOutlivedHost) {
      return null;
    }
    return app.appCheckProvider;
  }

  bool get _appDeleted {
    final FirebaseApp? app = _app;
    if (app == null) {
      return false;
    }
    try {
      // Throws once the app is deleted; FirebaseApp has no other way to ask.
      app.name;
      return false;
    } on StateError {
      return true;
    }
  }

  Future<_Answer> _ask(AppCheckTokenProvider source, bool forceRefresh) {
    final _Pending pending = _Pending();
    _pending.add(pending);
    pending.timer = Timer(providerWait, () {
      _pending.remove(pending);
      if (!pending.done.isCompleted) {
        _pause(source);
        pending.done.complete(const _TimedOut());
      }
    });
    void settle(_Answer answer) {
      pending.timer?.cancel();
      _pending.remove(pending);
      if (identical(_stuck, source)) {
        // Any answer ends the pause.
        _endPause();
      }
      // A late answer, after the time limit or after close(), is dropped.
      if (!pending.done.isCompleted) {
        pending.done.complete(answer);
      }
    }

    try {
      source
          .getToken(forceRefresh: forceRefresh)
          .then<void>(
            (AppCheckTokenResult result) => settle(_Result(result)),
            onError: (Object error) => settle(_Threw(error)),
          );
    } on Object catch (error) {
      settle(_Threw(error));
    }
    return pending.done.future;
  }

  void _pause(AppCheckTokenProvider source) {
    _stuckTimer?.cancel();
    _stuck = source;
    _stuckTimer = Timer(stuckProviderPause, _endPause);
  }

  void _endPause() {
    _stuckTimer?.cancel();
    _stuckTimer = null;
    _stuck = null;
  }

  /// The next [fetch] that reaches a provider passes `forceRefresh: true` to it, once. Called after the backend
  /// rejected a token. A [fetch] that finds no source clears it.
  void invalidateToken() => _forceRefresh = true;

  /// After this, [fetch] answers null without calling a provider, and the calls pending now answer null at once.
  Future<void> close() async {
    _closed = true;
    _endPause();
    final List<_Pending> pending = _pending.toList();
    _pending.clear();
    for (final _Pending call in pending) {
      call.timer?.cancel();
      if (!call.done.isCompleted) {
        call.done.complete(const _Dropped());
      }
    }
  }
}

final class _Pending {
  final Completer<_Answer> done = Completer<_Answer>();
  Timer? timer;
}

sealed class _Answer {
  const _Answer();
}

final class _Dropped extends _Answer {
  const _Dropped();
}

final class _Result extends _Answer {
  const _Result(this.result);

  final AppCheckTokenResult result;
}

final class _Threw extends _Answer {
  const _Threw(this.error);

  final Object error;
}

final class _TimedOut extends _Answer {
  const _TimedOut();
}
