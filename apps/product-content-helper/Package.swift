// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ProductContentHelper",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "ProductCards", targets: ["ProductCardsApp"]),
        .executable(name: "cards-tool", targets: ["CardsTool"]),
        .executable(name: "cards-checks", targets: ["CardsChecks"])
    ],
    targets: [
        .target(name: "CardsCore"),
        .executableTarget(name: "ProductCardsApp", dependencies: ["CardsCore"]),
        .executableTarget(name: "CardsTool", dependencies: ["CardsCore"]),
        .executableTarget(name: "CardsChecks", dependencies: ["CardsCore"], path: "Checks")
    ],
    swiftLanguageVersions: [.v5]
)
