// The Chrome tests do not run on the VM (they are marked for the browser); this stands in for the browser side so
// that the VM never compiles it.

import 'package:http/http.dart' as http;

String externalRequests() => throw UnsupportedError('browser only');

Future<void> setUpWebAuth({
  required bool official,
  required http.Client client,
}) => throw UnsupportedError('browser only');

void registerHoldComponent() => throw UnsupportedError('browser only');

void Function() holdJsDelete({bool reject = false}) =>
    throw UnsupportedError('browser only');

void jsInitializeApp(String name, Map<String, String> config) =>
    throw UnsupportedError('browser only');
