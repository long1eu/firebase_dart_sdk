import Flutter
import UIKit

#if canImport(FacebookLogin)
  import FacebookCore
  import FacebookLogin
#else
  import FBSDKCoreKit
  import FBSDKLoginKit
#endif

/// Runs a Limited Login and reads its result. The plugin's default is Meta's LoginManager;
/// RunnerTests pass a fake.
protocol FacebookLoginRunning {
  func logIn(
    from viewController: UIViewController, configuration: LoginConfiguration,
    completion: @escaping (LoginResult) -> Void)

  /// The ID token of the login that just succeeded (the SDK sets it before calling back).
  func currentIDToken() -> String?

  /// Ends the SDK's own session: the app signs in to Firebase, not to the SDK.
  func logOut()
}

/// LoginManager, made on the first login, once the SDK is initialised.
final class FacebookLoginManagerRunner: FacebookLoginRunning {
  private lazy var manager = LoginManager()

  func logIn(
    from viewController: UIViewController, configuration: LoginConfiguration,
    completion: @escaping (LoginResult) -> Void
  ) {
    manager.logIn(viewController: viewController, configuration: configuration, completion: completion)
  }

  func currentIDToken() -> String? {
    AuthenticationToken.current?.tokenString
  }

  func logOut() {
    manager.logOut()
  }
}

