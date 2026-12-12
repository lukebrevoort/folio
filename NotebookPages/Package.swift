// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "NotebookPages",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "NotebookPages", targets: ["NotebookPages"])],
    dependencies: [.package(path: "../FolioLibrary"), .package(path: "../Storage")],
    targets: [
        .target(name: "NotebookPages", dependencies: [
            "FolioLibrary", .product(name: "FolioStorage", package: "Storage")
        ]),
        .testTarget(name: "NotebookPagesTests", dependencies: [
            "NotebookPages", "FolioLibrary", .product(name: "FolioStorage", package: "Storage")
        ])
    ]
)
