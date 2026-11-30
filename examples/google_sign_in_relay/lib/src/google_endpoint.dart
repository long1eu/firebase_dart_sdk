// The only place Google is named. The socket tests replace this file, and nothing else, by one that
// points at a fake Google on localhost.
import 'dart:io';

/// Google's token endpoint. Nothing of a request, the environment or the configuration changes it.
final Uri tokenEndpoint = Uri.https('oauth2.googleapis.com', '/token');

/// A client for one call. No proxy (`HttpClient` would take one from the environment), and TLS
/// checked against the roots of the platform and nothing else.
HttpClient newGoogleClient() => HttpClient()..findProxy = (_) => 'DIRECT';
