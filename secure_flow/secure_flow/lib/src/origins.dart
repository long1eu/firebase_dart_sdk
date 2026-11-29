// The https origins a loopback form answer may come from. Not exported.

/// The origin of [uri] (`https://<host>[:<port>]`, [Uri.origin]) after checking that it is one: an
/// `https` URI with a host, no user info, a path that is empty or `/`, no query and no fragment.
/// Throws an [ArgumentError] naming [name] otherwise.
String checkedHttpsOrigin(Uri uri, String name) {
  if (!uri.isScheme('https') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      (uri.path.isNotEmpty && uri.path != '/') ||
      uri.hasQuery ||
      uri.hasFragment) {
    throw ArgumentError.value(
      uri.toString(),
      name,
      'must be an https origin (https://<host>[:<port>], no path, query or fragment)',
    );
  }
  return uri.origin;
}

/// The origin of the value of an `Origin` header, read as [checkedHttpsOrigin] reads it, or null
/// when it is not an https origin (`null`, `http://...`, a path, something that does not parse).
String? httpsOriginOf(String header) {
  final Uri? uri = Uri.tryParse(header.trim());
  if (uri == null) {
    return null;
  }
  try {
    return checkedHttpsOrigin(uri, 'origin');
  } on ArgumentError {
    return null;
  }
}
