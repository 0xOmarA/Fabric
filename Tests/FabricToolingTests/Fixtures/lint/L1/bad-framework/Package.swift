// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Fixture",
    targets: [
        .target(name: "FabricJSON"),
        .target(name: "FabricCore", dependencies: ["FabricJSON"]),
    ]
)
