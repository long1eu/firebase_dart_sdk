/// What the tests of products use, apart from the main library.
///
/// **Not for application code.** `fakeRequestTokens` gives tokens that did not come from a
/// `TokenSource`, so the code under test can be handed tokens without the rules of a fetch.
library;

export 'src/tokens.dart' show fakeRequestTokens;
