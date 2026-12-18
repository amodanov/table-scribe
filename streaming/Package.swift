// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "TableScribeStreaming",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "TableScribeASR", targets: ["TableScribeASR"])],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git",
                 revision: "ee78635d23d52379117554ba72358b65a0612447", traits: [])
    ],
    targets: [.executableTarget(name: "TableScribeASR",
                               dependencies: [.product(name: "FluidAudio", package: "FluidAudio")])]
)
