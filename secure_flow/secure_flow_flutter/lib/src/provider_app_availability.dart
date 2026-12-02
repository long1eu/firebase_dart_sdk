/// Whether a presenter of this package can sign in on this device, as the native side reported it
/// to the presenter's `create`. One value, so that an app can tell "old iOS" from "plugin not
/// linked" from "wrong platform" when it logs why a sign-in button is hidden.
///
/// New values may be added in any minor release: a `switch` over this enum needs a `default` (or
/// wildcard) branch.
enum ProviderAppAvailability {
  /// The provider's SDK can run here and, for a provider that needs configuration, it is
  /// configured.
  available,

  /// The platform has no implementation of the provider (the web, or an operating system other
  /// than the ones the presenter lists).
  unsupportedPlatform,

  /// The platform is supported, but its version is older than the provider's SDK needs (for Apple,
  /// iOS 15 or macOS 10.15).
  unsupportedVersion,

  /// The native side did not answer as expected: the app was not rebuilt after the package was
  /// added, or the answer came from another platform or was malformed.
  pluginMissing,

  /// The native side is there, but the provider's SDK is not configured (for Facebook: the app id,
  /// the client token and the App Events settings).
  notConfigured,
}
