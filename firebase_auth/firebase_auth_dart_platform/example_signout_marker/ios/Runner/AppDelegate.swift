import Flutter
import UIKit

// P7 (locked iPhone) support for the proof app. The channel "proofs/ios" gives
// Dart the lock state (isProtectedDataAvailable), a UIApplication background
// task, and a background URLSession download whose completion makes iOS start
// the app in the background (no push needed). A start with no scene gets a
// headless engine of its own, so lib/main.dart runs there too.

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // A start without a scene (background launch): no implicit engine comes.
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
      if Proofs.channel == nil && application.applicationState == .background {
        Proofs.startHeadless(kind: "background-no-scene")
      }
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    Proofs.channel = ProofsChannel(registry: engineBridge.pluginRegistry)
  }

  override func application(
    _ application: UIApplication,
    handleEventsForBackgroundURLSession identifier: String,
    completionHandler: @escaping () -> Void
  ) {
    NSLog("PROOF handleEventsForBackgroundURLSession \(identifier)")
    BgSession.shared.completion = completionHandler
    _ = BgSession.shared.session
    if Proofs.channel == nil {
      Proofs.startHeadless(kind: "background-urlsession")
    } else {
      Proofs.launchKind += "+urlsession-events"
    }
  }
}

enum Proofs {
  static var channel: ProofsChannel?
  static var launchKind = "scene-engine"
  static var headless: FlutterEngine?

  static func startHeadless(kind: String) {
    guard headless == nil else { return }
    launchKind = kind
    let engine = FlutterEngine(name: "proofs-bg", project: nil, allowHeadlessExecution: true)
    engine.run()
    GeneratedPluginRegistrant.register(with: engine)
    let ch = ProofsChannel(registry: engine)
    channel = ch
    headless = engine
    ch.beginBgTask()
  }
}

final class ProofsChannel {
  let channel: FlutterMethodChannel
  private var bgTask: UIBackgroundTaskIdentifier = .invalid

  init(registry: FlutterPluginRegistry) {
    let registrar = registry.registrar(forPlugin: "ProofsChannel")!
    channel = FlutterMethodChannel(name: "proofs/ios", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result)
    }
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let app = UIApplication.shared
    switch call.method {
    case "state":
      let state: String
      switch app.applicationState {
      case .active: state = "active"
      case .inactive: state = "inactive"
      case .background: state = "background"
      @unknown default: state = "unknown"
      }
      let remaining = app.backgroundTimeRemaining
      result([
        "protectedData": app.isProtectedDataAvailable,
        "appState": state,
        "launch": Proofs.launchKind,
        "bgRemaining": remaining > 1e6 ? -1.0 : remaining,
      ])
    case "beginBgTask":
      result(beginBgTask())
    case "endBgTask":
      endBgTask()
      result(nil)
    case "scheduleBgLaunch":
      let args = call.arguments as! [String: Any]
      let url = URL(string: args["url"] as! String)!
      let delay = (args["delaySec"] as! NSNumber).doubleValue
      result(BgSession.shared.schedule(url: url, delaySec: delay))
    case "bgDone":
      BgSession.shared.finish()
      endBgTask()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  @discardableResult
  func beginBgTask() -> Bool {
    if bgTask != .invalid { return true }
    bgTask = UIApplication.shared.beginBackgroundTask(withName: "proofs") { [weak self] in
      self?.channel.invokeMethod("bgExpired", arguments: nil)
      BgSession.shared.finish()
      self?.endBgTask()
    }
    return bgTask != .invalid
  }

  func endBgTask() {
    if bgTask == .invalid { return }
    UIApplication.shared.endBackgroundTask(bgTask)
    bgTask = .invalid
  }
}

/// One background URLSession. A download scheduled with an earliest begin date
/// completes while the app is not running; iOS then starts the app in the
/// background and calls handleEventsForBackgroundURLSession.
final class BgSession: NSObject, URLSessionDownloadDelegate {
  static let shared = BgSession()
  var completion: (() -> Void)?

  lazy var session: URLSession = {
    let config = URLSessionConfiguration.background(withIdentifier: "dev.upcode.proofs.bg")
    config.isDiscretionary = false
    config.sessionSendsLaunchEvents = true
    return URLSession(configuration: config, delegate: self, delegateQueue: OperationQueue.main)
  }()

  func schedule(url: URL, delaySec: Double) -> Int {
    let task = session.downloadTask(with: url)
    task.earliestBeginDate = Date().addingTimeInterval(delaySec)
    task.resume()
    return task.taskIdentifier
  }

  func finish() {
    let c = completion
    completion = nil
    c?()
  }

  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL
  ) {
    NSLog("PROOF background download finished")
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    NSLog("PROOF background task complete error=\(String(describing: error))")
  }

  func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
    // The completion handler is called when Dart says bgDone (or the
    // background task expires), so that the run is not suspended early.
    NSLog("PROOF urlSessionDidFinishEvents")
  }
}
