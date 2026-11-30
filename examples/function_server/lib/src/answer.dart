import 'dart:convert';

/// A status and a whole body, JSON.
typedef Answer = (int status, List<int> body);

final List<int> _empty = utf8.encode('{}');

/// [status] with the body `{}`.
Answer plain(int status) => (status, _empty);

/// 504, made before anything can go wrong.
final Answer unavailable = plain(504);
