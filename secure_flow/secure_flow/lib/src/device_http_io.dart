// The dart:io HTTP layer of FacebookDeviceFlow. Not exported.

import 'dart:async';
import 'dart:io';

import 'package:secure_flow/src/flows/facebook_device_flow.dart';

/// One form POST with `dart:io`'s `HttpClient`: certificates checked, redirects not followed, the
/// client closed (forcibly) when [abort] completes.
Future<DeviceHttpResponse> defaultDevicePost(
  Uri url,
  Map<String, String> form,
  Future<void> abort,
) async {
  final HttpClient client = HttpClient();
  unawaited(abort.then<void>((_) => client.close(force: true)));
  final HttpClientRequest request = await client.postUrl(url);
  request.followRedirects = false;
  request.headers.contentType = ContentType(
    'application',
    'x-www-form-urlencoded',
    charset: 'utf-8',
  );
  request.headers.set(HttpHeaders.acceptHeader, 'application/json');
  request.write(Uri(queryParameters: form).query);
  final HttpClientResponse response = await request.close();
  return DeviceHttpResponse(statusCode: response.statusCode, body: response);
}
