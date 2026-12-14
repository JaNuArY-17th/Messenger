// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MessengerNative",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "MessengerNative", targets: ["MessengerNative"])
    ],
    targets: [
        .executableTarget(
            name: "MessengerNative",
            resources: [
                .copy("Integration/MessengerWeb/Resources/Bridge"),
                .copy("Integration/MessengerWeb/Resources/Store"),
                .copy("Integration/MessengerWeb/Resources/DOM"),
                .copy("Integration/MessengerWeb/Resources/Runtime"),
                .copy("Integration/MessengerWeb/Resources/message-identity.js"),
                .copy("Integration/MessengerWeb/Resources/strip.css"),
                .copy("Resources/Fonts"),
                .copy("Resources/Icons"),
                .copy("Resources/emoji-test.txt")
            ]
        ),
        .testTarget(
            name: "MessengerNativeTests",
            dependencies: ["MessengerNative"]
        )
    ]
)
