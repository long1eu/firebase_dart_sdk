/// [value] as a JSON object, or null.
Map<String, Object?>? asObject(Object? value) {
  if (value is Map<String, Object?>) {
    return value;
  }
  return null;
}

/// [value] as a JSON object of string to string, or null when it is not one or a value is not a string.
Map<String, String>? asStringMap(Object? value) {
  if (value is! Map<String, Object?>) {
    return null;
  }
  final Map<String, String> result = <String, String>{};
  for (final MapEntry<String, Object?> entry in value.entries) {
    final Object? text = entry.value;
    if (text is! String) {
      return null;
    }
    result[entry.key] = text;
  }
  return result;
}

/// [value] as a JSON array of strings, or null when it is not one or an element is not a string.
List<String>? asStringList(Object? value) {
  if (value is! List<Object?>) {
    return null;
  }
  final List<String> result = <String>[];
  for (final Object? element in value) {
    if (element is! String) {
      return null;
    }
    result.add(element);
  }
  return result;
}

/// True when [object] has no [key], or its value is a string.
bool isOptionalString(Map<String, Object?> object, String key) =>
    !object.containsKey(key) || object[key] is String;
