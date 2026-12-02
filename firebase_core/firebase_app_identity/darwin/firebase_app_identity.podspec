# CocoaPods spec of the shared iOS and macOS sources (sharedDarwinSource); Package.swift is the
# Swift Package Manager one.
Pod::Spec.new do |s|
  s.name             = 'firebase_app_identity'
  s.version          = '0.1.0'
  s.summary          = 'The bundle ID of the running app, for an API key limited to it.'
  s.homepage         = 'https://github.com/long1eu/firebase_dart_sdk'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'firebase_dart_sdk' => 'https://github.com/long1eu/firebase_dart_sdk' }
  s.source           = { :path => '.' }
  s.source_files     = 'firebase_app_identity/Sources/firebase_app_identity/**/*.swift'
  s.resource_bundles = { 'firebase_app_identity_privacy' => ['firebase_app_identity/Sources/firebase_app_identity/PrivacyInfo.xcprivacy'] }
  s.ios.dependency 'Flutter'
  s.osx.dependency 'FlutterMacOS'
  s.ios.deployment_target = '13.0'
  s.osx.deployment_target = '10.15'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386' }
  s.swift_version    = '5.0'
end
