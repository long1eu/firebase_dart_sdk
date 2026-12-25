/// What the checks share: the endpoint, the two users, the rows, and the clean-up.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart'
    show RequestTokens;
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart/src/transport/grpc/grpc_transport.dart';
import 'package:firebase_data_connect_dart/src/transport/rest/rest_transport.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';

import 'entities.dart';
import 'report.dart';
import 'wire.dart';

/// What the command line asks for.
class Settings {
  const Settings({
    required this.stage,
    required this.endpoint,
    required this.emulator,
    required this.confirmed,
    required this.cached,
    required this.plain,
    required this.second,
    required this.pushWait,
  });

  /// `a` or `b`.
  final String stage;
  final Endpoint endpoint;
  final bool emulator;
  final bool confirmed;

  /// The connector generated with `clientCache`.
  final ConnectorConfig cached;

  /// The connector generated without it.
  final ConnectorConfig plain;

  /// Another connector generated with `clientCache`.
  final ConnectorConfig second;

  /// How long P2 waits for a push.
  final Duration pushWait;
}

/// An error as text that is safe to print: a code or a type, never a message.
String describe(Object error) => switch (error) {
  final DataConnectException e => 'DataConnectException ${e.code}',
  FirebaseException(:final String code)
      when RegExp(r'^[a-z0-9-]{1,40}$').hasMatch(code) =>
    '${error.runtimeType} $code',
  _ => '${error.runtimeType}',
};

