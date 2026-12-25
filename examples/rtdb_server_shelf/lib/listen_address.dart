import 'dart:io';

/// The address to listen on that [environment] describes
/// (`Platform.environment` by default): `HOST` when it is set, every interface
/// on Cloud Run (it sets `K_SERVICE` and needs that), otherwise loopback, which
/// only this machine reaches. The API has no sign-in of its own.
Object listenAddress({Map<String, String>? environment}) {
  final Map<String, String> env = environment ?? Platform.environment;
  final String host = env['HOST'] ?? '';
  if (host.isNotEmpty) {
    return host;
  }
  return (env['K_SERVICE'] ?? '').isEmpty
      ? InternetAddress.loopbackIPv4
      : InternetAddress.anyIPv4;
}
