// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Open4IDSDK",
    platforms: [
        .iOS(.v16),
        .macOS(.v13)
    ],
    products: [
        .library(name: "Open4IDSDK", targets: ["Open4IDSDK"]),
        .library(
            name: "Open4IDAuthBridge",
            targets: ["Open4IDAuthBridge", "Open4IDSDK"]
        )
    ],
    targets: [
        .binaryTarget(
            name: "Open4IDSDK",
            url: "https://github.com/open4id-community/ios-sdk/releases/download/v1.2.0/Open4IDSDK-1.2.0.xcframework.zip",
            checksum: "8a6a3b10ae0c25975c35474cfaaef7d67fc15288137f78eed4d54524becb43ef"
        ),
        .binaryTarget(
            name: "Open4IDAuthBridge",
            url: "https://github.com/open4id-community/ios-sdk/releases/download/v1.2.0/Open4IDAuthBridge-1.2.0.xcframework.zip",
            checksum: "38b3989feb89b605f6d7f2e353b1122d1b6cdec9edab931c9ccc30cc77191730"
        )
    ]
)
