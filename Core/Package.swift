// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MiHome",
    platforms: [.macOS(.v26)],
    products: [.library(name: "MiHomeKit", targets: ["MiHomeKit"])],
    targets: [
        .target(name: "MiHomeKit"),
        .executableTarget(name: "mihome-probe", dependencies: ["MiHomeKit"]),
        .testTarget(name: "MiHomeKitTests", dependencies: ["MiHomeKit"]),
    ]
)