/// A random version 4 UUID.
String newId() {
  final math.Random random = math.Random.secure();
  final List<int> bytes = <int>[
    for (int i = 0; i < 16; i++) random.nextInt(256),
  ];
  bytes[6] = bytes[6] & 0x0f | 0x40;
  bytes[8] = bytes[8] & 0x3f | 0x80;
  final String hex = bytes
      .map((int b) => b.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-'
      '${hex.substring(16, 20)}-${hex.substring(20)}';
}

/// An ID token without a signature: only an emulator takes it.
String emulatorToken(String uid) {
  String part(Map<String, Object?> json) =>
      base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
  return '${part(<String, Object?>{'alg': 'none', 'typ': 'JWT'})}.'
      '${part(<String, Object?>{'sub': uid, 'user_id': uid})}.';
}

/// [token] made unacceptable. Production checks signatures, so the first character of the
/// signature is changed; the emulator checks none, so the third part is removed.
String spoilToken(String token, {required bool emulator}) {
  final List<String> parts = token.split('.');
  if (parts.length != 3) {
    throw StateError('The ID token does not have three parts.');
  }
  if (emulator) {
    return '${parts[0]}.${parts[1]}';
  }
  final String signature = parts[2];
  return '${parts[0]}.${parts[1]}.${signature.startsWith('A') ? 'B' : 'A'}${signature.substring(1)}';
}

/// An Auth provider that answers with [read].
class TokenProvider extends AuthTokenProvider {
  TokenProvider(this.uid, this.read);

  @override
  final String uid;
  final Future<String> Function({required bool forceRefresh}) read;

  @override
  Future<IdTokenResult> getAccessToken({required bool forceRefresh}) async =>
      IdTokenResult(await read(forceRefresh: forceRefresh));

  @override
  Stream<AuthTokenChange> get onTokenChanged =>
      const Stream<AuthTokenChange>.empty();
}

/// One user of the run.
class KitUser {
  KitUser(this.name, this.app, this.auth, this.uid);

  /// `A` or `B`.
  final String name;
  final FirebaseApp app;

  /// The session of a throwaway user; null on the emulator.
  final FirebaseAuth? auth;
  final String uid;

  Future<String> token() async =>
      (await app.authProvider.getAccessToken(forceRefresh: false)).token;
}

/// Passes calls on to the client's real transport and keeps what it returned.
class RecordingTransport implements OperationTransport {
  RecordingTransport(this._inner);

  final OperationTransport _inner;
  final List<WireResult> results = <WireResult>[];

  @override
  Uri tokenUrl(OperationKind kind) => _inner.tokenUrl(kind);

  @override
  Future<WireResult> execute(
    OperationKind kind,
    String operationName,
    Map<String, Object?>? variables,
    RequestTokens tokens, {
    required Duration timeout,
  }) async {
    final WireResult result = await _inner.execute(
      kind,
      operationName,
      variables,
      tokens,
      timeout: timeout,
    );
    results.add(result);
    return result;
  }

  @override
  Future<void> close() => _inner.close();
}

/// The client under test, over one of its two transports.
class KitClient {
  KitClient(this.client, this._transport);

  final DataConnect client;
  final RecordingTransport? Function() _transport;

  /// How many requests it sent.
  int get requests => _transport()?.results.length ?? 0;
}

/// The ids of the rows the kit makes.
class Rows {
  final String ann = newId();
  final String bea = newId();

  /// The primary key of one author AND one book.
  final String twin = newId();
  final String alpha = newId();
  final String beta = newId();
}

/// The state of one run.
class Kit {
  Kit(this.settings, this.runId, this.redactor, this._sink)
    : wire = Wire(settings.endpoint);

  final Settings settings;
  final String runId;
  final Redactor redactor;
  final StringSink _sink;
  final Wire wire;
  final Rows rows = Rows();

  /// User A owns the rows; user B may read one book and one author of A. Empty in stage A.
  final List<KitUser> users = <KitUser>[];

  KitUser get a => users[0];
  KitUser get b => users[1];

  ConnectorConfig get cached => settings.cached;
  ConnectorConfig get plain => settings.plain;
  ConnectorConfig get second => settings.second;

  /// Every query response of P12, filled by the first P12 check.
  final List<Observation> observations = <Observation>[];

  final List<DataConnect> _clients = <DataConnect>[];
  final Set<Future<void>> _writes = <Future<void>>{};
  bool _stopping = false;

  /// Whether a mutation that can create a row was sent.
  bool wroteRows = false;
  int _appCount = 0;

  /// Prints a detail line under the running check.
  void note(String line) => _sink.writeln('    $line');

  /// Runs [action], which may create rows. The clean-up waits for it, and once the clean-up
  /// started no more writes begin: a row written after the deletion would stay.
  Future<T> write<T>(Future<T> Function() action) {
    if (_stopping) {
      throw StateError('The run is stopping.');
    }
    wroteRows = true;
    final Future<T> result = action();
    final Future<void> settled = result.then<void>(
      (_) {},
      onError: (Object _) {},
    );
    _writes.add(settled);
    settled.whenComplete(() => _writes.remove(settled)).ignore();
    return result;
  }

  /// A raw mutation as [user].
  Future<Answer> mutate(
    String operation,
    Map<String, Object?> variables, {
    Via via = Via.grpc,
    ConnectorConfig? connector,
    KitUser? user,
  }) async {
    final String token = await (user ?? a).token();
    return write(
      () => wire.run(
        via,
        connector ?? cached,
        operation,
        variables,
        mutation: true,
        token: token,
      ),
    );
  }

  /// The client under test for the app of [user], or for [provider].
  KitClient client(
    Via via, {
    ConnectorConfig? connector,
    KitUser? user,
    AuthTokenProvider? provider,
    bool signedOut = false,
    CacheSettings? cache,
  }) {
    FirebaseApp app = (user ?? a).app;
    if (provider != null || signedOut) {
      app = FirebaseApp.withOptions(
        app.options,
        name: 'verify-data-connect-$runId-${_appCount++}',
      );
      if (provider != null) {
        app.authProvider = provider;
      }
    }
    RecordingTransport? transport;
    final Endpoint endpoint = settings.endpoint;
    // The constructor for tests is the only one that takes a transport: the kit runs the REST
    // transport, which the package uses on the web only, on the VM.
    // ignore: invalid_use_of_visible_for_testing_member
    final DataConnect client = DataConnect.test(
      app,
      connector: connector ?? cached,
      emulatorHost: settings.emulator
          ? Uri(host: endpoint.host, port: endpoint.port).authority
          : null,
      requestTimeout: const Duration(seconds: 30),
      cache: cache,
      transportFactory: (TransportConfig config) =>
          transport = RecordingTransport(switch (via) {
            Via.grpc => GrpcTransport(config),
            Via.rest => RestTransport(config),
          }),
    );
    _clients.add(client);
    return KitClient(client, () => transport);
  }

  Map<String, Object?> authorVariables(String id, String name) =>
      <String, Object?>{
        'id': id,
        'runId': runId,
        'name': name,
        'nickname': null,
        'rating': 2.5,
        'big': '9007199254740993',
        'sharedWith': b.uid,
      };

  Map<String, Object?> bookVariables(
    String id,
    String title, {
    String? author,
    String? editor,
  }) => <String, Object?>{
    'id': id,
    'runId': runId,
    'title': title,
    'genre': 'genre of $title',
    'pages': 7,
    'price': 3.0,
    'authorId': author ?? rows.ann,
    'editorId': editor,
    'sharedWith': b.uid,
  };

  /// Waits until the service answers a query: a freshly started emulator, or a freshly deployed
  /// connector, answers `unavailable` or `not-found` at first. Returns the last answer.
  Future<Answer> waitUntilServed() async {
    final Stopwatch watch = Stopwatch()..start();
    while (true) {
      final Answer answer = await wire.run(
        Via.grpc,
        cached,
        'RunRows',
        <String, Object?>{'runId': runId},
        token: await a.token(),
      );
      if (answer.ok || watch.elapsed > const Duration(seconds: 30)) {
        return answer;
      }
      await Future<void>.delayed(const Duration(seconds: 2));
    }
  }

  /// Creates the rows of [rows] through [client]; throws when one is refused.
  Future<void> createRows(DataConnect client) async {
    Future<void> make(String operation, Map<String, Object?> variables) =>
        write(() => client.executeMutation(operation, variables: variables));
    await make('CreateAuthor', authorVariables(rows.ann, 'Ann'));
    await make('CreateAuthor', authorVariables(rows.bea, 'Bea'));
    await make('CreateAuthor', authorVariables(rows.twin, 'Twin'));
    await make(
      'CreateBook',
      bookVariables(rows.alpha, 'Alpha', editor: rows.bea),
    );
    await make('CreateBook', bookVariables(rows.beta, 'Beta'));
    await make('CreateBook', bookVariables(rows.twin, 'Gamma'));
  }

  /// Deletes every row of the run. Returns null when a query then finds none, else what went
  /// wrong. Tries three times.
  Future<String?> deleteRows() async {
    _stopping = true;
    if (_writes.isNotEmpty) {
      await Future.wait<void>(
        _writes.toList(),
      ).timeout(const Duration(seconds: 35), onTimeout: () => <void>[]);
    }
    if (!wroteRows) {
      return null;
    }
    String? problem;
    for (final KitUser user in users) {
      for (int attempt = 1; attempt <= 3; attempt++) {
        problem = await _deleteRowsOf(user);
        if (problem == null) {
          break;
        }
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      if (problem != null) {
        return 'user ${user.name}: $problem';
      }
    }
    return null;
  }

  Future<String?> _deleteRowsOf(KitUser user) async {
    try {
      final String token = await user.token();
      final Map<String, Object?> variables = <String, Object?>{'runId': runId};
      final Answer deleted = await wire.run(
        Via.grpc,
        cached,
        'DeleteRun',
        variables,
        mutation: true,
        token: token,
      );
      if (!deleted.ok) {
        return 'DeleteRun answered ${deleted.status}';
      }
      final Answer left = await wire.run(
        Via.grpc,
        cached,
        'RunRows',
        variables,
        token: token,
      );
      final Map<String, Object?>? data = left.data;
      if (!left.ok || data == null) {
        return 'RunRows answered ${left.status}';
      }
      final int count = data.values.whereType<List<Object?>>().fold(
        0,
        (int sum, List<Object?> list) => sum + list.length,
      );
      return count == 0 ? null : '$count rows are still there';
    } on Object catch (error) {
      return describe(error);
    }
  }

  Future<void> close() async {
    for (final DataConnect client in _clients) {
      await client.close();
      if (!users.any((KitUser user) => identical(user.app, client.app))) {
        await client.app.delete();
      }
    }
    await wire.close();
  }
}
