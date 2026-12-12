// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FolioLibrary",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "FolioLibrary", targets: ["FolioLibrary"])],
    targets: [
        .target(name: "FolioLibrary"),
        .testTarget(name: "FolioLibraryTests", dependencies: ["FolioLibrary"])
    ]
)
