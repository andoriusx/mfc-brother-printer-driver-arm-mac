// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "brscan",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "BrotherScan", targets: ["BrotherScan"]),
        .executable(name: "brscan", targets: ["brscan"]),
        .executable(name: "brscand", targets: ["brscand"]),
    ],
    targets: [
        .target(name: "BrotherScan"),
        .executableTarget(name: "brscan", dependencies: ["BrotherScan"]),
        .executableTarget(name: "brscand", dependencies: ["BrotherScan"]),
    ]
)
