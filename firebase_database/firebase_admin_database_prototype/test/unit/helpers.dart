// Copyright 2026 Google LLC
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

import 'dart:convert';

import 'package:firebase_admin_database_prototype/database.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';
import 'package:test/test.dart';

const testDatabaseUrl = 'https://my-db.firebaseio.com';

/// A request the fake client saw.
typedef SeenRequest = ({
  String method,
  Uri url,
  Map<String, String> headers,
  String body,
});

/// A fake HTTP client: answers each request with [respond] and records it.
class FakeHttp {
  FakeHttp([Response Function(SeenRequest request)? respond])
    : respond = respond ?? ((_) => Response('null', 200));

  Response Function(SeenRequest request) respond;
  final requests = <SeenRequest>[];

  late final Client client = MockClient((request) async {
    final seen = (
      method: request.method,
      url: request.url,
      headers: request.headers,
      body: request.body,
    );
    requests.add(seen);
    return respond(seen);
  });

  SeenRequest get last => requests.last;
}

/// A JSON response.
Response json(Object? body, {int status = 200, Map<String, String>? headers}) =>
    Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json', ...?headers},
    );

/// A database on [testDatabaseUrl] backed by [http].
Database testDatabase(FakeHttp http, {Object? authOverride = const _Absent()}) {
  final service = authOverride is _Absent
      ? DatabaseService(client: http.client, databaseURL: testDatabaseUrl)
      : DatabaseService(
          client: http.client,
          databaseURL: testDatabaseUrl,
          databaseAuthVariableOverride: authOverride,
        );
  addTearDown(service.delete);
  return service.database();
}

class _Absent {
  const _Absent();
}

/// Matches a [FirebaseDatabaseException] with [code] (and a message
/// containing [message]).
Matcher isDatabaseException(DatabaseErrorCode code, [String? message]) =>
    isA<FirebaseDatabaseException>()
        .having((e) => e.errorCode, 'errorCode', code)
        .having((e) => e.code, 'code', 'database/${code.code}')
        .having((e) => e.message, 'message', contains(message ?? ''));

Matcher throwsDatabaseException(DatabaseErrorCode code, [String? message]) =>
    throwsA(isDatabaseException(code, message));
