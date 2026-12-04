// Copyright 2018 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

// Ported from upstream FirebaseAppCheckTokenProviderTest (main). The cases
// that need a Deferred provider are adapted to the port's nullable
// interop provider; the port answers null (no header) where upstream fails
// the task, and has no change listener.

import 'dart:async';

import 'package:cloud_firestore_dart/src/firebase/firestore/auth/app_check_token_provider.dart';
import 'package:firebase_app_dart/internal.dart';
import 'package:test/test.dart';

class _MockAppCheck implements AppCheckTokenProvider {
  final StreamController<AppCheckTokenResult> changes =
      StreamController<AppCheckTokenResult>.broadcast();
  final List<bool> getTokenCalls = <bool>[];
  Future<AppCheckTokenResult> Function() onGetToken =
      () async => const AppCheckTokenResult('TestToken');

  @override
  Future<AppCheckTokenResult> getToken({required bool forceRefresh}) {
    getTokenCalls.add(forceRefresh);
    return onGetToken();
  }

  @override
  Stream<AppCheckTokenResult> get onTokenChanged => changes.stream;
}

void main() {
  late _MockAppCheck interop;

  setUp(() => interop = _MockAppCheck());
  tearDown(() => interop.changes.close());

  // The change-listener cases of upstream (setChangeListener..., removeChangeListener...) do not apply: the port
  // does not subscribe to onTokenChanged at all (the token is read per request, and nothing consumed the changes).
  test('the provider never listens to token changes', () async {
    final FirebaseAppCheckTokenProvider provider = FirebaseAppCheckTokenProvider(interop);
    await provider.token;
    expect(interop.changes.hasListener, isFalse);
    await provider.close();
    expect(interop.changes.hasListener, isFalse);
  });

  test('closeShouldNotThrowIfProviderIsNotAvailable', () async {
    final FirebaseAppCheckTokenProvider provider = FirebaseAppCheckTokenProvider(null);
    await provider.close();
  });

  // Upstream fails the task; the port answers "no header" (null) instead, and the request goes out without it.
  test('getTokenShouldAnswerNoHeaderIfProviderIsNotAvailable', () async {
    final FirebaseAppCheckTokenProvider provider = FirebaseAppCheckTokenProvider(null);

    expect(await provider.token, isNull);
  });

  // Upstream fails the task; the port sends the request without the header (contract S3 of AppCheckTokenProvider).
  test('getTokenShouldAnswerNoHeaderIfAppCheckGetTokenFails', () async {
    final Exception getTokenException = Exception();
    interop.onGetToken = () => Future<AppCheckTokenResult>.error(getTokenException);
    final FirebaseAppCheckTokenProvider provider = FirebaseAppCheckTokenProvider(interop);

    expect(await provider.token, isNull);
    await provider.close();
  });

  test('getTokenShouldReturnASuccessfulTaskIfAppCheckGetTokenSucceeds',
      () async {
    final FirebaseAppCheckTokenProvider provider = FirebaseAppCheckTokenProvider(interop);

    expect(await provider.token, 'TestToken');
    await provider.close();
  });

  test('getTokenShouldNotForceRefreshTheTokenIfInvalidateTokenIsNotCalled',
      () async {
    final FirebaseAppCheckTokenProvider provider = FirebaseAppCheckTokenProvider(interop);

    await provider.token;

    expect(interop.getTokenCalls, <bool>[false]);
    await provider.close();
  });

  test('invalidateTokenShouldCauseGetTokenToForceRefresh', () async {
    final FirebaseAppCheckTokenProvider provider = FirebaseAppCheckTokenProvider(interop);

    provider.invalidateToken();
    await provider.token;

    expect(interop.getTokenCalls, <bool>[true]);
    await provider.close();
  });

  test(
      'invalidateTokenShouldOnlyForceRefreshOnTheImmediatelyFollowingGetTokenInvocation',
      () async {
    final FirebaseAppCheckTokenProvider provider = FirebaseAppCheckTokenProvider(interop);

    provider.invalidateToken();
    await provider.token;
    await provider.token;

    expect(interop.getTokenCalls, <bool>[true, false]);
    await provider.close();
  });
}
