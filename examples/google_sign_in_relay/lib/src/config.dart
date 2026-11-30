/// What the function is configured with. [BadConfig] names the parameter, never its value.
final class RelayConfig {
  /// Checks both values.
  RelayConfig({required this.clientId, required this.clientSecret}) {
    if (!_clientId.hasMatch(clientId)) {
      throw const BadConfig('GOOGLE_OAUTH_CLIENT_ID');
    }
    if (!_clientSecret.hasMatch(clientSecret)) {
      throw const BadConfig('GOOGLE_OAUTH_DESKTOP_SECRET');
    }
  }

  static final RegExp _clientId = RegExp(
    r'^[0-9]{6,20}-[a-z0-9]{32}\.apps\.googleusercontent\.com$',
  );

  /// The shape of every secret Google's console makes now: 35 characters, no white space.
  static final RegExp _clientSecret = RegExp(r'^GOCSPX-[A-Za-z0-9_-]{28}$');

  /// The only client the relay speaks for.
  final String clientId;

  /// Its secret.
  final String clientSecret;

  @override
  String toString() => 'RelayConfig';
}

/// A parameter that is missing or has the wrong shape.
final class BadConfig implements Exception {
  /// For the parameter [name].
  const BadConfig(this.name);

  /// The name of the parameter.
  final String name;

  @override
  String toString() => 'BadConfig: $name';
}
