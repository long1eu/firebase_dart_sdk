# CocoaPods spec of the shared iOS and macOS sources (sharedDarwinSource); Package.swift is the
# Swift Package Manager one.
Pod::Spec.new do |s|
  s.name             = 'secure_flow_flutter'
  s.version          = '0.1.0'
  s.summary          = 'Native presenters for secure_flow: Sign in with Apple.'
  s.homepage         = 'https://github.com/long1eu/firebase_dart_sdk'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'firebase_dart_sdk' => 'https://github.com/long1eu/firebase_dart_sdk' }
  s.source           = { :path => '.' }
  s.source_files     = 'secure_flow_flutter/Sources/secure_flow_flutter/**/*.swift'
  s.resource_bundles = { 'secure_flow_flutter_privacy' => ['secure_flow_flutter/Sources/secure_flow_flutter/PrivacyInfo.xcprivacy'] }
  s.ios.dependency 'Flutter'
  s.osx.dependency 'FlutterMacOS'
  s.ios.deployment_target = '15.0'
  s.osx.deployment_target = '10.15'
  s.frameworks       = 'AuthenticationServices'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386' }
  s.swift_version    = '5.0'
end
