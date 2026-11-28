// Where the browser tests find the Data Connect emulator.
//
// A browser test cannot read the environment, so tool/test_browser_data_connect.sh writes the
// address of the emulator it started ("host:port") to test/browser/emulator_host.txt, which the test
// runner serves with the package. The file is resolved from the test root (the path before the last
// `test/` segment of the page's URL), so a test in test/integration/ finds it as well as one in
// test/browser/. Without the file (a local run) the emulator tests skip with a reason; the script
// fails when its emulator run shows a skip, so CI cannot pass that way.
//
// Use it at the top of an async `main()`, before the tests are declared, so that `skip:` sees the result:
//
//     Future<void> main() async {
//       await loadEmulatorHost();
//       test('...', () {...}, tags: 'emulator', skip: emulatorSkipReason);
//     }

import 'package:http/http.dart' as http;

String? _host;
Future<void>? _loading;

Uri _hostFileUri() {
  final List<String> segments = Uri.base.pathSegments;
  final int testIndex = segments.lastIndexOf('test');
  if (testIndex < 0) {
    return Uri.base.resolve('/test/browser/emulator_host.txt');
  }
  return Uri.base.replace(
    pathSegments: <String>[
      ...segments.sublist(0, testIndex),
      'test',
      'browser',
      'emulator_host.txt',
    ],
    query: '',
    fragment: '',
  );
}

/// Reads test/browser/emulator_host.txt; await it in `main()` before declaring tests. Later calls
/// wait for the first.
Future<void> loadEmulatorHost() => _loading ??= () async {
  final http.Client client = http.Client();
  try {
    final http.Response response = await client.get(_hostFileUri());
    final String body = response.body.trim();
    _host = response.statusCode == 200 && body.isNotEmpty ? body : null;
  } on http.ClientException {
    _host = null;
  } finally {
    client.close();
  }
}();

/// The emulator address as "host:port", or null when [loadEmulatorHost] found no file.
String? get emulatorHost => _host;

/// The reason to skip an emulator test when there is no emulator address, or null when there is one.
///
/// Read it after `await loadEmulatorHost()`; a test passes it as `skip:`.
String? get emulatorSkipReason => _host == null
    ? 'test/browser/emulator_host.txt is missing: run the browser tests with '
          'tool/test_browser_data_connect.sh.'
    : null;
