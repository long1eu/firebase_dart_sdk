/// The results of the kit, and what may be printed of a response.
library;

import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';

/// The outcome of a check.
enum Status {
  /// The service did what the client relies on, or a measurement gave an answer.
  pass('PASS'),

  /// The service or the client did something the client does not handle.
  fail('FAIL'),

  /// The check could not tell; it says nothing against the client.
  inconclusive('INCONCLUSIVE'),

  /// The check did not run; the summary says why.
  skipped('SKIPPED');

  const Status(this.label);

  final String label;
}

/// The result of one check.
class CheckResult {
  const CheckResult(this.status, this.summary);

  final Status status;

  /// What was observed; already redacted.
  final String summary;
}

/// Turns what a server sent into text that may be printed.
///
/// Values become digests that are stable within one run: equal values give equal digests, so
/// entity ids can be compared by eye. The digests are keyed with a random key that is never
/// printed, so a guessed value cannot be checked against a report.
class Redactor {
  Redactor({List<int>? key}) : _hmac = Hmac(sha256, key ?? _randomKey());

  final Hmac _hmac;
  final Map<String, String> _secrets = <String, String>{};

  static List<int> _randomKey() {
    final math.Random random = math.Random.secure();
    return <int>[for (int i = 0; i < 32; i++) random.nextInt(256)];
  }

  /// Replaces [value] by `<label>` wherever it appears in [text].
  void addSecret(String? value, String label) {
    if (value != null && value.isNotEmpty) {
      _secrets[value] = '<$label>';
    }
  }

  /// Eight hexadecimal digits that stand for [value].
  String _digest(Object? value) =>
      _hmac.convert(utf8.encode(jsonEncode(value))).toString().substring(0, 8);

  /// The digest of the entity id [id], with its length.
  String entityId(String id) =>
      id.isEmpty ? '""' : 'id#${_digest(id)}(${id.length})';

  static final RegExp _name = RegExp(r'^[A-Za-z_][A-Za-z0-9_]{0,63}$');

  /// The field name [name], or its digest when it does not look like one.
  String fieldName(String name) =>
      _name.hasMatch(name) ? name : 'name#${_digest(name)}';

  /// [json] with its field names kept and its values replaced: `s#` a string, `n#` a number.
  /// Null, booleans and the shape stay.
  Object? value(Object? json) => switch (json) {
    null || bool() => json,
    final String text => 's#${_digest(text)}',
    final num number => 'n#${_digest(number)}',
    final List<Object?> list => <Object?>[
      for (final Object? element in list) value(element),
    ],
    final Map<String, Object?> map => <String, Object?>{
      for (final MapEntry<String, Object?> entry in map.entries)
        fieldName(entry.key): value(entry.value),
    },
    _ => '<${json.runtimeType}>',
  };

  /// One entry of `extensions.dataConnect` as one line. Known fields are readable; the value of
  /// anything else is replaced.
  String entry(Object? raw) {
    if (raw is! Map<String, Object?>) {
      return 'NOT AN OBJECT: ${jsonEncode(value(raw))}';
    }
    final StringBuffer line = StringBuffer(
      raw.containsKey('path') ? _path(raw['path']) : '(no path)',
    );
    for (final MapEntry<String, Object?> field in raw.entries) {
      switch ((field.key, field.value)) {
        case ('path', _):
          break;
        case ('entityId', final String id):
          line.write(' entityId=${entityId(id)}');
        case ('entityIds', final List<Object?> ids):
          line.write(
            ' entityIds=[${ids.map((Object? id) => id is String ? entityId(id) : '${value(id)}').join(', ')}]',
          );
        case ('action', final String action) when _name.hasMatch(action):
          line.write(' action=$action');
        case ('maxAge', final String age)
            when RegExp(r'^[0-9.]{1,20}s$').hasMatch(age):
          line.write(' maxAge=$age');
        case (final String key, final Object? other):
          line.write(' ${fieldName(key)}=${jsonEncode(value(other))}');
      }
    }
    return line.toString();
  }

  String _path(Object? path) {
    if (path is! List<Object?>) {
      return 'path=${jsonEncode(value(path))}';
    }
    return jsonEncode(<Object?>[
      for (final Object? segment in path)
        switch (segment) {
          final String name => fieldName(name),
          final num index => index,
          _ => value(segment),
        },
    ]);
  }

  static final RegExp _control = RegExp('[\u0000-\u001f\u007f-\u009f]+');
  static final List<(RegExp, String)> _patterns = <(RegExp, String)>[
    (RegExp(r'eyJ[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]*){1,2}'), '<token redacted>'),
    (RegExp(r'AIza[A-Za-z0-9_-]{20,}'), '<API key redacted>'),
    (RegExp(r'ya29\.[A-Za-z0-9_.-]+'), '<token redacted>'),
    (RegExp(r'[Bb]earer +[^\s"]+'), '<token redacted>'),
    (RegExp(r'[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+\.[A-Za-z0-9.-]+'), '<email>'),
    (RegExp('[A-Za-z0-9_-]{80,}'), '<long text redacted>'),
  ];
  static final RegExp _rowId = RegExp(
    r'\b(?:[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}|[0-9a-fA-F]{32,64})\b',
  );

  /// The server's [message] without tokens, keys, email addresses and row ids, on one line, cut
  /// after [limit] characters. The cut comes last, so no part of a secret is left at its end.
  String text(String message, {int limit = 600}) {
    String out = message.replaceAll(_control, ' ');
    // The longest first: one secret may contain another.
    final List<String> secrets = _secrets.keys.toList()
      ..sort((String a, String b) => b.length.compareTo(a.length));
    for (final String secret in secrets) {
      out = out.replaceAll(secret, _secrets[secret]!);
    }
    for (final (RegExp pattern, String label) in _patterns) {
      out = out.replaceAll(pattern, label);
    }
    out = out.replaceAllMapped(
      _rowId,
      (Match match) => 'row#${_digest(match[0])}',
    );
    return out.length <= limit ? out : '${out.substring(0, limit)}...';
  }

  /// The error [body]: its JSON with every text through [text], and `debugDetails` (which can
  /// hold SQL with its parameters) replaced by its length; a body that is not JSON through [text].
  String errorBody(String body) {
    try {
      return text(jsonEncode(_errorValue(jsonDecode(body))), limit: 1500);
    } on FormatException {
      return text(body);
    }
  }

  Object? _errorValue(Object? json) => switch (json) {
    final String message => text(message),
    final List<Object?> list => <Object?>[
      for (final Object? element in list) _errorValue(element),
    ],
    final Map<String, Object?> map => <String, Object?>{
      for (final MapEntry<String, Object?> entry in map.entries)
        text(entry.key): switch ((entry.key, entry.value)) {
          ('debugDetails', final String details) when details.isNotEmpty =>
            '<${details.length} characters>',
          (_, final Object? value) => _errorValue(value),
        },
    },
    _ => json,
  };
}
