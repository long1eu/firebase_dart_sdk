/// Which build answers, sent as `x-build`. The deploy script writes a new one into its copy.
const String buildId = 'dev';

/// Who sends it as `x-relay-check` is told by which address the relay counts them, and nothing else.
/// The deploy script writes a random one; empty, nobody is told.
const String checkKey = '';
