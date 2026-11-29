// swift-tools-version: 5.9
// The Swift Package Manager manifest of the iOS sources; ../secure_flow_flutter_facebook.podspec is
// the CocoaPods one. Facebook's SDK 19 needs iOS 15.

import PackageDescription

let package = Package(
    name: "secure_flow_flutter_facebook",
    platforms: [
        .iOS("15.0")
    ],
    products: [
        .library(
            name: "secure-flow-flutter-facebook", targets: ["secure_flow_flutter_facebook"])
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework"),
        .package(url: "https://github.com/meta/facebook-ios-sdk", "19.0.1"..<"20.0.0"),
    ],
    targets: [
        .target(
            name: "secure_flow_flutter_facebook",
            dependencies: [
                .product(name: "FlutterFramework", package: "FlutterFramework"),
                .product(name: "FacebookCore", package: "facebook-ios-sdk"),
                .product(name: "FacebookLogin", package: "facebook-ios-sdk"),
            ],
            resources: [
                .process("PrivacyInfo.xcprivacy")
            ]
        )
    ]
)
