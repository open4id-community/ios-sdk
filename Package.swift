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
            url: "https://github.com/open4id-community/ios-sdk/releases/download/v1.1.0/Open4IDSDK-1.1.0.xcframework.zip",
            checksum: "60f06b6b592e70cf6fc4054bb5448dbf2ba5e6932e148008cfb943efab60f1f5"
        )
    ]
)
