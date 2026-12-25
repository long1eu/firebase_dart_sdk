/// Fact P12: what the entity metadata of responses says, read independently of the client, and
/// whether the client's own code reads it the same way. No input or output here: the unit tests
/// run it on hand-built responses.
library;

import 'dart:convert';

import 'package:firebase_data_connect_dart/src/cache/entities.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';

import 'report.dart';

/// One response of a query.
class Observation {
  Observation({
    required this.query,
    required this.transport,
    required this.connector,
    required this.user,
    required this.data,
    required this.extensions,
    required this.parsed,
    required this.tables,
  });

  final String query;

  /// `gRPC` or `REST`.
  final String transport;
  final String connector;

  /// `A` or `B`.
  final String user;
  final Map<String, Object?> data;

  /// `extensions` as JSON, unread by the client.
  final Object? extensions;

  /// The response as the client's own decoder reads it.
  final WireResponse parsed;

  /// Which table the object at a path belongs to; the path without its indexes, joined by dots
  /// (`books.author`).
  final Map<String, String> tables;

  String get label => '$query on $transport';

  /// The entries of `extensions.dataConnect`; empty when there are none or it is not a list.
  List<Object?> get entries {
    final Object? all = extensions;
    final Object? list = all is Map<String, Object?>
        ? all['dataConnect']
        : null;
    return list is List<Object?> ? list : const <Object?>[];
  }

  /// Whether an entry names an entity.
  bool get namesEntities => entries.any(
    (Object? entry) =>
        entry is Map<String, Object?> &&
        ((entry['entityId'] ?? '') != '' ||
            (entry['entityIds'] is List<Object?> &&
                (entry['entityIds']! as List<Object?>).isNotEmpty)),
  );
}

/// A row of the fixture met in a response.
class SeenRow {
  const SeenRow(this.row, this.path, this.entityId);

  /// `Table:id`.
  final String row;
  final List<Object> path;

  /// The entity id the metadata gives it; null when it gives none.
  final String? entityId;
}

/// The entity id the raw metadata of [observation] gives the object at [path]: the `entityId` of
/// that path, else the element of the parent's `entityIds`.
String? entityIdAt(Observation observation, List<Object> path) {
  final String own = jsonEncode(path);
  final String parent = jsonEncode(path.sublist(0, path.length - 1));
  String? fromList;
  for (final Object? entry in observation.entries) {
    if (entry is! Map<String, Object?>) {
      continue;
    }
    final String at = jsonEncode(entry['path'] ?? const <Object?>[]);
    final Object? id = entry['entityId'];
    if (at == own && id is String && id.isNotEmpty) {
      return id;
    }
    final Object? ids = entry['entityIds'];
    final Object index = path.last;
    if (at == parent &&
        index is int &&
        ids is List<Object?> &&
        index < ids.length &&
        ids[index] is String) {
      fromList = ids[index]! as String;
    }
  }
  return fromList;
}

/// The rows in the data of [observation], in order.
List<SeenRow> rowsOf(Observation observation) {
  final List<SeenRow> rows = <SeenRow>[];
  void visit(Object? value, List<Object> path) {
    if (value is List<Object?>) {
      for (int i = 0; i < value.length; i++) {
        visit(value[i], <Object>[...path, i]);
      }
    } else if (value is Map<String, Object?>) {
      final String? table =
          observation.tables[path.whereType<String>().join('.')];
      final Object? id = value['id'];
      if (table != null && id is String) {
        rows.add(
          SeenRow('$table:${rowKey(id)}', path, entityIdAt(observation, path)),
        );
      }
      value.forEach(
        (String field, Object? child) => visit(child, <Object>[...path, field]),
      );
    }
  }

  visit(observation.data, <Object>[]);
  return rows;
}

/// A UUID without dashes, in lowercase: the service writes it that way.
String rowKey(String id) => id.replaceAll('-', '').toLowerCase();

/// Equality of JSON values; key order does not count and `3` equals `3.0`.
bool sameJson(Object? a, Object? b) => switch ((a, b)) {
  (final List<Object?> x, final List<Object?> y) =>
    x.length == y.length &&
        <int>[
          for (int i = 0; i < x.length; i++) i,
        ].every((int i) => sameJson(x[i], y[i])),
  (final Map<String, Object?> x, final Map<String, Object?> y) =>
    x.length == y.length &&
        x.keys.every((String k) => y.containsKey(k) && sameJson(x[k], y[k])),
  _ => a == b,
};

String _count(int n, String what) => '$n $what${n == 1 ? '' : 's'}';

String _some(Iterable<String> items) {
  final List<String> all = items.toList();
  return all.length <= 5
      ? all.join('; ')
      : '${all.take(5).join('; ')}; and ${all.length - 5} more';
}

