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
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.1")
    ],
    targets: [
        .executableTarget(
            name: "MessengerNative",
            dependencies: [.product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/MacOS",
            resources: [
                .copy("Resources/Fonts"),
                .copy("Resources/Icons"),
                .copy("Resources/Images"),
                .copy("Resources/Emoji"),
                .copy("Resources/emoji-test.txt")
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                    "-Xlinker", "-platform_version", "-Xlinker", "macos", "-Xlinker", "14.0", "-Xlinker", "26.0"
                ])
            ]
        ),
        .testTarget(
            name: "MessengerNativeTests",
            dependencies: ["MessengerNative"]
        )
    ]
)
