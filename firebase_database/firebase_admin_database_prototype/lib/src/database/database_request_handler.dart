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

/// Node's `MAX_TRANSACTION_RETRIES` and Python's `_TRANSACTION_MAX_RETRIES`.
const _maxTransactionAttempts = 25;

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
    final Object? decoded;
    try {
      decoded = jsonDecode(result.body);
    } on FormatException {
      throw FirebaseDatabaseException(
        DatabaseErrorCode.internalError,
        'Error while accessing security rules: the response is not JSON.',
      );
    }
    if (decoded is! Map<String, Object?>) {
      throw FirebaseDatabaseException(
        DatabaseErrorCode.internalError,
        'Error while accessing security rules: the response is not a JSON '
        'object.',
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

  // --- Data -----------------------------------------------------------------

  /// `GET <path>.json?format=export&<query>`: the data in export format.
  Future<Object?> get(List<String> path, Map<String, String> query) =>
      _dbGuard(() async {
        final result = await httpClient.send(
          'GET',
          httpClient.uri(path, query: {...query, 'format': 'export'}),
        );
        _check(result);
        return _decode(result);
      });

  /// `PUT <path>.json?print=silent`.
  Future<void> set(List<String> path, Object? value) =>
      _write('PUT', path, jsonEncode(value));

  /// `PATCH <path>.json?print=silent` (multi-path update).
  Future<void> update(List<String> path, Map<String, Object?> values) =>
      _write('PATCH', path, jsonEncode(values));

  /// `DELETE <path>.json?print=silent`.
  Future<void> remove(List<String> path) => _write('DELETE', path, null);

  Future<void> _write(String method, List<String> path, String? body) =>
      _dbGuard(() async {
        final result = await httpClient.send(
          method,
          httpClient.uri(path, query: const {'print': 'silent'}),
          body: body,
        );
        _check(result);
      });

  /// Runs a transaction with ETags: one `GET` with `X-Firebase-ETag`, then
  /// `PUT` with `if-match` until it commits; a `412` carries the new data and
  /// ETag, so the handler runs again without another `GET`.
  Future<TransactionResult> transaction(
    Reference ref,
    TransactionHandler handler,
  ) => _dbGuard(() async {
    final uri = httpClient.uri(ref._path, query: const {'format': 'export'});
    const etagHeader = {'X-Firebase-ETag': 'true'};
    var result = await httpClient.send('GET', uri, headers: etagHeader);
    _check(result);
    for (var attempt = 0; attempt < _maxTransactionAttempts; attempt++) {
      final current = _decode(result);
      final etag = result.etag;
      if (etag == null) {
        throw FirebaseDatabaseException(
          DatabaseErrorCode.internalError,
          'The server did not return an ETag for the transaction.',
        );
      }
      switch (handler(_exportToVal(current))) {
        case _TransactionAbort():
          return TransactionResult._(
            committed: false,
            snapshot: DataSnapshot._(ref, current, _Index.priority),
          );
        case _TransactionSet(:final value):
          _checkWritable(value, 'transaction value');
          final priority = _priorityOf(current);
          final body = priority == null
              ? value
              : _withPriority(value, priority);
          result = await httpClient.send(
            'PUT',
            uri,
            body: jsonEncode(body),
            headers: {...etagHeader, 'if-match': etag},
          );
          if (result.status == 412) continue;
          _check(result);
          return TransactionResult._(
            committed: true,
            snapshot: DataSnapshot._(ref, _decode(result), _Index.priority),
          );
      }
    }
    throw FirebaseDatabaseException(
      DatabaseErrorCode.maxRetries,
      'The transaction was retried $_maxTransactionAttempts times because '
      'the data kept changing; giving up.',
    );
  });

  /// The JSON of a successful response; one that is not JSON (a proxy's
  /// page, a truncated body) is `unknown-error`, not a `FormatException`.
  Object? _decode(DatabaseHttpResult result) {
    try {
      return jsonDecode(result.body);
    } on FormatException {
      throw FirebaseDatabaseException(
        DatabaseErrorCode.unknownError,
        'The server answered ${result.status} with a body that is not JSON.',
      );
    }
  }

  void _check(DatabaseHttpResult result) {
    if (result.status < 200 || result.status >= 300) {
      throw FirebaseDatabaseException.fromResponse(result.status, result.body);
    }
  }

  Uri _rulesUri([Map<String, String> query = const {}]) =>
      httpClient.uri(_rulesPath, query: query, withAuthOverride: false);

  void _checkRules(DatabaseHttpResult result) {
    if (result.status < 200 || result.status >= 300) {
      throw FirebaseDatabaseException.fromRulesResponse(result.body);
    }
  }
}
