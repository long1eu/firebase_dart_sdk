// What a browser does with the address a loopback presenter is shown: the server answers its
// one GET with a redirect to the URL of the flow.

import 'dart:io';

import 'package:secure_flow/src/loopback_settings.dart';

/// Runs [body] so that the loopback server of every run that starts inside it takes an answer at
/// once: without it each run waits until 3 seconds have passed since the launch address was
/// fetched. The setting is in the zone of [body] only; `at_once.dart` has a `test` that does
/// this for every test of a file. A test of that wait sets its own time with a
/// [LoopbackSettings].
R answeringAtOnce<R>(R Function() body) =>
    const LoopbackSettings(launchHold: Duration.zero).run(body);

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
