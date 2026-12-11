// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FolioStorage",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "FolioStorage", targets: ["FolioStorage"])],
    targets: [
        .target(name: "FolioStorage"),
        .testTarget(name: "FolioStorageTests", dependencies: ["FolioStorage"])
    ]
)
