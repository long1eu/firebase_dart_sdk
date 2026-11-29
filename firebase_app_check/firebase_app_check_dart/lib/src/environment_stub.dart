/// The process environment. The web has none.
Map<String, String> processEnvironment() => throw UnsupportedError(
  'DebugAppCheckProvider.fromProcessEnvironment needs the process environment, which the web does not '
  'have. Pass the debug token to the constructor.',
);
