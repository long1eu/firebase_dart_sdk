/// How long a sign-in waits for the browser, for the tests of this package.
library;

/// When set, replaces the time a sign-in waits for the answer of the browser
/// (one minute without an exchange endpoint, two minutes with one).
///
/// Only the tests of this package set it; it is not exported.
Duration? signInTimeoutOverride;
