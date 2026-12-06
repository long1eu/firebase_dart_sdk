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

part of 'database.dart';

const _rulesPath = ['.settings', 'rules'];

/// Request logic of the Realtime Database service: argument checks, request
/// shapes and error mapping on top of [DatabaseHttpClient].
@internal
class DatabaseRequestHandler {
  DatabaseRequestHandler(this.httpClient);

  /// The HTTP layer.
  final DatabaseHttpClient httpClient;

  // --- Security rules -------------------------------------------------------

  /// `GET /.settings/rules.json`: the rules source, comments included.
  Future<String> getRules() => _dbGuard(() async {
    final result = await httpClient.send('GET', _rulesUri());
    _checkRules(result);
    return result.body;
  });

  /// `GET /.settings/rules.json?format=strict`: the rules as JSON.
  Future<Map<String, Object?>> getRulesJSON() => _dbGuard(() async {
    final result = await httpClient.send(
      'GET',
      _rulesUri(const {'format': 'strict'}),
    );
    _checkRules(result);
    final decoded = jsonDecode(result.body);
    if (decoded is! Map<String, Object?>) {
      throw FirebaseDatabaseException(
        DatabaseErrorCode.internalError,
        'Error while accessing security rules: unexpected response '
        '${result.body}',
      );
    }
    return decoded;
  });

  /// `PUT /.settings/rules.json` with [source] as the body.
  Future<void> setRules(String source) {
    if (source.trim().isEmpty) {
      throw FirebaseDatabaseException(
        DatabaseErrorCode.invalidArgument,
        'Source must be a non-empty string, Buffer or an object.',
      );
    }
    return _dbGuard(() async {
      final result = await httpClient.send('PUT', _rulesUri(), body: source);
      _checkRules(result);
    });
  }

  Uri _rulesUri([Map<String, String> query = const {}]) =>
      httpClient.uri(_rulesPath, query: query, withAuthOverride: false);

  void _checkRules(DatabaseHttpResult result) {
    if (result.status < 200 || result.status >= 300) {
      throw FirebaseDatabaseException.fromRulesResponse(result.body);
    }
  }
}
