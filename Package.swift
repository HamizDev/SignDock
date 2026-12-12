// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SignDockCore",
    platforms: [.macOS(.v13), .iOS(.v17)],
    products: [.library(name: "SignDockCore", targets: ["SignDockCore"])],
    dependencies: [
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.20"),
        .package(url: "https://github.com/rorkai/rork-sign.git", exact: "0.6.6")
    ],
    targets: [
        .target(name: "SignDockCore", dependencies: [
            .product(name: "ZIPFoundation", package: "ZIPFoundation"),
            .product(name: "RorkSign", package: "rork-sign")
        ], path: "SignDock", sources: ["Secrets.swift", "IPAWorkspace.swift", "Signing"]),
        .testTarget(name: "SignDockCoreTests", dependencies: ["SignDockCore", "ZIPFoundation", .product(name: "RorkSign", package: "rork-sign")],
                    path: "Tests/SignDockCoreTests")
    ],
    swiftLanguageModes: [.v5]
)
