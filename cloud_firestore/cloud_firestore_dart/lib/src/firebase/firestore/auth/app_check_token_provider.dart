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

/// Gets the App Check token for the `x-firebase-appcheck` header of one request.
///
/// The source of the token is resolved at each [token] call, never kept:
/// 1. the explicit provider given to the constructor, when there is one: it wins and is never re-read;
/// 2. otherwise `appCheckProvider` of the [FirebaseApp] object this wrapper was made with. Only that object's slot is
///    read; an app is never looked up by name, so a new app under the same name is never asked.
///
/// No header is sent, and no provider is called, when there is no source, when the app was deleted, when the app's
/// provider outlived its host (`appCheckProviderOutlivedHost`), or after [close]. The provider call is bounded by
/// [providerWait]; a token whose source changed, or whose app was deleted, while it was being fetched is dropped. A
/// token failure never fails the request: enforcement is the backend's.
class FirebaseAppCheckTokenProvider {
  /// Creates the wrapper of a Firestore instance: [explicit] is the provider the caller passed to the instance (null
  /// when none), [app] the app object the instance was made for. With neither, [token] always answers null.
  FirebaseAppCheckTokenProvider(
    AppCheckTokenProvider? explicit, {
    FirebaseApp? app,
  }) : _explicit = explicit,
       _app = app;

  /// How long one provider call may take before the request is sent without the header:
  /// [AppCheckTokenProvider.responseDeadline] plus a margin of 2 s, as the shared token helper of the other clients.
  static const Duration providerWait = Duration(seconds: 10);

  static const String _tag = 'AppCheckTokenProvider';

  final AppCheckTokenProvider? _explicit;
  final FirebaseApp? _app;
  bool _forceRefresh = false;
  bool _closed = false;
  bool _warnedOfTimeout = false;

  /// The value of the `x-firebase-appcheck` header for one request, or null to send the request without it. Never
  /// throws.
  ///
  /// | Result of the provider | Answer |
  /// |---|---|
  /// | a token without an error | the token |
  /// | a token with an error (the placeholder, or a real unexpired token) | that token; a warning names the error's type |
  /// | an empty token, with or without an error | null |
  /// | a throw | null; a warning names the error's type |
  /// | no answer within [providerWait] | null; one warning for this wrapper |
  Future<String?> get token async {
    final AppCheckTokenProvider? source = _resolve();
    if (source == null) {
      return null;
    }
    final bool fromApp = !identical(source, _explicit);
    final bool forceRefresh = _forceRefresh;
    _forceRefresh = false;

    final _Answer answer = await _ask(source, forceRefresh);

    if (_closed || _appDeleted) {
      return null;
    }
    if (fromApp && !identical(_app!.appCheckProvider, source)) {
      // The slot was swapped or emptied while the token was fetched: "removed" means removed.
      return null;
    }
    switch (answer) {
      case _TimedOut():
        if (!_warnedOfTimeout) {
          _warnedOfTimeout = true;
          Log.w(
            _tag,
            'The App Check provider did not answer within '
            '${providerWait.inSeconds} s; sending the request without the App Check token.',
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
        return result.token;
    }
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
    final Completer<_Answer> done = Completer<_Answer>();
    final Timer timer = Timer(providerWait, () {
      if (!done.isCompleted) {
        done.complete(const _TimedOut());
      }
    });
    void settle(_Answer answer) {
      timer.cancel();
      // A late answer, after the time limit, is dropped.
      if (!done.isCompleted) {
        done.complete(answer);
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
    return done.future;
  }

  /// The next [token] call that reaches a provider passes `forceRefresh: true` to it, once. Called after the backend
  /// rejected a token.
  void invalidateToken() => _forceRefresh = true;

  /// After this, [token] answers null without calling a provider, and a call pending now answers null.
  Future<void> close() async {
    _closed = true;
  }
}

sealed class _Answer {
  const _Answer();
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
