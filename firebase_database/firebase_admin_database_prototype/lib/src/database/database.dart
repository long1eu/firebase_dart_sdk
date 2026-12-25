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

import 'dart:async';
import 'dart:convert';
import 'dart:io' show BytesBuilder, IOException, gzip;
import 'dart:math';
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:http/http.dart';
import 'package:meta/meta.dart';

import '../seam.dart';
import 'sse_parser.dart';

part 'database_api.dart';
part 'database_exception.dart';
part 'database_http_client.dart';
part 'database_ordering.dart';
part 'database_request_handler.dart';
part 'database_stream.dart';

/// The default of `databaseAuthVariableOverride`: "not given", which is not
/// the same as `null` (Node: `undefined` is admin, `null` is unauthenticated).
const Object _unset = _Unset();

final class _Unset {
  const _Unset();
}

/// Creates and caches the [Database] instances of one app.
///
/// This is the prototype's seam in front of `firebase_admin_sdk`: upstream,
/// `app.database({url})` creates this service through `getOrInitService`,
/// takes `client` from `app.client`, the URL and override from `AppOptions`
/// and the emulator host from `Environment` (zone-injected), and the class is
/// hidden from the barrel.
class DatabaseService {
  /// Creates the service.
  ///
  /// [client] must be authenticated with the scopes
  /// `https://www.googleapis.com/auth/firebase.database` and
  /// `https://www.googleapis.com/auth/userinfo.email` (for example a
  /// `googleapis_auth` `AuthClient`); it is never used for emulator requests.
  ///
  /// [databaseURL] is the default URL of [database].
  ///
  /// [databaseAuthVariableOverride]: leave it out for full admin privileges,
  /// pass `null` to act as an unauthenticated client, or pass a map to act as
  /// a user whose rules `auth` variable is that map.
  ///
  /// [emulatorHost] (`host:port`, what `FIREBASE_DATABASE_EMULATOR_HOST`
  /// holds) sends every request to the Realtime Database emulator, with
  /// `Authorization: Bearer owner` and through [emulatorHttpClient] (default:
  /// a new [Client]).
  DatabaseService({
    required Client client,
    String? databaseURL,
    Object? databaseAuthVariableOverride = _unset,
    String? emulatorHost,
    Client? emulatorHttpClient,
    @visibleForTesting
    DatabaseStreamTiming streamTiming = const DatabaseStreamTiming(),
  }) : _client = client,
       _streamTiming = streamTiming,
       _databaseURL = databaseURL,
       _emulatorHost = emulatorHost,
       _emulatorHttpClient = emulatorHttpClient,
       _hasAuthOverride = !identical(databaseAuthVariableOverride, _unset),
       _authOverride = switch (databaseAuthVariableOverride) {
         _Unset() || null => null,
         final Map<String, Object?> map => _jsonCopy(map),
         _ => throw FirebaseDatabaseException(
           DatabaseErrorCode.invalidArgument,
           'databaseAuthVariableOverride must be a map or null.',
         ),
       };

  /// A deep copy of [override] through JSON: it fails here, not at the first
  /// request, when a value is not JSON, and later changes to the caller's
  /// map do not change the identity the rules see.
  static Map<String, Object?> _jsonCopy(Map<String, Object?> override) {
    try {
      return Map.unmodifiable(
        jsonDecode(jsonEncode(override)) as Map<String, Object?>,
      );
      // The only way to learn that a value is not JSON.
      // ignore: avoid_catching_errors
    } on JsonUnsupportedObjectError catch (error) {
      throw FirebaseDatabaseException(
        DatabaseErrorCode.invalidArgument,
        'databaseAuthVariableOverride must contain only JSON values: '
        '${error.unsupportedObject.runtimeType} is not one.',
      );
    }
  }

