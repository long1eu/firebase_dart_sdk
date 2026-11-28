/// The parts every native presenter of `secure_flow_flutter` shares, for presenter packages built
/// on it (such as `secure_flow_flutter_facebook`): the provider-app method channel with its busy
/// guard and cancel ([ProviderAppChannel]), the mapping of native errors ([providerAppFailure]),
/// and the nonce checks ([checkedHashedNonce], [checkedIdToken]).
///
/// Apps do not need this library; they use `package:secure_flow_flutter/secure_flow_flutter.dart`.
library;

import 'package:secure_flow_flutter/src/provider_app_channel.dart';

export 'package:secure_flow_flutter/src/provider_app_channel.dart'
    show
        ProviderAppChannel,
        checkedHashedNonce,
        checkedIdToken,
        providerAppFailure;
export 'package:secure_flow_flutter/src/provider_app_exception.dart';
