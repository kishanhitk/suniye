// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SuniyeKit",
    platforms: [.iOS(.v26)],
    products: [
        .library(name: "SuniyeTyping", targets: ["SuniyeTyping"]),
    ],
    targets: [
        .target(name: "SuniyeTyping"),
    ]
)
