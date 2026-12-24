// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Messenger",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Messenger", targets: ["MessengerNative"])
    ],
    targets: [
        .executableTarget(
            name: "MessengerNative",
            resources: [
                .copy("Resources/Fonts"),
                .copy("Resources/Icons"),
                .copy("Resources/Images"),
                .copy("Resources/Emoji"),
                .copy("Resources/emoji-test.txt")
            ]
        ),
        .testTarget(
            name: "MessengerNativeTests",
            dependencies: ["MessengerNative"]
        )
    ]
)
