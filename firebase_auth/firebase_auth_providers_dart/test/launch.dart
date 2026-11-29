// What a browser does with the address a loopback presenter is shown: the server answers its
// one GET with a redirect to the URL of the flow.

import 'dart:io';

/// Fetches the launch address [shown] once and returns the URL of the flow it redirects to.
Future<Uri> followLaunch(Uri shown) async {
  final HttpClient client = HttpClient();
  try {
    final HttpClientRequest request = await client.getUrl(shown);
    request.followRedirects = false;
    final HttpClientResponse response = await request.close();
    await response.drain<void>();
    if (response.statusCode != HttpStatus.found) {
      throw StateError('The launch address answered ${response.statusCode}.');
    }
    return Uri.parse(response.headers.value(HttpHeaders.locationHeader)!);
  } finally {
    client.close(force: true);
  }
}
