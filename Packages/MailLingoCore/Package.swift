// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MailLingoCore",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "MailLingoCore",
            targets: ["MailLingoCore"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/scinfu/SwiftSoup.git", from: "2.7.5")
    ],
    targets: [
        .target(
            name: "MailLingoCore",
            dependencies: [
                .product(name: "SwiftSoup", package: "SwiftSoup")
            ]
        ),
        .testTarget(
            name: "MailLingoCoreTests",
            dependencies: ["MailLingoCore"]
        )
    ]
)
