/// Browser round trips for desktop apps and command line tools: a flow opens a URL for the person
/// (or asks at the terminal, or hands over to the provider's app) and returns a typed result.
///
/// * A [SecureFlow] is self-contained: what to open or serve, which request answers it, how that
///   request becomes a result, and which presenter kinds fit it, best first. Built in:
///   [OAuthFlow] (an OAuth sign-in: the redirect of a code request, or the tokens of a provider
///   app; [OAuthFlow.discovery] reads the endpoints from the issuer's discovery document,
///   [OidcDiscovery]), [RecaptchaFlow] (a reCAPTCHA v2 or Enterprise token), [CodeEntryFlow] (a code the
///   person types), [FacebookDeviceFlow] (Facebook Login for Devices: a code the person types on
///   another device while the flow polls Facebook; no browser here) and [AppleWebFlow] (Sign in
///   with Apple on Windows, Linux and the command line, through an [AppleRelay] the app supplies).
/// * A [SecurePresenter] is a way to show a flow and collect its answer, with a
///   [SecurePresenterKind]: [SystemBrowserPresenter], [ConsolePresenter], [CallbackPresenter],
///   [DeviceCodeCallbackPresenter] (a device code shown by the app),
///   [InPageRecaptchaPresenter] (a reCAPTCHA in the page of a web app), or a
///   [ProviderAppPresenter] or [RecaptchaPresenter] of your own.
/// * [SecureFlow.run] picks the best presenter of the [SecureEnvironment] for the flow, or checks
///   the one you pass.
///
/// ```dart
/// import 'package:secure_flow/secure_flow.dart';
///
/// Future<void> main() async {
///   final String code = await const CodeEntryFlow(prompt: 'The code from the email').run();
///   print(code.length);
/// }
/// ```
///
/// The library compiles on the web. There the loopback server and its presenters throw an
/// [UnsupportedError], and [SecureEnvironment.current] offers an [InPageRecaptchaPresenter], so a
/// [RecaptchaFlow] runs in the app's own page; [InPageRecaptchaPresenter] throws an
/// [UnsupportedError] everywhere else. [OidcDiscovery] needs an `httpGet` on the web, and
/// [FileOidcConfigurationCache] throws an [UnsupportedError] there; so does [FacebookDeviceFlow]
/// without a `post`.
library;

import 'package:secure_flow/src/device_code.dart';
import 'package:secure_flow/src/discovery.dart';
import 'package:secure_flow/src/environment.dart';
import 'package:secure_flow/src/file_cache_stub.dart'
    if (dart.library.io) 'package:secure_flow/src/file_cache_io.dart';
import 'package:secure_flow/src/flow.dart';
import 'package:secure_flow/src/flows/apple_web_flow.dart';
import 'package:secure_flow/src/flows/code_entry_flow.dart';
import 'package:secure_flow/src/flows/facebook_device_flow.dart';
import 'package:secure_flow/src/flows/oauth_flow.dart';
import 'package:secure_flow/src/flows/recaptcha_flow.dart';
import 'package:secure_flow/src/in_page_presenter_stub.dart'
    if (dart.library.io) 'package:secure_flow/src/in_page_presenter_stub.dart'
    if (dart.library.js_interop) 'package:secure_flow/src/in_page_presenter_web.dart';
import 'package:secure_flow/src/presenter.dart';
import 'package:secure_flow/src/presenters_stub.dart'
    if (dart.library.io) 'package:secure_flow/src/presenters_io.dart';

export 'package:secure_flow/src/device_code.dart';
export 'package:secure_flow/src/discovery.dart'
    show
        MemoryOidcConfigurationCache,
        OidcCacheEntry,
        OidcConfiguration,
        OidcConfigurationCache,
        OidcDiscovery,
        OidcDiscoveryException,
        OidcDiscoveryFailureReason,
        OidcHttpGet,
        OidcHttpResponse,
        maxDiscoveryDocumentBytes;
export 'package:secure_flow/src/environment.dart';
export 'package:secure_flow/src/errors.dart';
export 'package:secure_flow/src/file_cache_stub.dart'
    if (dart.library.io) 'package:secure_flow/src/file_cache_io.dart';
export 'package:secure_flow/src/flow.dart';
export 'package:secure_flow/src/flows/apple_web_flow.dart';
export 'package:secure_flow/src/flows/code_entry_flow.dart';
export 'package:secure_flow/src/flows/facebook_device_flow.dart';
export 'package:secure_flow/src/flows/oauth_flow.dart';
export 'package:secure_flow/src/flows/recaptcha_flow.dart';
export 'package:secure_flow/src/in_page_presenter_stub.dart'
    if (dart.library.io) 'package:secure_flow/src/in_page_presenter_stub.dart'
    if (dart.library.js_interop) 'package:secure_flow/src/in_page_presenter_web.dart';
export 'package:secure_flow/src/presenter.dart';
export 'package:secure_flow/src/presenters_stub.dart'
    if (dart.library.io) 'package:secure_flow/src/presenters_io.dart';
