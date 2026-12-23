// swift-tools-version:5.9
import PackageDescription

// SuniyeControl holds what the app and the suniye command line tool share:
// the socket protocol, the socket client, and the agent skill files.
let package = Package(
    name: "SuniyeControl",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SuniyeControl", targets: ["SuniyeControl"])
    ],
    targets: [
        .target(name: "SuniyeControl")
    ]
)
