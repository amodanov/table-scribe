// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "TableScribe",
    platforms: [.macOS(.v15)],
    targets: [.executableTarget(name: "TableScribe", resources: [.copy("Resources/PartyTavern.jpg")])],
    swiftLanguageModes: [.v5]
)
