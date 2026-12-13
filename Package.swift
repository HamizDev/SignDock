// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SignDockCore",
    defaultLocalization: "en",
    platforms: [.macOS(.v13), .iOS(.v17)],
    products: [.library(name: "SignDockCore", targets: ["SignDockCore"])],
    dependencies: [
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.20"),
        .package(url: "https://github.com/facebook/zstd.git", exact: "1.5.7"),
        .package(path: "Vendor/rork-sign")
    ],
    targets: [
        .target(name: "SignDockCore", dependencies: [
            .product(name: "ZIPFoundation", package: "ZIPFoundation"),
            .product(name: "libzstd", package: "zstd"),
            .product(name: "RorkSign", package: "rork-sign")
        ], path: "SignDock", exclude: ["Assets.xcassets", "Activities", "Automation", "Certificates", "Design", "Installation", "Library", "zh-Hans.lproj",
                                         "Info.plist", "ThirdPartyNotices.txt", "AppleAPI.swift", "DockModel.swift", "DockView.swift",
                                         "SignDockApp.swift", "SignDockState.swift", "SigningWorkspaceModel.swift", "WorkspaceView.swift"],
           sources: ["Secrets.swift", "IPAWorkspace.swift", "Signing"]),
        .testTarget(name: "SignDockCoreTests", dependencies: ["SignDockCore", "ZIPFoundation", .product(name: "RorkSign", package: "rork-sign")],
                    path: "Tests/SignDockCoreTests")
    ],
    swiftLanguageModes: [.v5]
)
