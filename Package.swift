// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ComputerUse",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "computer-use", targets: ["ComputerUse"])],
    targets: [
        .executableTarget(name: "ComputerUse"),
        .testTarget(name: "ComputerUseTests", dependencies: ["ComputerUse"]),
    ]
)
