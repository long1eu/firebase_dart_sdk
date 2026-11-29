// swift-tools-version: 5.9
// The Swift Package Manager manifest of the shared iOS and macOS sources (sharedDarwinSource);
// ../secure_flow_flutter.podspec is the CocoaPods one.

import PackageDescription

let package = Package(
    name: "secure_flow_flutter",
    platforms: [
        .iOS("15.0"),
        .macOS("10.15"),
    ],
    products: [
        .library(name: "secure-flow-flutter", targets: ["secure_flow_flutter"])
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework")
    ],
    targets: [
        .target(
            name: "secure_flow_flutter",
            dependencies: [
                .product(name: "FlutterFramework", package: "FlutterFramework")
            ],
            resources: [
                .process("PrivacyInfo.xcprivacy")
            ]
        )
    ]
)