/// The native side of secure_flow_flutter_facebook on iOS: Facebook Limited Login on the method
/// channel `secure_flow_flutter/facebook`.
///
/// The SDK starts on the first sign-in (not at launch, not when the app asks whether it is
/// configured), and only when Info.plist configures it (FacebookSignInMapping.isConfigured). The
/// plugin forwards the return URL of the Facebook app or of the browser (scheme `fb<app id>`, and
/// no other) to the SDK, from the app delegate and from the scene delegate. After a successful
/// login it reads the ID token and logs out of the SDK, so the SDK keeps no session of its own.
///
/// One sign-in at a time per engine (one plugin instance each). A `cancel` answers the pending
/// sign-in with `appCanceled` at once (the code of a cancel by the app). The SDK cannot close its login screen, so the plugin stays
/// busy until the SDK calls back for that login (when the person closes the screen or comes back
/// to the app; the SDK reports both as a cancel), then drops that late answer and is free: no
/// second login starts while the first may still be on screen.
///
/// Nothing here logs: no print, NSLog or os_log, so no token or nonce reaches the system log.
public class SecureFlowFlutterFacebookPlugin: NSObject, FlutterPlugin,
  FlutterSceneLifeCycleDelegate
{
  /// The login the SDK may still be showing, or nil. Kept after a cancel answered it, until the
  /// SDK calls back.
  var active: FacebookSignInRequest?

  private let isConfigured: () -> Bool
  private let presenter: () -> UIViewController?
  private let runner: FacebookLoginRunning
  private let startSDK: () -> Void

  /// Whether this process started the SDK. Before that, no URL is forwarded to it.
  private static var sdkStarted = false

  init(
    isConfigured: @escaping () -> Bool = FacebookSignInMapping.isConfiguredByInfoPlist,
    presenter: @escaping () -> UIViewController?,
    runner: FacebookLoginRunning = FacebookLoginManagerRunner(),
    startSDK: @escaping () -> Void = SecureFlowFlutterFacebookPlugin.startSDK
  ) {
    self.isConfigured = isConfigured
    self.presenter = presenter
    self.runner = runner
    self.startSDK = startSDK
  }

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "secure_flow_flutter/facebook", binaryMessenger: registrar.messenger())
    let plugin = SecureFlowFlutterFacebookPlugin(presenter: { [weak registrar] in
      FacebookSignInMapping.presenter(flutterViewController: registrar?.viewController)
    })
    registrar.addMethodCallDelegate(plugin, channel: channel)
    registrar.addApplicationDelegate(plugin)
    registrar.addSceneDelegate(plugin)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "availability":
      result(["platform": "ios", "configured": isConfigured()])
    case "signIn":
      signIn(call.arguments, result: result)
    case "cancel":
      if let args = call.arguments as? [String: Any], let generation = args["generation"] as? Int,
        let request = active, request.generation == generation
      {
        request.finish(.failure(FacebookSignInFailure("appCanceled")))
      }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func signIn(_ arguments: Any?, result: @escaping FlutterResult) {
    guard isConfigured() else {
      result(Self.error(FacebookSignInFailure("unavailable")))
      return
    }
    guard active == nil else {
      result(Self.error(FacebookSignInFailure("busy")))
      return
    }
    guard let args = arguments as? [String: Any],
      let generation = args["generation"] as? Int,
      let nonce = args["nonce"] as? String, FacebookSignInMapping.isHashedNonce(nonce),
      let permissions = FacebookSignInMapping.permissions(args["permissions"]),
      // Limited Login: an ID token whose nonce claim is this nonce, unchanged.
      let configuration = LoginConfiguration(
        permissions: permissions, tracking: .limited, nonce: nonce)
    else {
      result(Self.error(FacebookSignInFailure("invalidRequest")))
      return
    }
    guard let viewController = presenter() else {
      result(Self.error(FacebookSignInFailure("noWindow")))
      return
    }
    startSDK()
    let request = FacebookSignInRequest(generation: generation) { outcome in
      switch outcome {
      case .success(let answer): result(answer)
      case .failure(let failure): result(Self.error(failure))
      }
    }
    active = request
    let runner = self.runner
    runner.logIn(from: viewController, configuration: configuration) { [weak self] outcome in
      self?.loginEnded(request)
      // The SDK checked the signature and the nonce of the token before it made it current; the
      // Dart side checks the nonce claim again.
      let answer = FacebookSignInMapping.answer(for: outcome, idToken: runner.currentIDToken)
      if case .success = outcome {
        runner.logOut()
      }
      request.finish(answer)
    }
  }

  /// The SDK called back for [request]'s login: the plugin is free for the next one.
  func loginEnded(_ request: FacebookSignInRequest) {
    if active === request {
      active = nil
    }
  }

  private static var info: [String: Any] { Bundle.main.infoDictionary ?? [:] }

  /// Starts the SDK (nothing happens after the first time).
  static func startSDK() {
    ApplicationDelegate.shared.application(UIApplication.shared, didFinishLaunchingWithOptions: nil)
    sdkStarted = true
  }

  public func application(
    _ application: UIApplication, open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    guard Self.sdkStarted, FacebookSignInMapping.isReturnURL(url, info: Self.info) else {
      return false
    }
    return ApplicationDelegate.shared.application(application, open: url, options: options)
  }

  public func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) -> Bool {
    guard Self.sdkStarted else {
      return false
    }
    var handled = false
    for context in URLContexts where FacebookSignInMapping.isReturnURL(context.url, info: Self.info) {
      handled =
        ApplicationDelegate.shared.application(
          UIApplication.shared, open: context.url,
          sourceApplication: context.options.sourceApplication,
          annotation: context.options.annotation) || handled
    }
    return handled
  }

  /// A FlutterError with a fixed message and, at most, an integer native code: the Dart side
  /// writes its own message from the code.
  static func error(_ failure: FacebookSignInFailure) -> FlutterError {
    var details: [String: Any]?
    if let nativeCode = failure.nativeCode {
      details = ["nativeCode": nativeCode]
    }
    return FlutterError(code: failure.code, message: "Facebook Login failed.", details: details)
  }
}

/// One sign-in: its generation and its Flutter result, answered at most once (by the SDK's
/// completion or by a cancel, whichever comes first).
final class FacebookSignInRequest {
  let generation: Int
  private var completion: ((Result<[String: Any], FacebookSignInFailure>) -> Void)?

  init(
    generation: Int,
    completion: @escaping (Result<[String: Any], FacebookSignInFailure>) -> Void
  ) {
    self.generation = generation
    self.completion = completion
  }

  func finish(_ outcome: Result<[String: Any], FacebookSignInFailure>) {
    let completion = self.completion
    self.completion = nil
    completion?(outcome)
  }
}
