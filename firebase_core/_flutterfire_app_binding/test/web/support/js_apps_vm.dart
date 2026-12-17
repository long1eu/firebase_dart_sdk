// The Chrome tests do not run on the VM; this stands in for the browser side
// so that the VM never compiles it.

bool get hasJsSdk => throw UnsupportedError('browser only');

void jsInitializeApp(String name, Map<String, String> config) =>
    throw UnsupportedError('browser only');