/// Whether the responses of one connector carry metadata. [expected] is true for the connector
/// generated with `clientCache`.
CheckResult judgePresence(List<Observation> all, {required bool expected}) {
  if (all.isEmpty) {
    return const CheckResult(Status.inconclusive, 'No query answered.');
  }
  final int withIds = all.where((Observation o) => o.namesEntities).length;
  final String seen =
      '$withIds of ${_count(all.length, 'response')} name entities';
  if (!expected) {
    return CheckResult(
      Status.pass,
      '$seen on the connector without clientCache: '
      '${withIds == 0 ? 'clientCache decides whether ids are sent' : 'ids are sent without clientCache too'}.',
    );
  }
  if (withIds == 0) {
    final bool anything = all.any((Observation o) => o.extensions != null);
    return CheckResult(
      Status.fail,
      '$seen on the connector with clientCache '
      '(${anything ? 'extensions are there, in another form: see the lines above' : 'no extensions at all'}). '
      'The normalised cache would never be used.',
    );
  }
  return CheckResult(Status.pass, '$seen on the connector with clientCache.');
}

/// Whether the client's decoder and its normaliser take every response, and give each object the
/// id the raw metadata gives it.
CheckResult judgeParser(List<Observation> all) {
  final List<String> bad = <String>[];
  final List<String> inline = <String>[];
  int normalised = 0;
  int matched = 0;
  for (final Observation o in all) {
    if (o.extensions is Map<String, Object?> &&
        (o.extensions! as Map<String, Object?>)['dataConnect'] != null &&
        (o.extensions! as Map<String, Object?>)['dataConnect']
            is! List<Object?>) {
      bad.add('${o.label}: dataConnect is not a list');
      continue;
    }
    if (o.parsed.entityIdsMalformed) {
      bad.add('${o.label}: the client calls the metadata malformed');
      continue;
    }
    final NormalisedResult? result;
    try {
      result = normaliseResult(o.data, o.parsed.entityIds, (String id) => id);
    } on EntityMismatch {
      bad.add('${o.label}: the client says the metadata does not fit the data');
      continue;
    }
    final List<SeenRow> rows = rowsOf(o);
    inline.addAll(<String>[
      for (final SeenRow row in rows)
        if (row.entityId == null) '${o.label} at ${jsonEncode(row.path)}',
    ]);
    if (result == null) {
      if (rows.any((SeenRow row) => row.entityId != null)) {
        bad.add('${o.label}: ids are there and the client found none');
      }
      continue;
    }
    normalised++;
    final Map<String, String> byClient = _placedIds(result.refs);
    for (final SeenRow row in rows) {
      final String? id = row.entityId;
      if (id == null) {
        continue;
      }
      if (byClient[jsonEncode(row.path)] == id) {
        matched++;
      } else {
        bad.add(
          '${o.label}: the client does not place the id of ${jsonEncode(row.path)}',
        );
      }
    }
  }
  if (bad.isNotEmpty) {
    return CheckResult(Status.fail, '${_some(bad)}.');
  }
  if (normalised == 0) {
    return const CheckResult(
      Status.inconclusive,
      'No response names an entity: the client stores every result whole.',
    );
  }
  final String text =
      'The client reads all ${_count(all.length, 'response')}, normalises $normalised and places '
      '${_count(matched, 'object')} under the id the raw metadata gives';
  return inline.isEmpty
      ? CheckResult(Status.pass, '$text; every row has an id.')
      : CheckResult(
          Status.inconclusive,
          '$text, but these rows have no id and stay inline: ${_some(inline)}.',
        );
}

/// The ids the client put at each path, from the `refs` of a result whose keys are the ids.
Map<String, String> _placedIds(List<Object?> refs) {
  final Map<String, String> ids = <String, String>{};
  for (final Object? raw in refs) {
    final Map<String, Object?> ref = raw! as Map<String, Object?>;
    final List<Object?> path = ref['p']! as List<Object?>;
    final Object? list = ref['l'];
    if (list is List<Object?>) {
      for (int i = 0; i < list.length; i++) {
        ids[jsonEncode(<Object?>[...path, i])] =
            (list[i]! as Map<String, Object?>)['e']! as String;
      }
    } else {
      ids[jsonEncode(path)] = ref['e']! as String;
    }
  }
  return ids;
}

/// The entity ids of every row in [all].
Map<String, Set<String>> idsByRow(Iterable<Observation> all) {
  final Map<String, Set<String>> ids = <String, Set<String>>{};
  for (final Observation o in all) {
    for (final SeenRow row in rowsOf(o)) {
      final String? id = row.entityId;
      if (id != null) {
        (ids[row.row] ??= <String>{}).add(id);
      }
    }
  }
  return ids;
}

