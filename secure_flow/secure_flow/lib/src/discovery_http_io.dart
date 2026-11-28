// The dart:io HTTP layer of OidcDiscovery. Not exported.

import 'dart:async';
import 'dart:io';

import 'package:secure_flow/src/discovery.dart';

/// One GET with `dart:io`'s `HttpClient`: certificates checked, redirects not followed, the
/// client closed (forcibly) when [abort] completes.
Future<OidcHttpResponse> defaultHttpGet(
  Uri url,
  Map<String, String> headers,
  Future<void> abort,
) async {
  final HttpClient client = HttpClient();
  unawaited(abort.then<void>((_) => client.close(force: true)));
  final HttpClientRequest request = await client.getUrl(url);
  request.followRedirects = false;
  headers.forEach(request.headers.set);
  final HttpClientResponse response = await request.close();
  final Map<String, String> values = <String, String>{};
  response.headers.forEach((String name, List<String> list) {
    values[name] = list.join(', ');
  });
  return OidcHttpResponse(
    statusCode: response.statusCode,
    headers: values,
    body: response,
  );
}
