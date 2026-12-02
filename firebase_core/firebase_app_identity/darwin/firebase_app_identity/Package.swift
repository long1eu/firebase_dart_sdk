// swift-tools-version: 5.9
// The Swift Package Manager manifest of the shared iOS and macOS sources (sharedDarwinSource);
// ../firebase_app_identity.podspec is the CocoaPods one.

import PackageDescription

let package = Package(
    name: "firebase_app_identity",
    platforms: [
        .iOS("13.0"),
        .macOS("10.15"),
    ],
    products: [
        .library(name: "firebase-app-identity", targets: ["firebase_app_identity"])
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework")
    ],
    targets: [
        .target(
            name: "firebase_app_identity",
            dependencies: [
                .product(name: "FlutterFramework", package: "FlutterFramework")
            ],
            resources: [
                .process("PrivacyInfo.xcprivacy")
            ]
        )
    ]
)
