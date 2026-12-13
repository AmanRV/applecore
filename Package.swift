// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "applecore",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "Probe", linkerSettings: [.linkedFramework("IOKit")]),
        .executableTarget(name: "applecore", dependencies: ["Probe"]),
        .testTarget(name: "MonitorTests", dependencies: ["applecore"])
    ]
)