  final Client _client;
  final DatabaseStreamTiming _streamTiming;
  final String? _databaseURL;
  final String? _emulatorHost;
  Client? _emulatorHttpClient;
  bool _ownsEmulatorClient = false;
  final bool _hasAuthOverride;
  final Map<String, Object?>? _authOverride;
  final _databases = <String, Database>{};

  /// Returns the [Database] for [url], or for the default `databaseURL`.
  ///
  /// Node: `getDatabase(app)` / `getDatabaseWithUrl(url, app)`.
  Database database({String? url}) {
    final target = DatabaseTarget.resolve(
      url ?? _databaseURL,
      emulatorHost: _emulatorHost,
    );
    return _databases.putIfAbsent(target.url, () {
      final client = target.isEmulator ? _emulatorClient() : _client;
      return Database._(
        _streamTiming,
        DatabaseRequestHandler(
          DatabaseHttpClient(
            client: client,
            target: target,
            hasAuthOverride: _hasAuthOverride,
            authOverride: _authOverride,
            requestTimeout: _streamTiming.requestTimeout,
            maxResponseBytes: _streamTiming.maxResponseBytes,
          ),
        ),
      );
    });
  }

  Client _emulatorClient() {
    if (_emulatorHttpClient case final client?) return client;
    _ownsEmulatorClient = true;
    return _emulatorHttpClient = Client();
  }

  /// Closes every [Database] (and its open streams).
  ///
  /// Upstream this is `FirebaseService.delete()`, run by `app.close()`.
  Future<void> delete() async {
    final databases = _databases.values.toList();
    _databases.clear();
    await Future.wait(databases.map((db) => db._close()));
    if (_ownsEmulatorClient) _emulatorHttpClient?.close();
  }
}

/// A Realtime Database instance.
///
/// Get one with `app.database()` (in this prototype:
/// [DatabaseService.database]).
final class Database {
  Database._(this._streamTiming, this._handler);

  final DatabaseStreamTiming _streamTiming;
  final DatabaseRequestHandler _handler;
  final _streams = <String, _QueryStream>{};
  final _pushIds = _PushIdGenerator();

  /// The location at [path], or the root.
  Reference ref([String? path]) =>
      Reference._(this, path == null ? const [] : _parsePath(path));

  /// The location of [url], which must be on this database.
  Reference refFromURL(String url) {
    final uri = Uri.tryParse(url);
    final target = _handler.httpClient.target;
    final sameDatabase =
        uri != null &&
        (target.isEmulator
            ? (uri.queryParameters['ns'] ?? uri.host.split('.').first) ==
                  target.namespace
            : uri.host == target.origin.host);
    if (!sameDatabase) {
      throw FirebaseDatabaseException(
        DatabaseErrorCode.invalidArgument,
        'refFromURL: Host name does not match the current database: '
        '(found ${uri?.host} but expected ${target.origin.host})',
      );
    }
    return ref(uri.pathSegments.join('/'));
  }

  /// The security rules of this database, as their source text (comments
  /// included).
  Future<String> getRules() => _handler.getRules();

  /// The security rules of this database as JSON (comments stripped).
  Future<Map<String, Object?>> getRulesJSON() => _handler.getRulesJSON();

  /// Replaces the security rules with [source], a rules document as text
  /// (comments allowed).
  ///
  /// Node's `setRules(string | Buffer | object)` is split into this method and
  /// [setRulesJSON].
  Future<void> setRules(String source) => _handler.setRules(source);

  /// Replaces the security rules with [rules], encoded as JSON.
  Future<void> setRulesJSON(Map<String, Object?> rules) =>
      _handler.setRules(jsonEncode(rules));

  /// The shared stream of [query], opened on first use.
  _QueryStream _streamOf(Query query) {
    final key = _handler.httpClient
        .uri(query._path, query: query._params.toRest())
        .toString();
    return _streams[key] ??= _QueryStream(this, query, key);
  }

  Future<void> _close() async {
    for (final stream in [..._streams.values]) {
      stream.close();
    }
  }
}
