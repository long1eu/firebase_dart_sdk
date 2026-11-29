// What a browser does with the address a loopback presenter is shown: the server answers its
// one GET with a redirect to the URL of the flow.

import 'dart:io';

import 'package:secure_flow/src/loopback_settings.dart';

/// Makes the loopback server of every run of this test file take an answer at once: without it
/// each run waits until 2 seconds have passed since the launch address was fetched. A test of
/// that wait sets its own time with a [LoopbackSettings].
void answersAtOnce() => LoopbackSettings.launchHoldOfTests = Duration.zero;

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
