// Owner P. What a FakeRtdbServer received, as one line per credential request, write and listen,
// in order: for the tests that assert under which credential a request left.
import 'dart:convert';

import 'package:firebase_database_dart/src/realtime/connection_timings.dart';

import '../util/fake_rtdb_server.dart';

/// The `sub` claim of [token], a JWT; `<none>` for no token and `<no sub>` for anything else.
String subOf(Object? token) {
  if (token is! String || token.isEmpty) {
    return '<none>';
  }
  final List<String> parts = token.split('.');
  if (parts.length != 3) {
    return '<no sub>';
  }
  try {
    final Object? claims = jsonDecode(
      utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
    );
    final Object? sub = claims is Map<String, Object?> ? claims['sub'] : null;
    return sub is String ? sub : '<no sub>';
  } on FormatException {
    return '<no sub>';
  }
}

/// The credential requests, puts, merges and listens [server] received, oldest first, as
/// `c<connection>: auth <sub>`, `c<connection>: unauth`, `c<connection>: put <path>`,
/// `c<connection>: merge <path>` and `c<connection>: listen <path>`.
List<String> wireOf(FakeRtdbServer server) => <String>[
  for (final ServerSeen seen in server.log)
    if (seen.action == RealtimeProtocol.auth ||
        seen.action == RealtimeProtocol.gauth)
      'c${seen.connection}: auth ${subOf(seen.body['cred'])}'
    else if (seen.action == RealtimeProtocol.unauth)
      'c${seen.connection}: unauth'
    else if (seen.action == RealtimeProtocol.put)
      'c${seen.connection}: put ${seen.body['p']}'
    else if (seen.action == RealtimeProtocol.merge)
      'c${seen.connection}: merge ${seen.body['p']}'
    else if (seen.action == RealtimeProtocol.listen)
      'c${seen.connection}: listen ${seen.body['p']}',
];
