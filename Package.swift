// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Open4IDSDK",
    platforms: [
        .iOS(.v16),
        .macOS(.v13)
    ],
    products: [
        .library(name: "Open4IDSDK", targets: ["Open4IDSDK"])
    ],
    targets: [
        .binaryTarget(
            name: "Open4IDSDK",
            url: "https://github.com/open4id-community/ios-sdk/releases/download/v1.1.1/Open4IDSDK-1.1.1.xcframework.zip",
            checksum: "5c81cd5d1e8a767e00dc4983da17a6f34e175ef688dbbbe4eaad2692659d85bb"
        )
    ]
)