/// Whether, within one user's cache, a row always has one id and an id always means one row. The
/// fixture has a book and an author with the same primary key, and one list in two orders.
CheckResult judgeIdentity(List<Observation> all) {
  final Map<String, Set<String>> ids = idsByRow(all);
  if (ids.isEmpty) {
    return const CheckResult(Status.inconclusive, 'No row has an entity id.');
  }
  final Map<String, Set<String>> rows = <String, Set<String>>{};
  ids.forEach((String row, Set<String> of) {
    for (final String id in of) {
      (rows[id] ??= <String>{}).add(row);
    }
  });
  final int shared = rows.values.where((Set<String> r) => r.length > 1).length;
  if (shared > 0) {
    final bool acrossTables = rows.values.any(
      (Set<String> r) =>
          r.map((String row) => row.split(':').first).toSet().length > 1,
    );
    return CheckResult(
      Status.fail,
      '${_count(shared, 'entity id')} stand for more than one row'
      '${acrossTables ? ', in different tables' : ''}: the cache would merge unrelated rows.',
    );
  }
  final int unstable = ids.values.where((Set<String> i) => i.length > 1).length;
  if (unstable > 0) {
    return CheckResult(
      Status.fail,
      '${_count(unstable, 'row')} of ${ids.length} had more than one entity id for the same user: '
      'results would not share it.',
    );
  }
  final Set<String> keys = <String>{};
  final bool twins = ids.keys.any(
    (String row) => !keys.add(row.split(':').last),
  );
  return CheckResult(
    twins ? Status.pass : Status.inconclusive,
    '${_count(ids.length, 'row')}, ${_count(rows.length, 'entity id')}, one for one in every query'
    '${twins ? ', also for two tables with the same primary key' : '; no two tables with one primary key were seen'}.',
  );
}

/// Whether what the client puts back together equals what it received.
CheckResult judgeRebuild(List<Observation> all) {
  final List<String> bad = <String>[];
  int rebuilt = 0;
  for (final Observation o in all) {
    try {
      final NormalisedResult? result = normaliseResult(
        o.data,
        o.parsed.entityIds,
        (String id) => id,
      );
      if (result == null) {
        continue;
      }
      rebuilt++;
      final Map<String, Object?>? back = rebuildResult(
        result.skeleton,
        result.refs,
        result.entities,
      );
      if (back == null || !sameJson(back, o.data)) {
        bad.add('${o.label}: ${back == null ? 'a miss' : 'another value'}');
      }
    } on EntityMismatch {
      bad.add('${o.label}: not normalised');
    }
  }
  if (bad.isNotEmpty) {
    return CheckResult(Status.fail, '${_some(bad)}.');
  }
  return rebuilt == 0
      ? const CheckResult(Status.inconclusive, 'Nothing was normalised.')
      : CheckResult(
          Status.pass,
          '${_count(rebuilt, 'normalised result')} rebuilt equal to what was received.',
        );
}

/// Whether the same rows have the same ids in [first] and [second]: a measurement, no answer of
/// which is wrong for the client (each user and each connector has a cache of its own).
CheckResult compareIds(
  Iterable<Observation> first,
  Iterable<Observation> second, {
  required String between,
}) {
  final Map<String, Set<String>> a = idsByRow(first);
  final Map<String, Set<String>> b = idsByRow(second);
  final List<String> common = a.keys.where(b.containsKey).toList();
  if (common.isEmpty) {
    return CheckResult(
      Status.inconclusive,
      'No row has an entity id on both sides ($between).',
    );
  }
  final int same = common
      .where((String row) => a[row]!.intersection(b[row]!).isNotEmpty)
      .length;
  return CheckResult(
    Status.pass,
    same == common.length
        ? 'Measured: the SAME id $between, for all ${_count(common.length, 'common row')}.'
        : 'Measured: the ids DIFFER $between, for ${common.length - same} of '
              '${_count(common.length, 'common row')}.',
  );
}

/// What stands in the metadata for an empty list, a null object and an object that is not a row.
/// [paths] are the paths to look at; each must exist in the data of its observation.
CheckResult judgeEmpty(List<(Observation, List<Object>)> paths) {
  final Set<String> seen = <String>{};
  bool bad = false;
  for (final (Observation o, List<Object> path) in paths) {
    final String at = jsonEncode(path);
    final Iterable<Map<String, Object?>> entries = o.entries
        .whereType<Map<String, Object?>>()
        .where((Map<String, Object?> e) => jsonEncode(e['path']) == at);
    final bool id = entries.any(
      (Map<String, Object?> e) =>
          (e['entityId'] ?? '') != '' ||
          (e['entityIds'] is List<Object?> &&
              (e['entityIds']! as List<Object?>).isNotEmpty),
    );
    bad = bad || id;
    // The same place in several elements of a list is said once.
    seen.add(
      '${o.query} ${path.map((Object s) => s is int ? '[i]' : s).join('.')}: ${entries.isEmpty
          ? 'no entry'
          : id
          ? 'an entry WITH an id'
          : 'an entry without an id'}',
    );
  }
  return CheckResult(
    paths.isEmpty
        ? Status.inconclusive
        : bad
        ? Status.fail
        : Status.pass,
    paths.isEmpty ? 'No such value was received.' : '${seen.join('; ')}.',
  );
}

/// Which [field] values (`maxAge`, `action`) the entries carry.
Set<String> valuesOf(Iterable<Observation> all, String field) => <String>{
  for (final Observation o in all)
    for (final Object? entry in o.entries)
      if (entry is Map<String, Object?> && entry[field] is String)
        entry[field]! as String,
};
