# CocoaPods spec of the iOS sources; secure_flow_flutter_facebook/Package.swift is the Swift
# Package Manager one. Facebook's SDK 19 needs iOS 15.
Pod::Spec.new do |s|
  s.name             = 'secure_flow_flutter_facebook'
  s.version          = '0.1.0'
  s.summary          = 'Native presenter for secure_flow: Facebook Limited Login.'
  s.homepage         = 'https://github.com/long1eu/firebase_dart_sdk'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'firebase_dart_sdk' => 'https://github.com/long1eu/firebase_dart_sdk' }
  s.source           = { :path => '.' }
  s.source_files     = 'secure_flow_flutter_facebook/Sources/secure_flow_flutter_facebook/**/*.swift'
  s.resource_bundles = { 'secure_flow_flutter_facebook_privacy' => ['secure_flow_flutter_facebook/Sources/secure_flow_flutter_facebook/PrivacyInfo.xcprivacy'] }
  s.dependency 'Flutter'
  s.dependency 'FBSDKLoginKit', '~> 19.0'
  s.platform         = :ios, '15.0'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386' }
  s.swift_version    = '5.0'
end
