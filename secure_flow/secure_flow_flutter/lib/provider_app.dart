/// For presenter packages, not apps: the parts every native presenter of `secure_flow_flutter`
/// shares, for packages that add another provider on top of it. Apps use
/// `package:secure_flow_flutter/secure_flow_flutter.dart`, and this library may change between
/// minor versions.
///
/// * [ProviderAppChannel]: the provider-app method channel with its busy guard, its generations,
///   the cancel of an abandoned sign-in, the mapping of native error codes to `secure_flow` errors
///   and [ProviderAppSignInException] (`failureOf`), and the nonce checks before and after the
///   native call (`checkedHashedNonce`, `checkedIdToken`).
/// * [ProviderAppMessages]: the texts of the errors a channel makes.
///
/// The generation contract. Every `signIn` call carries an integer `generation`, unique per
/// channel object: each channel starts its counter at a secure random value in a range of 2^30,
/// so that a hot restart (a new channel, while the native side keeps its request) is unlikely to
/// reuse the number of a live native request. The native side must keep it with the request it
/// starts, answer a `cancel` only for the request of that generation, and start no second request
/// while one may still be on screen (answer `busy`: it has one slot per engine, whichever channel
/// object asked). A late answer of an old request cannot complete a newer sign-in in any case,
/// because each method call has its own reply; what the generation protects is the cancel:
/// without it, a cancel of an abandoned sign-in could close a newer one. A native side (or another
/// caller of the channel) that ignores the generation gets no such protection.
///
/// @docImport 'package:secure_flow_flutter/src/provider_app_channel.dart';
/// @docImport 'package:secure_flow_flutter/src/provider_app_exception.dart';
/// @docImport 'package:secure_flow_flutter/src/provider_app_messages.dart';
library;

export 'package:secure_flow_flutter/src/provider_app_availability.dart';
export 'package:secure_flow_flutter/src/provider_app_channel.dart'
    show ProviderAppChannel;
export 'package:secure_flow_flutter/src/provider_app_exception.dart';
export 'package:secure_flow_flutter/src/provider_app_messages.dart';
